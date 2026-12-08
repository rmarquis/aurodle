//! PGP keys that makepkg needs to check source signatures: the
//! `validpgpkeys` of a package's .SRCINFO, looked up in and imported into
//! the user's keyring with gpg.

const std = @import("std");
const Allocator = std.mem.Allocator;
const utils = @import("utils.zig");

/// Append the `validpgpkeys` values of a .SRCINFO to `keys`, skipping
/// those already in it. The appended slices point into `srcinfo`.
pub fn collectValidPgpKeys(
    allocator: Allocator,
    srcinfo: []const u8,
    keys: *std.ArrayListUnmanaged([]const u8),
) !void {
    var lines = std.mem.splitScalar(u8, srcinfo, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        const prefix = "validpgpkeys = ";
        if (!std.mem.startsWith(u8, trimmed, prefix)) continue;
        const key = std.mem.trim(u8, trimmed[prefix.len..], " \t");
        if (key.len == 0 or contains(keys.items, key)) continue;
        try keys.append(allocator, key);
    }
}

fn contains(items: []const []const u8, needle: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

/// Whether `key` is in the user's keyring.
pub fn isInKeyring(allocator: Allocator, key: []const u8) bool {
    const result = utils.runCommand(allocator, &.{ "gpg", "--batch", "--list-keys", key }) catch return false;
    defer result.deinit(allocator);
    return result.success();
}

/// Import `keys` into the user's keyring from the keyserver, with gpg's
/// output on the terminal. Returns gpg's exit code.
pub fn receiveKeys(allocator: Allocator, keys: []const []const u8) !u8 {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &.{ "gpg", "--recv-keys" });
    try argv.appendSlice(allocator, keys);
    return utils.runInteractive(allocator, argv.items, null);
}

// ── Tests ────────────────────────────────────────────────────────────

const testing = std.testing;

test "collectValidPgpKeys reads every validpgpkeys line" {
    const srcinfo = "pkgbase = foo\n" ++
        "\tpkgver = 1.0\n" ++
        "\tsource = foo-1.0.tar.gz.sig\n" ++
        "\tvalidpgpkeys = 0123456789ABCDEF0123456789ABCDEF01234567\n" ++
        "\tvalidpgpkeys = 89ABCDEF0123456789ABCDEF0123456789ABCDEF\n" ++
        "\npkgname = foo\n";
    var keys: std.ArrayListUnmanaged([]const u8) = .empty;
    defer keys.deinit(testing.allocator);
    try collectValidPgpKeys(testing.allocator, srcinfo, &keys);
    try testing.expectEqual(@as(usize, 2), keys.items.len);
    try testing.expectEqualStrings("0123456789ABCDEF0123456789ABCDEF01234567", keys.items[0]);
    try testing.expectEqualStrings("89ABCDEF0123456789ABCDEF0123456789ABCDEF", keys.items[1]);
}

test "collectValidPgpKeys skips keys already collected" {
    const srcinfo = "pkgbase = foo\n\tvalidpgpkeys = AAAA\n\tvalidpgpkeys = AAAA\r\n";
    var keys: std.ArrayListUnmanaged([]const u8) = .empty;
    defer keys.deinit(testing.allocator);
    try collectValidPgpKeys(testing.allocator, srcinfo, &keys);
    try collectValidPgpKeys(testing.allocator, "pkgbase = bar\n\tvalidpgpkeys = AAAA\n", &keys);
    try testing.expectEqual(@as(usize, 1), keys.items.len);
}

test "collectValidPgpKeys finds nothing without validpgpkeys" {
    const srcinfo = "pkgbase = foo\n\tpkgver = 1\n\tvalidpgpkeysx = AAAA\n";
    var keys: std.ArrayListUnmanaged([]const u8) = .empty;
    defer keys.deinit(testing.allocator);
    try collectValidPgpKeys(testing.allocator, srcinfo, &keys);
    try testing.expectEqual(@as(usize, 0), keys.items.len);
}
