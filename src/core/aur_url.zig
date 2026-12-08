//! The AUR address, for the RPC, git clones and package pages:
//! `$AUR_URL` if set, otherwise the official AUR.

const std = @import("std");

pub const default = "https://aur.archlinux.org";

/// The AUR address, without a trailing slash.
pub fn base() []const u8 {
    const env = if (std.c.getenv("AUR_URL")) |p| std.mem.span(p) else null;
    return baseFrom(env);
}

/// The AUR address for an `AUR_URL` value: the value without trailing
/// slashes, or `default` when it is unset or empty.
pub fn baseFrom(env: ?[]const u8) []const u8 {
    const value = std.mem.trimEnd(u8, env orelse return default, "/");
    return if (value.len == 0) default else value;
}

const testing = std.testing;

test "baseFrom defaults to the official AUR" {
    try testing.expectEqualStrings(default, baseFrom(null));
    try testing.expectEqualStrings(default, baseFrom(""));
    try testing.expectEqualStrings(default, baseFrom("/"));
}

test "baseFrom drops trailing slashes" {
    try testing.expectEqualStrings("https://aur.example.org", baseFrom("https://aur.example.org//"));
    try testing.expectEqualStrings("http://localhost:8080/aur", baseFrom("http://localhost:8080/aur"));
}
