/// PGP key phase: after the review, offer to import the `validpgpkeys` that
/// are missing from the user's keyring, so makepkg can check signed sources.
const std = @import("std");
const output = @import("ui").output;
const Allocator = std.mem.Allocator;
const git = @import("core").git;
const pgp = @import("core").pgp;
const plan_mod = @import("core").plan;
const term = @import("ui").term;
const build_ctx = @import("build_context.zig");

const BuildContext = build_ctx.BuildContext;

const MissingKey = struct {
    key: []const u8,
    wanted_by: std.ArrayListUnmanaged([]const u8) = .empty,
};

/// List the keys of `entries` missing from the keyring with the pkgbases
/// that want them, and import them if the user agrees (always with
/// --noconfirm). A declined or failed import only means makepkg fails on
/// the signature check later, so it never stops the run.
pub fn importMissingKeys(self: *BuildContext, entries: []const plan_mod.BuildEntry, c_root: []const u8) !void {
    const allocator = self.allocator;

    var srcinfos: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (srcinfos.items) |s| allocator.free(s);
        srcinfos.deinit(allocator);
    }
    var known: std.ArrayListUnmanaged([]const u8) = .empty;
    defer known.deinit(allocator);
    var missing: std.ArrayListUnmanaged(MissingKey) = .empty;
    defer {
        for (missing.items) |*m| m.wanted_by.deinit(allocator);
        missing.deinit(allocator);
    }

    for (entries) |entry| {
        const srcinfo = git.readFile(allocator, c_root, entry.pkgbase, ".SRCINFO") catch continue;
        try srcinfos.append(allocator, srcinfo);

        var keys: std.ArrayListUnmanaged([]const u8) = .empty;
        defer keys.deinit(allocator);
        try pgp.collectValidPgpKeys(allocator, srcinfo, &keys);

        for (keys.items) |key| {
            if (findMissing(missing.items, key)) |m| {
                try m.wanted_by.append(allocator, entry.pkgbase);
            } else if (!containsKey(known.items, key)) {
                if (pgp.isInKeyring(allocator, key)) {
                    try known.append(allocator, key);
                } else {
                    try missing.append(allocator, .{ .key = key });
                    try missing.items[missing.items.len - 1].wanted_by.append(allocator, entry.pkgbase);
                }
            }
        }
    }

    if (missing.items.len == 0) return;

    const stdout = output.getStdout();
    const sc = self.stdout_color;
    stdout.print("{s}::{s} PGP keys missing from the keyring:\n", .{ sc.blue, sc.reset });
    for (missing.items) |m| {
        stdout.print("   {s}  ", .{m.key});
        for (m.wanted_by.items, 0..) |pkgbase, i| {
            stdout.print("{s}{s}", .{ if (i == 0) "" else ", ", pkgbase });
        }
        stdout.writeAll("\n");
    }

    if (!self.flags.noconfirm) {
        if (!try term.promptYesNoStyled(sc, "Import PGP keys?")) return;
    }

    const keys = try allocator.alloc([]const u8, missing.items.len);
    defer allocator.free(keys);
    for (missing.items, keys) |m, *k| k.* = m.key;

    const ec = self.stderr_color;
    const exit_code = pgp.receiveKeys(allocator, keys) catch |err| {
        self.err_writer.print("{s}warning:{s} failed to import PGP keys: {}\n", .{ ec.yellow, ec.reset, err });
        return;
    };
    if (exit_code != 0) {
        self.err_writer.print("{s}warning:{s} failed to import PGP keys (gpg exit {d})\n", .{ ec.yellow, ec.reset, exit_code });
    }
}

fn findMissing(items: []MissingKey, key: []const u8) ?*MissingKey {
    for (items) |*m| {
        if (std.mem.eql(u8, m.key, key)) return m;
    }
    return null;
}

fn containsKey(items: []const []const u8, key: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item, key)) return true;
    }
    return false;
}
