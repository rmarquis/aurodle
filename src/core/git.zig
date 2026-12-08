const std = @import("std");
const Allocator = std.mem.Allocator;
const utils = @import("utils.zig");
const aur_url = @import("aur_url.zig");

pub const DEFAULT_CACHE_SUBDIR = ".cache/aurodle";

// ── Result Types ────────────────────────────────────────────────────────

pub const CloneResult = enum { cloned, already_exists };
pub const UpdateResult = enum { updated, up_to_date };
/// Result of cloneOrFetch.
pub const CloneOrFetchResult = enum {
    /// Freshly cloned: there is no earlier version to compare with.
    cloned,
    /// The cached clone was invalid and has been cloned again.
    reCloned,
    /// The AUR has commits beyond HEAD. They are fetched but not applied:
    /// HEAD stays at the version last accepted, so `HEAD..@{upstream}` is
    /// what changed since. applyUpstream moves to them.
    pending,
    /// HEAD is the AUR's current state.
    unchanged,
};

pub const FileEntry = struct {
    name: []const u8,
    size: u64,
    is_pkgbuild: bool,
    is_install: bool,
};

// ── Errors ──────────────────────────────────────────────────────────────

pub const GitError = error{
    CloneFailed,
    PullFailed,
    NotCloned,
    InvalidRepository,
    InvalidFilePath,
    GitConfigFailed,
    NoHomeDirectory,
    SpawnFailed,
};

// ── Public API ──────────────────────────────────────────────────────────

/// Environment values that decide where clones live.
pub const CacheEnv = struct {
    aurdest: ?[]const u8 = null,
    xdg_cache_home: ?[]const u8 = null,
    home: ?[]const u8 = null,
};

/// Resolve the cache root from the process environment.
/// See cacheRootFrom for the lookup order. Caller owns the result.
pub fn defaultCacheRoot(allocator: Allocator) ![]u8 {
    return cacheRootFrom(allocator, .{
        .aurdest = nonEmptyEnv("AURDEST"),
        .xdg_cache_home = nonEmptyEnv("XDG_CACHE_HOME"),
        .home = nonEmptyEnv("HOME"),
    });
}

/// Resolve the cache root: $AURDEST if set, otherwise
/// $XDG_CACHE_HOME/aurodle, otherwise ~/.cache/aurodle. Empty values count
/// as unset, and a relative XDG_CACHE_HOME is ignored as the XDG Base
/// Directory spec requires. Caller owns the result.
pub fn cacheRootFrom(allocator: Allocator, env: CacheEnv) ![]u8 {
    if (env.aurdest) |dir| return allocator.dupe(u8, dir);
    if (env.xdg_cache_home) |dir| {
        if (std.fs.path.isAbsolute(dir)) return std.fs.path.join(allocator, &.{ dir, "aurodle" });
    }
    const home = env.home orelse return error.NoHomeDirectory;
    return std.fs.path.join(allocator, &.{ home, DEFAULT_CACHE_SUBDIR });
}

fn nonEmptyEnv(name: [*:0]const u8) ?[]const u8 {
    const value = std.mem.span(std.c.getenv(name) orelse return null);
    return if (value.len > 0) value else null;
}

/// Get the full clone directory path for a pkgbase.
pub fn cloneDir(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) ![]u8 {
    return std.fs.path.join(allocator, &.{ cache_root, pkgbase });
}

/// Check if a package has been cloned (directory exists with .git/).
pub fn isCloned(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) !bool {
    const git_dir = try std.fs.path.join(allocator, &.{ cache_root, pkgbase, ".git" });
    defer allocator.free(git_dir);
    return dirExists(git_dir);
}

/// Clone an AUR package repository by pkgbase.
///
/// Idempotent: if the clone directory already exists, returns .already_exists
/// without touching it. On failure, any partial directory is cleaned up.
///
/// The caller is responsible for pkgname→pkgbase resolution via AUR RPC.
pub fn clone(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) !CloneResult {
    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);

    if (dirExists(dest)) return .already_exists;

    // Ensure parent directory exists
    if (std.fs.path.dirname(dest)) |parent| {
        std.Io.Dir.createDirPath(std.Io.Dir.cwd(), utils.currentIo(), parent) catch {};
    }

    const url = try cloneUrl(allocator, pkgbase);
    defer allocator.free(url);

    const result = utils.runCommand(allocator, &.{
        "git", "clone", "--depth=1", url, dest,
    }) catch {
        // git binary not found or spawn failure
        std.Io.Dir.deleteTree(std.Io.Dir.cwd(), utils.currentIo(), dest) catch {};
        return error.CloneFailed;
    };
    defer result.deinit(allocator);

    if (!result.success()) {
        std.Io.Dir.deleteTree(std.Io.Dir.cwd(), utils.currentIo(), dest) catch {};
        return error.CloneFailed;
    }

    return .cloned;
}

/// Update an existing clone to the AUR's current state: fetch, then
/// applyUpstream. Returns .updated if HEAD changed, .up_to_date if not.
pub fn update(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) !UpdateResult {
    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);

    if (!dirExists(dest)) return error.NotCloned;
    _ = try fetchIn(allocator, dest);
    return if (try applyIn(allocator, dest)) .updated else .up_to_date;
}

/// Clone if not present, otherwise fetch the AUR's state without
/// touching HEAD or the working tree (see CloneOrFetchResult.pending).
/// If the existing directory is a corrupt/invalid repository, it is
/// deleted and re-cloned.
pub fn cloneOrFetch(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) !CloneOrFetchResult {
    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);

    if (!dirExists(dest)) {
        _ = try clone(allocator, cache_root, pkgbase);
        return .cloned;
    }
    if (fetchIn(allocator, dest)) |pending| {
        return if (pending) .pending else .unchanged;
    } else |err| switch (err) {
        error.InvalidRepository => {
            std.Io.Dir.deleteTree(std.Io.Dir.cwd(), utils.currentIo(), dest) catch {};
            _ = try clone(allocator, cache_root, pkgbase);
            return .reCloned;
        },
        else => return err,
    }
}

/// Move a clone to the fetched AUR state, once its changes have been
/// accepted. Does nothing if HEAD is already there. Returns true if HEAD
/// moved.
pub fn applyUpstream(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) !bool {
    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);

    if (!dirExists(dest)) return error.NotCloned;
    return applyIn(allocator, dest);
}

/// The git config key holding the maintainer of the build files last
/// accepted, empty for an orphaned package.
const maintainer_key = "aurodle.maintainer";

/// The maintainer recorded when the clone's build files were last
/// accepted (see recordMaintainer): null if none was, empty if the package
/// was orphaned then. Caller frees.
pub fn acceptedMaintainer(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) !?[]u8 {
    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);
    if (!dirExists(dest)) return null;

    const result = try utils.runCommandIn(allocator, &.{ "git", "config", "--local", "--get", maintainer_key }, dest);
    defer result.deinit(allocator);
    if (!result.success()) return null;
    return try allocator.dupe(u8, std.mem.trimEnd(u8, result.stdout, "\n"));
}

/// Record `maintainer` (null for an orphaned package) as the maintainer of
/// the build files just accepted.
pub fn recordMaintainer(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8, maintainer: ?[]const u8) !void {
    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);

    const result = try utils.runCommandIn(allocator, &.{ "git", "config", "--local", maintainer_key, maintainer orelse "" }, dest);
    defer result.deinit(allocator);
    if (!result.success()) return error.GitConfigFailed;
}

/// List all tracked files in the clone directory.
/// Uses `git ls-files`. PKGBUILD is always listed first.
pub fn listFiles(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8) ![]FileEntry {
    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);

    if (!dirExists(dest)) return error.NotCloned;

    const result = try utils.runCommandIn(allocator, &.{ "git", "ls-files" }, dest);
    defer result.deinit(allocator);

    if (!result.success()) return error.InvalidRepository;

    var entries: std.ArrayListUnmanaged(FileEntry) = .empty;
    errdefer {
        for (entries.items) |entry| allocator.free(entry.name);
        entries.deinit(allocator);
    }
    var pkgbuild_entry: ?FileEntry = null;

    const trimmed = std.mem.trim(u8, result.stdout, "\n");
    if (trimmed.len == 0) {
        return entries.toOwnedSlice(allocator);
    }

    var lines = std.mem.splitScalar(u8, trimmed, '\n');
    while (lines.next()) |filename| {
        if (filename.len == 0) continue;

        const full_path = try std.fs.path.join(allocator, &.{ dest, filename });
        defer allocator.free(full_path);

        const size: u64 = blk: {
            const stat = std.Io.Dir.statFile(std.Io.Dir.cwd(), utils.currentIo(), full_path, .{}) catch break :blk 0;
            break :blk stat.size;
        };

        const entry = FileEntry{
            .name = try allocator.dupe(u8, filename),
            .size = size,
            .is_pkgbuild = std.mem.eql(u8, filename, "PKGBUILD"),
            .is_install = std.mem.endsWith(u8, filename, ".install"),
        };

        if (entry.is_pkgbuild) {
            pkgbuild_entry = entry;
        } else {
            try entries.append(allocator, entry);
        }
    }

    // PKGBUILD always first — primary review target
    if (pkgbuild_entry) |pb| {
        try entries.insert(allocator, 0, pb);
    }

    return entries.toOwnedSlice(allocator);
}

/// Read a file from the clone directory.
/// Validates the path stays within the clone dir (path traversal guard).
pub fn readFile(allocator: Allocator, cache_root: []const u8, pkgbase: []const u8, filename: []const u8) ![]u8 {
    try validateFilePath(filename);

    const dest = try cloneDir(allocator, cache_root, pkgbase);
    defer allocator.free(dest);

    if (!dirExists(dest)) return error.NotCloned;

    const full_path = try std.fs.path.join(allocator, &.{ dest, filename });
    defer allocator.free(full_path);

    return std.Io.Dir.readFileAlloc(std.Io.Dir.cwd(), utils.currentIo(), full_path, allocator, .limited(1024 * 1024)) catch error.InvalidFilePath;
}

// ── Internal Helpers ────────────────────────────────────────────────────

/// The git URL of `pkgbase` at the AUR address (see aur_url). Caller frees.
pub fn cloneUrl(allocator: Allocator, pkgbase: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/{s}.git", .{ aur_url.base(), pkgbase });
}

/// Point origin at the AUR address (see aur_url), so a clone follows
/// `AUR_URL`. Only an origin with the AUR's layout, `<address>/<pkgbase>.git`,
/// is changed: one the user pointed elsewhere stays. The clone directory
/// is named after its pkgbase. Best effort: a broken clone fails the
/// fetch that follows, which reports it.
fn followAurUrl(allocator: Allocator, dest: []const u8) void {
    const pkgbase = std.fs.path.basename(dest);
    const current = utils.runCommandIn(allocator, &.{ "git", "remote", "get-url", "origin" }, dest) catch return;
    defer current.deinit(allocator);
    if (!current.success()) return;
    const url = cloneUrl(allocator, pkgbase) catch return;
    defer allocator.free(url);
    if (!isAurLayoutUrl(std.mem.trimEnd(u8, current.stdout, "\n"), pkgbase, url)) return;

    const set_url = utils.runCommandIn(allocator, &.{ "git", "remote", "set-url", "origin", url }, dest) catch return;
    set_url.deinit(allocator);
}

/// Whether `origin` is the URL of `pkgbase` at some AUR address, and not
/// already `wanted`.
fn isAurLayoutUrl(origin: []const u8, pkgbase: []const u8, wanted: []const u8) bool {
    if (std.mem.eql(u8, origin, wanted)) return false;
    if (std.mem.indexOf(u8, origin, "://") == null) return false;
    const tail_len = pkgbase.len + "/.git".len;
    if (origin.len <= tail_len) return false;
    const tail = origin[origin.len - tail_len ..];
    return tail[0] == '/' and std.mem.startsWith(u8, tail[1..], pkgbase) and std.mem.endsWith(u8, tail, ".git");
}

test "isAurLayoutUrl matches an AUR URL of the pkgbase only" {
    const wanted = "https://aur.example.org/foo.git";
    try std.testing.expect(isAurLayoutUrl("https://aur.archlinux.org/foo.git", "foo", wanted));
    try std.testing.expect(!isAurLayoutUrl(wanted, "foo", wanted));
    try std.testing.expect(!isAurLayoutUrl("https://aur.archlinux.org/barfoo.git", "foo", wanted));
    try std.testing.expect(!isAurLayoutUrl("https://github.com/alice/foo", "foo", wanted));
    try std.testing.expect(!isAurLayoutUrl("/tmp/upstream/foo.git", "foo", wanted));
}

/// `git fetch`, after followAurUrl. Returns true if the upstream branch
/// now has commits beyond HEAD.
fn fetchIn(allocator: Allocator, dest: []const u8) !bool {
    followAurUrl(allocator, dest);

    const fetch = try utils.runCommandIn(allocator, &.{ "git", "fetch", "--quiet" }, dest);
    defer fetch.deinit(allocator);
    if (!fetch.success()) return error.PullFailed;
    return !try headIsUpstream(allocator, dest);
}

/// Move HEAD and the working tree to the upstream branch, unless HEAD
/// is already there. Returns true if HEAD moved.
fn applyIn(allocator: Allocator, dest: []const u8) !bool {
    // Nothing new: leave the working tree alone. makepkg rewrites pkgver
    // in the PKGBUILD of VCS packages, and later --holdver/--noextract
    // builds rely on that edit.
    if (try headIsUpstream(allocator, dest)) return false;

    // `git merge --ff-only` (or pull) refuses to update a file that was
    // modified locally, which is always the case for a VCS package's
    // PKGBUILD after a build. reset discards local edits instead (makepkg
    // recreates the pkgver one) and follows a rewritten AUR history.
    const reset = try utils.runCommandIn(allocator, &.{ "git", "reset", "--hard", "--quiet", "@{upstream}" }, dest);
    defer reset.deinit(allocator);
    if (!reset.success()) return error.PullFailed;
    return true;
}

fn headIsUpstream(allocator: Allocator, dest: []const u8) !bool {
    const head = try getHead(allocator, dest);
    defer allocator.free(head);
    const upstream = getUpstream(allocator, dest) catch return error.PullFailed;
    defer allocator.free(upstream);
    return std.mem.eql(u8, head, upstream);
}

/// Commit id of the branch's upstream (the fetched AUR state).
fn getUpstream(allocator: Allocator, repo_path: []const u8) ![]u8 {
    const result = try utils.runCommandIn(allocator, &.{ "git", "rev-parse", "@{upstream}" }, repo_path);
    defer result.deinit(allocator);
    if (!result.success()) return error.NoUpstream;
    return try allocator.dupe(u8, std.mem.trim(u8, result.stdout, " \t\n"));
}

fn getHead(allocator: Allocator, repo_path: []const u8) ![]u8 {
    const result = try utils.runCommandIn(allocator, &.{
        "git", "rev-parse", "HEAD",
    }, repo_path);
    defer result.deinit(allocator);

    if (!result.success()) return error.InvalidRepository;

    const trimmed = std.mem.trim(u8, result.stdout, " \t\n");
    return try allocator.dupe(u8, trimmed);
}

/// Validate that a filename doesn't escape the clone directory.
pub fn validateFilePath(filename: []const u8) !void {
    if (filename.len == 0) return error.InvalidFilePath;
    if (filename[0] == '/') return error.InvalidFilePath;

    var it = std.mem.splitScalar(u8, filename, '/');
    while (it.next()) |component| {
        if (std.mem.eql(u8, component, "..")) return error.InvalidFilePath;
    }
}

const dirExists = utils.dirExists;
