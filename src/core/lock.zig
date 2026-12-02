//! The lock that lets one aurodle or pacsaur run at a time change the local
//! repository and the clones: an exclusive flock on a file in the cache
//! root. The kernel drops it when the process ends, however it ends, so no
//! stale lock is left behind.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const file_name = "aurodle.lock";

pub const Lock = struct {
    file: std.Io.File,
    io: std.Io,

    /// Take the lock without waiting, creating `cache_root` if needed.
    /// `error.Locked` when another run holds it.
    pub fn acquire(allocator: Allocator, io: std.Io, cache_root: []const u8) !Lock {
        const cwd = std.Io.Dir.cwd();
        try std.Io.Dir.createDirPath(cwd, io, cache_root);
        const path = try std.fs.path.join(allocator, &.{ cache_root, file_name });
        defer allocator.free(path);

        const file = std.Io.Dir.createFile(cwd, io, path, .{
            .truncate = false,
            .lock = .exclusive,
            .lock_nonblocking = true,
        }) catch |err| switch (err) {
            error.WouldBlock => return error.Locked,
            else => |e| return e,
        };
        return .{ .file = file, .io = io };
    }

    pub fn release(self: Lock) void {
        self.file.close(self.io);
    }
};

test "a held lock cannot be taken again until released" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.Io.Dir.realPathFileAlloc(tmp.dir, testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);
    const cache_root = try std.fs.path.join(testing.allocator, &.{ root, "cache" });
    defer testing.allocator.free(cache_root);

    // flock locks belong to an open file, so a second open conflicts even
    // within one process.
    const first = try Lock.acquire(testing.allocator, testing.io, cache_root);
    try testing.expectError(error.Locked, Lock.acquire(testing.allocator, testing.io, cache_root));
    first.release();

    const again = try Lock.acquire(testing.allocator, testing.io, cache_root);
    again.release();
}
