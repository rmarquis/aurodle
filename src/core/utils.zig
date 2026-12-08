const std = @import("std");
const Allocator = std.mem.Allocator;

/// The program's I/O implementation, set from `init.io` in `main`. All
/// production I/O goes through currentIo(). std.Options.debug_io is a
/// separate single-threaded instance reserved for std.debug, and it cannot
/// spawn processes. The default only covers code running before main sets
/// this.
pub var global_io: std.Io = std.Options.debug_io;

/// The I/O implementation to use: the program's, or std.testing.io in tests.
pub fn currentIo() std.Io {
    return if (@import("builtin").is_test) std.testing.io else global_io;
}

// ── Buffered stdout ─────────────────────────────────────────────────────

var stdout_buffer: [4096]u8 = undefined;
var stdout_file_writer: ?std.Io.File.Writer = null;

/// Process-wide buffered stdout. Output is only written when the buffer
/// fills or flushStdout() is called, so call it before anything else
/// reaches the terminal: prompts and stdin reads, child processes, stderr
/// messages, and exit.
pub fn stdout() *std.Io.Writer {
    if (stdout_file_writer == null) {
        stdout_file_writer = std.Io.File.stdout().writerStreaming(currentIo(), &stdout_buffer);
    }
    return &stdout_file_writer.?.interface;
}

/// Write out anything buffered by stdout(). Errors (e.g. a closed pipe)
/// are ignored: there is nowhere left to report them.
///
/// Returns without touching the writer when nothing is buffered, so worker
/// tasks in parallelFor (which spawn processes via runCommand) only read it.
pub fn flushStdout() void {
    if (stdout_file_writer) |*w| {
        if (w.interface.end == 0) return;
        w.interface.flush() catch {};
    }
}

// ── Parallel work ───────────────────────────────────────────────────────

/// Upper bound on concurrent jobs for network-bound work (git clone/pull,
/// makepkg source fetches). High enough to hide latency, low enough to be
/// polite to the AUR.
pub const max_parallel_jobs = 8;

/// Call `func(ctx, i)` for every `i` in `0..n`, on up to `max_jobs`
/// concurrent tasks (the calling thread is one of them). Iterations run in
/// any order and must only touch their own data; collect results into
/// per-index slots and report them afterwards. Falls back to running
/// inline when the Io implementation has no concurrency to offer.
pub fn parallelFor(n: usize, max_jobs: usize, ctx: anytype, comptime func: fn (@TypeOf(ctx), usize) void) void {
    if (n == 0) return;
    const Shared = struct {
        next: std.atomic.Value(usize) = .init(0),
        n: usize,
        ctx: @TypeOf(ctx),

        fn work(shared: *@This()) void {
            while (true) {
                const i = shared.next.fetchAdd(1, .monotonic);
                if (i >= shared.n) return;
                func(shared.ctx, i);
            }
        }
    };
    var shared: Shared = .{ .n = n, .ctx = ctx };

    // Workers must not write to stdout; make sure nothing is pending.
    flushStdout();

    const io = currentIo();
    var group: std.Io.Group = .init;
    const helpers = @min(n, @max(max_jobs, 1)) - 1;
    for (0..helpers) |_| {
        group.concurrent(io, Shared.work, .{&shared}) catch break;
    }
    Shared.work(&shared);
    group.await(io) catch {};
}

test "parallelFor visits every index exactly once" {
    const Ctx = struct {
        hits: []std.atomic.Value(u32),
        fn visit(c: *const @This(), i: usize) void {
            _ = c.hits[i].fetchAdd(1, .monotonic);
        }
    };
    var hits: [50]std.atomic.Value(u32) = @splat(.init(0));
    const ctx: Ctx = .{ .hits = &hits };
    parallelFor(hits.len, 4, &ctx, Ctx.visit);
    for (hits) |h| try std.testing.expectEqual(@as(u32, 1), h.load(.monotonic));

    parallelFor(0, 4, &ctx, Ctx.visit); // no-op
    parallelFor(3, 0, &ctx, Ctx.visit); // max_jobs 0 still runs inline
    for (hits[0..3]) |h| try std.testing.expectEqual(@as(u32, 2), h.load(.monotonic));
}

/// Max output size we'll capture from a child process.
const MAX_OUTPUT = 10 * 1024 * 1024;

pub const ProcessResult = struct {
    exit_code: u8,
    stdout: []const u8,
    stderr: []const u8,

    pub fn deinit(self: ProcessResult, allocator: Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }

    pub fn success(self: ProcessResult) bool {
        return self.exit_code == 0;
    }
};

fn termToExitCode(term: std.process.Child.Term) u8 {
    return switch (term) {
        .exited => |code| code,
        .signal => |sig| @truncate(128 +| @as(u16, @intCast(@backingInt(sig)))),
        else => 1,
    };
}

/// Spawn a child process, capture stdout and stderr, wait for completion.
///
/// Both stdout and stderr are fully captured into memory. This is appropriate
/// for short-lived commands (git, repo-add) where output is small.
pub fn runCommand(
    allocator: Allocator,
    argv: []const []const u8,
) !ProcessResult {
    return runCommandIn(allocator, argv, null);
}

/// Like runCommand but with an explicit working directory.
pub fn runCommandIn(
    allocator: Allocator,
    argv: []const []const u8,
    cwd: ?[]const u8,
) !ProcessResult {
    if (argv.len == 0) return error.SpawnFailed;
    // The child may still talk to the terminal (e.g. a sudo prompt).
    flushStdout();

    const io = currentIo();
    const result = try std.process.run(allocator, io, .{
        .argv = argv,
        .cwd = if (cwd) |p| .{ .path = p } else .inherit,
    });

    return .{
        .exit_code = termToExitCode(result.term),
        .stdout = result.stdout,
        .stderr = result.stderr,
    };
}

/// Spawn a process with inherited stdio (stdin/stdout/stderr).
/// Returns only the exit code. Use for long-running interactive commands
/// like makepkg where the user needs real-time terminal output.
pub fn runInteractive(
    allocator: Allocator,
    argv: []const []const u8,
    cwd: ?[]const u8,
) !u8 {
    if (argv.len == 0) return error.SpawnFailed;
    _ = allocator;
    flushStdout();

    const io = currentIo();
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .cwd = if (cwd) |p| .{ .path = p } else .inherit,
    });
    const term = try child.wait(io);
    return termToExitCode(term);
}

/// Check if a binary exists on PATH.
pub fn findOnPath(name: []const u8) bool {
    const path_ptr = std.c.getenv("PATH") orelse return false;
    const path_env = std.mem.span(path_ptr);
    var iter = std.mem.tokenizeScalar(u8, path_env, ':');
    while (iter.next()) |dir| {
        // Use a stack buffer to avoid allocation.
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const full = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, name }) catch continue;
        std.Io.Dir.accessAbsolute(currentIo(), full, .{}) catch continue;
        return true;
    }
    return false;
}

/// Expand ~ at the start of a path to $HOME.
/// Does NOT handle ~user syntax — only ~/path.
/// Returns a newly allocated string.
pub fn expandHome(allocator: Allocator, path: []const u8) ![]u8 {
    if (path.len == 0) return try allocator.dupe(u8, path);

    if (path[0] == '~') {
        const home = if (std.c.getenv("HOME")) |p| std.mem.span(p) else return error.NoHomeDirectory;
        if (path.len == 1) {
            return try allocator.dupe(u8, home);
        }
        if (path[1] == '/') {
            return try std.fmt.allocPrint(allocator, "{s}{s}", .{ home, path[1..] });
        }
    }

    return try allocator.dupe(u8, path);
}

/// Check if a path exists and is a directory.
pub fn dirExists(path: []const u8) bool {
    const stat = std.Io.Dir.statFile(std.Io.Dir.cwd(), currentIo(), path, .{}) catch return false;
    return stat.kind == .directory;
}

/// Whether `names` contains `name`.
pub fn containsString(names: []const []const u8, name: []const u8) bool {
    for (names) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}

// ── Tests ────────────────────────────────────────────────────────────────

test "containsString compares whole strings" {
    const names: []const []const u8 = &.{ "foo", "bar" };
    try std.testing.expect(containsString(names, "bar"));
    try std.testing.expect(!containsString(names, "ba"));
    try std.testing.expect(!containsString(&.{}, "foo"));
}

test "runCommand captures stdout and stderr" {
    const result = try runCommand(std.testing.allocator, &.{
        "sh", "-c", "echo hello && echo error >&2",
    });
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u8, 0), result.exit_code);
    try std.testing.expectEqualStrings("hello\n", result.stdout);
    try std.testing.expectEqualStrings("error\n", result.stderr);
}

test "runCommand returns nonzero exit code on failure" {
    const result = try runCommand(std.testing.allocator, &.{
        "sh", "-c", "exit 42",
    });
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u8, 42), result.exit_code);
}

test "runCommand success helper" {
    const ok = try runCommand(std.testing.allocator, &.{"true"});
    defer ok.deinit(std.testing.allocator);
    try std.testing.expect(ok.success());

    const fail = try runCommand(std.testing.allocator, &.{"false"});
    defer fail.deinit(std.testing.allocator);
    try std.testing.expect(!fail.success());
}

test "runCommandIn uses specified working directory" {
    const result = try runCommandIn(std.testing.allocator, &.{
        "pwd",
    }, "/tmp");
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("/tmp\n", result.stdout);
}

test "runCommand maps signal termination to 128+signal" {
    const result = try runCommand(std.testing.allocator, &.{
        "sh", "-c", "kill -TERM $$",
    });
    defer result.deinit(std.testing.allocator);

    // SIGTERM = 15, so exit code = 128 + 15 = 143
    try std.testing.expectEqual(@as(u8, 143), result.exit_code);
}

test "runCommand empty argv returns SpawnFailed" {
    const empty: []const []const u8 = &.{};
    try std.testing.expectError(error.SpawnFailed, runCommand(std.testing.allocator, empty));
}

test "expandHome replaces tilde with HOME" {
    const result = try expandHome(std.testing.allocator, "~/foo/bar");
    defer std.testing.allocator.free(result);

    const home = std.mem.span(std.c.getenv("HOME").?);
    const expected = try std.fmt.allocPrint(std.testing.allocator, "{s}/foo/bar", .{home});
    defer std.testing.allocator.free(expected);

    try std.testing.expectEqualStrings(expected, result);
}

test "expandHome returns non-tilde paths unchanged" {
    const result = try expandHome(std.testing.allocator, "/absolute/path");
    defer std.testing.allocator.free(result);

    try std.testing.expectEqualStrings("/absolute/path", result);
}

test "expandHome handles bare tilde" {
    const result = try expandHome(std.testing.allocator, "~");
    defer std.testing.allocator.free(result);

    const home = std.mem.span(std.c.getenv("HOME").?);
    try std.testing.expectEqualStrings(home, result);
}

test "expandHome returns empty string unchanged" {
    const result = try expandHome(std.testing.allocator, "");
    defer std.testing.allocator.free(result);

    try std.testing.expectEqualStrings("", result);
}

test "expandHome does not expand ~user syntax" {
    const result = try expandHome(std.testing.allocator, "~nobody/foo");
    defer std.testing.allocator.free(result);

    try std.testing.expectEqualStrings("~nobody/foo", result);
}

test "findOnPath finds existing binary" {
    // /usr/bin/env should exist on any POSIX system.
    try std.testing.expect(findOnPath("env"));
}

test "findOnPath returns false for nonexistent binary" {
    try std.testing.expect(!findOnPath("this_binary_should_not_exist_xyz_42"));
}
