/// Review phase: present PKGBUILD files and diffs to the user for inspection,
/// and prompt for conflict resolution before any packages are installed.
const std = @import("std");
const output = @import("ui").output;
const Allocator = std.mem.Allocator;
const git = @import("core").git;
const plan_mod = @import("core").plan;
const utils = @import("core").utils;
const trust = @import("core").trust;
const term = @import("ui").term;
const color = @import("ui").color;
const build_ctx = @import("build_context.zig");

const BuildContext = build_ctx.BuildContext;

/// Resolve the preferred file viewer from the environment.
/// Priority: $PAGER → $VISUAL → $EDITOR → vim.
pub fn getViewer() []const u8 {
    if (std.c.getenv("PAGER")) |p| if (std.mem.span(p).len > 0) return std.mem.span(p);
    if (std.c.getenv("VISUAL")) |v| if (std.mem.span(v).len > 0) return std.mem.span(v);
    if (std.c.getenv("EDITOR")) |e| if (std.mem.span(e).len > 0) return std.mem.span(e);
    return "vim";
}

/// Review each build entry's AUR files against the version last accepted
/// (the clone's HEAD; see git.CloneOrFetchResult):
/// - fresh clone: open all files in the viewer;
/// - AUR changes pending: show `git diff HEAD @{upstream}`, every change
///   since the last accepted version, however many runs ago it was fetched;
/// - nothing new: offer only the local changes (`git diff HEAD`), if any,
///   which for a VCS package is the pkgver line makepkg rewrote.
/// `clone_results[i]` is the clone/fetch result for `entries[i]`.
pub fn reviewPackages(
    self: *BuildContext,
    entries: []const plan_mod.BuildEntry,
    clone_results: []const git.CloneOrFetchResult,
    c_root: []const u8,
) !void {
    std.debug.assert(entries.len == clone_results.len);
    const now = std.Io.Timestamp.now(self.io, .real).toSeconds();

    for (entries, clone_results) |entry, clone_result| {
        const clone_dir = try git.cloneDir(self.allocator, c_root, entry.pkgbase);
        defer self.allocator.free(clone_dir);

        try warnTrustSignals(self, entry, c_root, now);

        switch (clone_result) {
            .cloned, .reCloned => try reviewFiles(self, entry.pkgbase, clone_dir),
            .pending => try reviewDiff(self, entry.pkgbase, clone_dir, "View {s} diff?", &.{ "git", "diff", "--color=always", "HEAD", "@{upstream}" }),
            .unchanged => if (try hasLocalChanges(self.allocator, clone_dir)) {
                try reviewDiff(self, entry.pkgbase, clone_dir, "View {s} local changes?", &.{ "git", "diff", "--color=always", "HEAD" });
            },
        }
    }
}

/// Warn about the AUR metadata facts that call for a closer look at the
/// build files (see trust.assess).
fn warnTrustSignals(self: *BuildContext, entry: plan_mod.BuildEntry, c_root: []const u8, now: i64) !void {
    const facts = entry.aur_facts orelse return;
    const accepted = git.acceptedMaintainer(self.allocator, c_root, entry.pkgbase) catch null;
    defer if (accepted) |a| self.allocator.free(a);

    const signals = trust.assess(facts, accepted, now);
    const ec = self.stderr_color;
    const w = self.err_writer;
    const pkgbase = entry.pkgbase;
    if (signals.no_maintainer) w.print("{s}warning:{s} {s} has no maintainer\n", .{ ec.yellow, ec.reset, pkgbase });
    if (signals.maintainer_change) |change| {
        if (change.from) |from| {
            w.print("{s}warning:{s} {s} changed maintainer from {s} to {s}\n", .{ ec.yellow, ec.reset, pkgbase, from, change.to });
        } else {
            w.print("{s}warning:{s} {s} was adopted by {s}\n", .{ ec.yellow, ec.reset, pkgbase, change.to });
        }
    }
    if (signals.new_days) |days| {
        w.print("{s}warning:{s} {s} was first submitted {d} day{s} ago\n", .{ ec.yellow, ec.reset, pkgbase, days, if (days == 1) "" else "s" });
    }
    if (signals.no_votes) w.print("{s}warning:{s} {s} has no votes\n", .{ ec.yellow, ec.reset, pkgbase });
}

/// Offer to open every file of a clone in the viewer.
fn reviewFiles(self: *BuildContext, pkgbase: []const u8, clone_dir: []const u8) !void {
    const stdout = output.getStdout();
    const sc = self.stdout_color;
    const msg = try std.fmt.allocPrint(self.allocator, "Review {s} files?", .{pkgbase});
    defer self.allocator.free(msg);
    if (!try term.promptYesNoStyled(self.stdout_color, msg)) return;

    const editor = getViewer();
    const exit_code = utils.runInteractive(self.allocator, &.{ editor, clone_dir }, null) catch {
        stdout.writeAll("  (could not open editor)\n");
        return;
    };
    if (exit_code != 0) {
        stdout.print("  editor exited with {d}\n", .{exit_code});
    }
    stdout.print("{s}::{s} {s} files reviewed\n", .{ sc.blue, sc.reset, pkgbase });
}

/// Offer to run a `git diff` command in the clone.
fn reviewDiff(
    self: *BuildContext,
    pkgbase: []const u8,
    clone_dir: []const u8,
    comptime prompt: []const u8,
    argv: []const []const u8,
) !void {
    const stdout = output.getStdout();
    const sc = self.stdout_color;
    const msg = try std.fmt.allocPrint(self.allocator, prompt, .{pkgbase});
    defer self.allocator.free(msg);
    if (!try term.promptYesNoStyled(self.stdout_color, msg)) return;

    _ = utils.runInteractive(self.allocator, argv, clone_dir) catch {
        stdout.writeAll("  (could not show diff)\n");
        return;
    };
    stdout.print("{s}::{s} {s} diff reviewed\n", .{ sc.blue, sc.reset, pkgbase });
}

/// Do tracked files differ from HEAD (e.g. the pkgver makepkg rewrote)?
fn hasLocalChanges(allocator: Allocator, clone_dir: []const u8) !bool {
    const result = try utils.runCommandIn(allocator, &.{ "git", "diff", "--quiet", "HEAD" }, clone_dir);
    defer result.deinit(allocator);
    return result.exit_code == 1;
}

/// Prompt the user to resolve each detected conflict.
/// Returns the list of packages accepted for removal, or null if any conflict was rejected.
pub fn resolveConflicts(allocator: Allocator, conflicts: []const plan_mod.Conflict, c: color.Style) !?[]const []const u8 {
    if (std.c.isatty(std.posix.STDIN_FILENO) == 0) return null;
    utils.flushStdout();

    var removals: std.ArrayListUnmanaged([]const u8) = .empty;
    defer removals.deinit(allocator);

    for (conflicts) |conflict| {
        switch (conflict.kind) {
            .aur_aur => std.debug.print(
                "{s}::{s} {s} and {s} are in conflict. Continue anyway? [y/N] ",
                .{ c.yellow, c.reset, conflict.package, conflict.conflicts_with },
            ),
            .aur_installed, .repo_installed => std.debug.print(
                "{s}::{s} {s} and {s} are in conflict ({s}). Remove {s}? [y/N] ",
                .{ c.yellow, c.reset, conflict.package, conflict.conflicts_with, conflict.conflicts_with, conflict.conflicts_with },
            ),
            .aur_replaces => std.debug.print(
                "{s}::{s} Replace {s} with aur/{s}? [y/N] ",
                .{ c.yellow, c.reset, conflict.conflicts_with, conflict.package },
            ),
            .repo_replaces => std.debug.print(
                "{s}::{s} Replace {s} with {s}? [y/N] ",
                .{ c.yellow, c.reset, conflict.conflicts_with, conflict.package },
            ),
        }

        var buf: [16]u8 = undefined;
        const n = std.posix.read(std.posix.STDIN_FILENO, &buf) catch return null;
        if (n == 0) return null;
        const response = std.mem.trim(u8, buf[0..n], " \t\n\r");
        if (response.len == 0 or (response[0] != 'y' and response[0] != 'Y')) return null;

        switch (conflict.kind) {
            .aur_installed, .repo_installed, .aur_replaces, .repo_replaces => {
                try removals.append(allocator, conflict.conflicts_with);
            },
            .aur_aur => {},
        }
    }
    return try removals.toOwnedSlice(allocator);
}
