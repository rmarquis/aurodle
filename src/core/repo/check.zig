//! Completeness check of package files before they are reused: a build
//! killed outright while makepkg compresses a package leaves a truncated
//! file in PKGDEST that would otherwise be taken for built.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utils = @import("../utils.zig");

/// Compressed sizes (`%CSIZE%`) of the package files the repository
/// database lists, by file name.
pub const DbSizes = struct {
    arena: std.heap.ArenaAllocator,
    map: std.StringHashMapUnmanaged(u64) = .empty,

    pub fn deinit(self: *DbSizes) void {
        self.arena.deinit();
    }

    /// Read the sizes from the database at `db_path`. An unreadable or
    /// missing database lists nothing.
    pub fn read(allocator: Allocator, db_path: []const u8) !DbSizes {
        var result: DbSizes = .{ .arena = .init(allocator) };
        errdefer result.deinit();
        const arena = result.arena.allocator();

        const output = utils.runCommand(arena, &.{ "bsdtar", "-xOf", db_path }) catch return result;
        if (!output.success()) return result;
        try parseDbSizes(arena, output.stdout, &result.map);
        return result;
    }
};

/// Collect `%FILENAME%` → `%CSIZE%` from concatenated `desc` files. As in
/// clean.parseDbDescs, field names are only recognized after a blank line.
/// Keys point into `text`.
pub fn parseDbSizes(allocator: Allocator, text: []const u8, map: *std.StringHashMapUnmanaged(u64)) !void {
    var filename: ?[]const u8 = null;
    var at_field = true;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) {
            at_field = true;
            continue;
        }
        if (!at_field) continue;
        at_field = false;

        const value = lines.peek() orelse break;
        if (std.mem.eql(u8, line, "%FILENAME%")) {
            filename = value;
        } else if (std.mem.eql(u8, line, "%CSIZE%")) {
            const f = filename orelse continue;
            const size = std.fmt.parseInt(u64, value, 10) catch continue;
            try map.put(allocator, f, size);
            filename = null;
        }
    }
}

/// Whether the package file at `path` is complete: its size is the
/// database's when the database lists it, otherwise `bsdtar -t` reads it
/// through.
pub fn isComplete(allocator: Allocator, path: []const u8, sizes: *const DbSizes) bool {
    if (sizes.map.get(std.fs.path.basename(path))) |csize| {
        const stat = std.Io.Dir.cwd().statFile(utils.currentIo(), path, .{}) catch return false;
        return stat.size == csize;
    }
    const result = utils.runCommand(allocator, &.{ "bsdtar", "-tf", path }) catch return false;
    defer result.deinit(allocator);
    return result.success();
}

/// Delete a damaged package file and its signature.
pub fn deleteWithSignature(allocator: Allocator, path: []const u8) void {
    const io = utils.currentIo();
    std.Io.Dir.deleteFile(std.Io.Dir.cwd(), io, path) catch {};
    const sig = std.fmt.allocPrint(allocator, "{s}.sig", .{path}) catch return;
    defer allocator.free(sig);
    std.Io.Dir.deleteFile(std.Io.Dir.cwd(), io, sig) catch {};
}

// ── Tests ────────────────────────────────────────────────────────────

const testing = std.testing;

test "parseDbSizes maps each file name to its CSIZE" {
    const text =
        \\%FILENAME%
        \\foo-1-1-x86_64.pkg.tar.zst
        \\
        \\%NAME%
        \\foo
        \\
        \\%CSIZE%
        \\1234
        \\
        \\%FILENAME%
        \\bar-2-1-any.pkg.tar.zst
        \\
        \\%NAME%
        \\bar
        \\
        \\%DESC%
        \\%CSIZE%
        \\
        \\%CSIZE%
        \\99
        \\
    ;
    var map: std.StringHashMapUnmanaged(u64) = .empty;
    defer map.deinit(testing.allocator);
    try parseDbSizes(testing.allocator, text, &map);
    try testing.expectEqual(@as(u32, 2), map.count());
    try testing.expectEqual(@as(u64, 1234), map.get("foo-1-1-x86_64.pkg.tar.zst").?);
    try testing.expectEqual(@as(u64, 99), map.get("bar-2-1-any.pkg.tar.zst").?);
}

test "parseDbSizes skips an entry without a valid CSIZE" {
    const text = "%FILENAME%\nfoo-1-1-any.pkg.tar.zst\n\n%CSIZE%\nabc\n";
    var map: std.StringHashMapUnmanaged(u64) = .empty;
    defer map.deinit(testing.allocator);
    try parseDbSizes(testing.allocator, text, &map);
    try testing.expectEqual(@as(u32, 0), map.count());
}

fn writeFile(dir: std.Io.Dir, name: []const u8, data: []const u8) !void {
    try std.Io.Dir.writeFile(dir, testing.io, .{ .sub_path = name, .data = data });
}

/// Absolute path of `name` in `tmp`. Caller frees.
fn tmpPath(tmp: std.testing.TmpDir, name: []const u8) ![]u8 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = try std.Io.Dir.realPathFile(tmp.dir, testing.io, ".", &buf);
    return std.fs.path.join(testing.allocator, &.{ buf[0..n], name });
}

test "isComplete compares the size when the database lists the file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFile(tmp.dir, "foo-1-1-any.pkg.tar.zst", "12345");
    const path = try tmpPath(tmp, "foo-1-1-any.pkg.tar.zst");
    defer testing.allocator.free(path);

    var sizes: DbSizes = .{ .arena = .init(testing.allocator) };
    defer sizes.deinit();
    try sizes.map.put(sizes.arena.allocator(), "foo-1-1-any.pkg.tar.zst", 5);
    try testing.expect(isComplete(testing.allocator, path, &sizes));

    sizes.map.putAssumeCapacity("foo-1-1-any.pkg.tar.zst", 6);
    try testing.expect(!isComplete(testing.allocator, path, &sizes));
}

test "isComplete test-reads a file the database does not list" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFile(tmp.dir, "foo-1-1-any.pkg.tar.zst", "not an archive");
    const path = try tmpPath(tmp, "foo-1-1-any.pkg.tar.zst");
    defer testing.allocator.free(path);

    var sizes: DbSizes = .{ .arena = .init(testing.allocator) };
    defer sizes.deinit();
    try testing.expect(!isComplete(testing.allocator, path, &sizes));
}

test "deleteWithSignature removes the file and its signature" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFile(tmp.dir, "foo.pkg.tar.zst", "x");
    try writeFile(tmp.dir, "foo.pkg.tar.zst.sig", "x");
    const path = try tmpPath(tmp, "foo.pkg.tar.zst");
    defer testing.allocator.free(path);

    deleteWithSignature(testing.allocator, path);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "foo.pkg.tar.zst", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "foo.pkg.tar.zst.sig", .{}));
}
