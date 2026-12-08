/// Package files of the build phase: which files a build produces
/// (`makepkg --packagelist`), whether they are already built and complete,
/// which ones a build just wrote, and what an interrupted build left
/// behind in PKGDEST.
const std = @import("std");
const Allocator = std.mem.Allocator;
const repo_mod = @import("core").repo;
const repo_check = @import("core").repo_check;
const utils = @import("core").utils;
const output = @import("ui").output;
const color = @import("ui").color;

/// The makepkg configuration of chroot builds (see chroot.makepkgConfPath),
/// for `makepkg --packagelist`. PKGDEST is the repository, where the
/// packages end up.
pub const ChrootConf = struct {
    makepkg_conf: []const u8,
    pkgdest: []const u8,
};

/// Package file paths reported by `makepkg --packagelist` for clone_dir,
/// whether or not they exist yet. Null when the command fails or lists
/// nothing. Each run sources makepkg.conf and the PKGBUILD (about half a
/// second), so the build loop runs it once per package and reuses it.
/// With `chroot_conf`, lists what a chroot build produces instead of a
/// host build: names follow the chroot's makepkg.conf (debug packages,
/// PKGEXT), not the host's. Caller frees with freePaths.
pub fn packageList(allocator: Allocator, clone_dir: []const u8, chroot_conf: ?ChrootConf) !?[]const []const u8 {
    var pkgdest_buf: [std.fs.max_path_bytes + "PKGDEST=".len]u8 = undefined;
    var chroot_argv: [6][]const u8 = undefined;
    const argv: []const []const u8 = if (chroot_conf) |c| blk: {
        chroot_argv = .{
            "env",
            try std.fmt.bufPrint(&pkgdest_buf, "PKGDEST={s}", .{c.pkgdest}),
            "makepkg",
            "--packagelist",
            "--config",
            c.makepkg_conf,
        };
        break :blk &chroot_argv;
    } else &.{ "makepkg", "--packagelist" };
    const result = try utils.runCommandIn(allocator, argv, clone_dir);
    defer result.deinit(allocator);
    if (!result.success()) return null;

    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer {
        for (paths.items) |p| allocator.free(p);
        paths.deinit(allocator);
    }
    var lines = std.mem.splitScalar(u8, result.stdout, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        try paths.append(allocator, try allocator.dupe(u8, line));
    }
    if (paths.items.len == 0) {
        paths.deinit(allocator);
        return null;
    }
    return try paths.toOwnedSlice(allocator);
}

pub fn freePaths(allocator: Allocator, paths: ?[]const []const u8) void {
    const list = paths orelse return;
    for (list) |p| allocator.free(p);
    allocator.free(list);
}

/// True if every file in a packageList result exists, i.e. the build can
/// be skipped. Debug packages may be missing: makepkg lists one whenever
/// makepkg.conf enables them (devtools' does), even for packages that
/// have nothing to put in it, so requiring it would rebuild those forever.
fn allPackagesBuilt(paths: ?[]const []const u8) bool {
    const list = paths orelse return false;
    for (list) |path| {
        std.Io.Dir.accessAbsolute(utils.currentIo(), path, .{}) catch {
            if (isDebugPackage(path)) continue;
            return false;
        };
    }
    return true;
}

/// allPackagesBuilt, and every listed file that exists is complete (see
/// repo_check.isComplete). A damaged file, left by a build killed while
/// makepkg compressed it, is reported and deleted with its signature, so
/// makepkg builds the package again instead of reporting it as built.
/// `db_path` is the repository database, for the sizes it lists.
pub fn packagesReusable(
    allocator: Allocator,
    db_path: []const u8,
    paths: ?[]const []const u8,
    err_writer: output.ErrWriter,
    ec: color.Style,
) bool {
    if (!allPackagesBuilt(paths)) return false;
    var sizes = repo_check.DbSizes.read(allocator, db_path) catch return false;
    defer sizes.deinit();

    var complete = true;
    for (paths.?) |path| {
        std.Io.Dir.accessAbsolute(utils.currentIo(), path, .{}) catch continue;
        if (repo_check.isComplete(allocator, path, &sizes)) continue;
        err_writer.print("{s}warning:{s} {s} is damaged, rebuilding\n", .{ ec.yellow, ec.reset, std.fs.path.basename(path) });
        repo_check.deleteWithSignature(allocator, path);
        complete = false;
    }
    return complete;
}

fn isDebugPackage(path: []const u8) bool {
    const parsed = repo_mod.parsePackageFilename(std.fs.path.basename(path)) orelse return false;
    return std.mem.endsWith(u8, parsed.name, "-debug");
}

/// The paths from `list` whose file exists and, when `since` is set, was
/// last written at or after it. Null if none qualify. Caller frees with
/// freePaths.
///
/// `since` guards a list computed before the build: if pkgver() changed
/// the version, the listed names are stale and may still match old files
/// in PKGDEST, which must not be added to the repo.
fn existingPaths(allocator: Allocator, list: []const []const u8, since: ?i96) !?[]const []const u8 {
    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer {
        for (paths.items) |p| allocator.free(p);
        paths.deinit(allocator);
    }
    const cwd = std.Io.Dir.cwd();
    for (list) |path| {
        const stat = cwd.statFile(utils.currentIo(), path, .{}) catch continue;
        if (since) |t| if (stat.mtime.nanoseconds < t) continue;
        try paths.append(allocator, try allocator.dupe(u8, path));
    }
    if (paths.items.len == 0) {
        paths.deinit(allocator);
        return null;
    }
    return try paths.toOwnedSlice(allocator);
}

/// Delete the package files that an interrupted build in clone_dir wrote
/// to PKGDEST since `since`, with their signatures. makepkg writes straight
/// into PKGDEST and leaves a half-written file when stopped, which the next
/// run would take for built. `list` is the --packagelist result, if known.
pub fn removeInterruptedOutput(allocator: Allocator, clone_dir: []const u8, list: ?[]const []const u8, since: i96) void {
    const fresh_list = if (list == null) packageList(allocator, clone_dir, null) catch null else null;
    defer freePaths(allocator, fresh_list);
    const names = list orelse fresh_list orelse return;
    const written = (existingPaths(allocator, names, since) catch null) orelse return;
    defer freePaths(allocator, written);

    const cwd = std.Io.Dir.cwd();
    const io = utils.currentIo();
    for (written) |path| {
        cwd.deleteFile(io, path) catch {};
        var sig_buf: [std.fs.max_path_bytes]u8 = undefined;
        const sig = std.fmt.bufPrint(&sig_buf, "{s}.sig", .{path}) catch continue;
        cwd.deleteFile(io, sig) catch {};
    }
}

/// Return the exact package file paths produced by the build in clone_dir.
/// Reuses `list` (from packageList before the build) when it names files
/// written since `since`, or as-is when nothing was built (`since` null);
/// otherwise asks `makepkg --packagelist` again. Returns null when no file
/// is found so callers fall back to the directory-scan approach. Caller
/// frees with freePaths.
pub fn collectBuiltPackagePaths(
    allocator: Allocator,
    clone_dir: []const u8,
    list: ?[]const []const u8,
    since: ?i96,
    chroot_conf: ?ChrootConf,
) !?[]const []const u8 {
    if (list) |l| {
        if (try existingPaths(allocator, l, since)) |paths| return paths;
    }
    const fresh = try packageList(allocator, clone_dir, chroot_conf) orelse return null;
    defer freePaths(allocator, fresh);
    return existingPaths(allocator, fresh, null);
}

// ── Tests ───────────────────────────────────────────────────────────

const testing = std.testing;

fn writeWithMtime(dir: std.Io.Dir, name: []const u8, ns: i96) !void {
    try dir.writeFile(testing.io, .{ .sub_path = name, .data = "pkg" });
    const file = try dir.openFile(testing.io, name, .{ .mode = .read_write });
    defer file.close(testing.io);
    try file.setTimestamps(testing.io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = ns } } });
}

test "removeInterruptedOutput deletes only what the interrupted build wrote" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.Io.Dir.realPathFileAlloc(tmp.dir, testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);

    const start: i96 = 1_000 * std.time.ns_per_s;
    // Half-written by the interrupted build, with a signature.
    try writeWithMtime(tmp.dir, "foo-2-1-x86_64.pkg.tar.zst", start + std.time.ns_per_s);
    try writeWithMtime(tmp.dir, "foo-2-1-x86_64.pkg.tar.zst.sig", start + std.time.ns_per_s);
    // A complete package from an earlier build.
    try writeWithMtime(tmp.dir, "bar-1-1-x86_64.pkg.tar.zst", start - 3600 * std.time.ns_per_s);

    const foo = try std.fs.path.join(testing.allocator, &.{ root, "foo-2-1-x86_64.pkg.tar.zst" });
    defer testing.allocator.free(foo);
    const bar = try std.fs.path.join(testing.allocator, &.{ root, "bar-1-1-x86_64.pkg.tar.zst" });
    defer testing.allocator.free(bar);

    removeInterruptedOutput(testing.allocator, root, &.{ foo, bar }, start);

    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "foo-2-1-x86_64.pkg.tar.zst", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "foo-2-1-x86_64.pkg.tar.zst.sig", .{}));
    try tmp.dir.access(testing.io, "bar-1-1-x86_64.pkg.tar.zst", .{});
}

test "existingPaths keeps only files written since the build started" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.Io.Dir.realPathFileAlloc(tmp.dir, testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);

    const start: i96 = 1_000 * std.time.ns_per_s;
    try writeWithMtime(tmp.dir, "new.pkg.tar.zst", start + std.time.ns_per_s);
    try writeWithMtime(tmp.dir, "old.pkg.tar.zst", start - 3600 * std.time.ns_per_s);

    const new_path = try std.fs.path.join(testing.allocator, &.{ root, "new.pkg.tar.zst" });
    defer testing.allocator.free(new_path);
    const old_path = try std.fs.path.join(testing.allocator, &.{ root, "old.pkg.tar.zst" });
    defer testing.allocator.free(old_path);
    const missing_path = try std.fs.path.join(testing.allocator, &.{ root, "debug.pkg.tar.zst" });
    defer testing.allocator.free(missing_path);
    const list: []const []const u8 = &.{ new_path, old_path, missing_path };

    // After a build: the stale file and the missing one are dropped.
    const fresh = (try existingPaths(testing.allocator, list, start)).?;
    defer freePaths(testing.allocator, fresh);
    try testing.expectEqual(@as(usize, 1), fresh.len);
    try testing.expectEqualStrings(new_path, fresh[0]);

    // Nothing built (already-built skip): every existing file counts.
    const existing = (try existingPaths(testing.allocator, list, null)).?;
    defer freePaths(testing.allocator, existing);
    try testing.expectEqual(@as(usize, 2), existing.len);

    // pkgver() moved the version: no listed file is fresh, so the caller
    // must ask makepkg again.
    try testing.expect(try existingPaths(testing.allocator, &.{old_path}, start) == null);

    try testing.expect(allPackagesBuilt(&.{ new_path, old_path }));
    try testing.expect(!allPackagesBuilt(list));
    try testing.expect(!allPackagesBuilt(null));
}

test "allPackagesBuilt lets a listed debug package be missing" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.Io.Dir.realPathFileAlloc(tmp.dir, testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "foo-1.0-1-x86_64.pkg.tar.zst", .data = "pkg" });

    const pkg = try std.fs.path.join(testing.allocator, &.{ root, "foo-1.0-1-x86_64.pkg.tar.zst" });
    defer testing.allocator.free(pkg);
    const debug = try std.fs.path.join(testing.allocator, &.{ root, "foo-debug-1.0-1-x86_64.pkg.tar.zst" });
    defer testing.allocator.free(debug);
    const split = try std.fs.path.join(testing.allocator, &.{ root, "foo-docs-1.0-1-x86_64.pkg.tar.zst" });
    defer testing.allocator.free(split);

    try testing.expect(allPackagesBuilt(&.{ pkg, debug }));
    try testing.expect(!allPackagesBuilt(&.{ pkg, debug, split }));
}
