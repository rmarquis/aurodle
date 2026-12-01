//! Search terms, matched like `pacman -Ss`: POSIX extended regular
//! expressions, case-insensitive, or plain substrings with `literal`.
//!
//! The AUR only searches by substring, so a search is split in two: the
//! AUR is queried with the longest literal run of one term (`pickQuery`),
//! and every term then filters the results (`Filter`).

const std = @import("std");
const c = @import("regex_c");
const Allocator = std.mem.Allocator;

/// The AUR rejects shorter search arguments.
pub const min_query_len = 2;

/// Storage for a compiled regex. `regex_t` translates to an opaque type,
/// so its size is unknown to Zig: it is 64 bytes on glibc and musl.
const RegexStorage = struct {
    bytes: [128]u8 align(16) = undefined,

    fn ptr(self: *RegexStorage) *c.regex_t {
        return @ptrCast(&self.bytes);
    }
};

/// Why a term failed to compile, for the error message.
pub const Diagnostic = struct {
    term: []const u8 = "",
    buf: [128]u8 = undefined,
    len: usize = 0,

    pub fn message(self: *const Diagnostic) []const u8 {
        return self.buf[0..self.len];
    }
};

pub const Term = struct {
    text: []const u8,
    /// Null with `literal`.
    regex: ?*RegexStorage,

    fn init(allocator: Allocator, text: []const u8, literal: bool, diag: *Diagnostic) !Term {
        if (literal) return .{ .text = text, .regex = null };

        const pattern = try allocator.dupeSentinel(u8, text, 0);
        defer allocator.free(pattern);
        const storage = try allocator.create(RegexStorage);
        errdefer allocator.destroy(storage);

        const rc = c.regcomp(storage.ptr(), pattern.ptr, c.REG_EXTENDED | c.REG_ICASE | c.REG_NOSUB | c.REG_NEWLINE);
        if (rc != 0) {
            diag.term = text;
            const n = c.regerror(rc, storage.ptr(), &diag.buf, diag.buf.len);
            diag.len = if (n == 0) 0 else @min(n, diag.buf.len) - 1;
            return error.InvalidRegex;
        }
        return .{ .text = text, .regex = storage };
    }

    fn deinit(self: Term, allocator: Allocator) void {
        if (self.regex) |storage| {
            c.regfree(storage.ptr());
            allocator.destroy(storage);
        }
    }

    /// `scratch` holds the NUL-terminated copy of `haystack` that regexec needs.
    fn matches(self: Term, allocator: Allocator, scratch: *std.ArrayList(u8), haystack: []const u8) !bool {
        const storage = self.regex orelse return std.ascii.findIgnoreCase(haystack, self.text) != null;
        scratch.clearRetainingCapacity();
        try scratch.ensureTotalCapacity(allocator, haystack.len + 1);
        scratch.appendSliceAssumeCapacity(haystack);
        scratch.appendAssumeCapacity(0);
        const subject: [*:0]const u8 = @ptrCast(scratch.items.ptr);
        return c.regexec(storage.ptr(), subject, 0, null, 0) == 0;
    }
};

/// Compiled terms that a package must all match.
pub const Filter = struct {
    allocator: Allocator,
    terms: []Term,
    scratch: std.ArrayList(u8) = .empty,

    /// On `error.InvalidRegex`, `diag` names the term and the reason.
    pub fn init(allocator: Allocator, texts: []const []const u8, literal: bool, diag: *Diagnostic) !Filter {
        const terms = try allocator.alloc(Term, texts.len);
        var count: usize = 0;
        errdefer {
            for (terms[0..count]) |t| t.deinit(allocator);
            allocator.free(terms);
        }
        for (texts) |text| {
            terms[count] = try Term.init(allocator, text, literal, diag);
            count += 1;
        }
        return .{ .allocator = allocator, .terms = terms };
    }

    pub fn deinit(self: *Filter) void {
        for (self.terms) |t| t.deinit(self.allocator);
        self.allocator.free(self.terms);
        self.scratch.deinit(self.allocator);
    }

    /// Whether every term matches the name, or the description unless `name_only`.
    pub fn matchesAll(self: *Filter, name: []const u8, description: ?[]const u8, name_only: bool) !bool {
        for (self.terms) |t| {
            if (try t.matches(self.allocator, &self.scratch, name)) continue;
            if (!name_only) if (description) |d| {
                if (try t.matches(self.allocator, &self.scratch, d)) continue;
            };
            return false;
        }
        return true;
    }
};

/// The AUR query for a search: the longest literal run among `texts`.
pub const Query = struct {
    /// The term the query comes from.
    index: usize,
    /// Owned by the caller.
    text: []u8,

    /// Whether the AUR accepts the query.
    pub fn usable(self: Query) bool {
        return self.text.len >= min_query_len;
    }
};

/// Pick the query from the term with the longest literal run, the first on
/// ties. With `literal`, a term is its own literal run. `texts` is not empty.
pub fn pickQuery(allocator: Allocator, texts: []const []const u8, literal: bool) !Query {
    std.debug.assert(texts.len > 0);
    var best: Query = .{ .index = 0, .text = try literalRun(allocator, texts[0], literal) };
    errdefer allocator.free(best.text);
    for (texts[1..], 1..) |text, i| {
        const run = try literalRun(allocator, text, literal);
        if (run.len > best.text.len) {
            allocator.free(best.text);
            best = .{ .index = i, .text = run };
        } else allocator.free(run);
    }
    return best;
}

fn literalRun(allocator: Allocator, text: []const u8, literal: bool) ![]u8 {
    return if (literal) allocator.dupe(u8, text) else longestLiteral(allocator, text);
}

/// The longest run of characters that every match of the extended regex
/// `pattern` contains, unescaped. Empty when there is none, as with a
/// top-level alternation. Errs on the short side: groups, bracket
/// expressions and optional or repeated characters end a run.
pub fn longestLiteral(allocator: Allocator, pattern: []const u8) ![]u8 {
    var best: std.ArrayList(u8) = .empty;
    errdefer best.deinit(allocator);
    var run: std.ArrayList(u8) = .empty;
    defer run.deinit(allocator);
    // Where the run's last character starts, while it can still take a quantifier.
    var last: ?usize = null;
    var depth: usize = 0;

    var i: usize = 0;
    while (i < pattern.len) {
        const ch = pattern[i];
        if (depth > 0) {
            switch (ch) {
                '(' => depth += 1,
                ')' => depth -= 1,
                '\\' => i += 1,
                '[' => {
                    i = skipBracket(pattern, i);
                    continue;
                },
                else => {},
            }
            i += 1;
            continue;
        }
        switch (ch) {
            '|' => {
                best.clearRetainingCapacity();
                return best.toOwnedSlice(allocator);
            },
            '\\' => {
                if (i + 1 >= pattern.len) break;
                const next = pattern[i + 1];
                i += 2;
                // \w, \b, \<, backreferences and the like are not literals.
                if (std.ascii.isAlphanumeric(next) or std.mem.indexOfScalar(u8, "<>`'", next) != null) {
                    try endRun(allocator, &best, &run, &last);
                } else {
                    last = run.items.len;
                    try run.append(allocator, next);
                }
                continue;
            },
            '[' => {
                try endRun(allocator, &best, &run, &last);
                i = skipBracket(pattern, i);
                continue;
            },
            '(' => {
                try endRun(allocator, &best, &run, &last);
                depth = 1;
            },
            '*', '?', '{' => {
                // The character before may be absent: drop it.
                if (last) |start| run.shrinkRetainingCapacity(start);
                try endRun(allocator, &best, &run, &last);
                if (ch == '{') {
                    i = if (std.mem.indexOfScalarPos(u8, pattern, i, '}')) |close| close + 1 else pattern.len;
                    continue;
                }
            },
            '+' => {
                // The character before is present but may repeat: it ends
                // this run and starts the next.
                if (last) |start| {
                    var char_buf: [4]u8 = undefined;
                    const n = run.items.len - start;
                    if (n <= char_buf.len) {
                        @memcpy(char_buf[0..n], run.items[start..]);
                        try endRun(allocator, &best, &run, &last);
                        try run.appendSlice(allocator, char_buf[0..n]);
                        last = 0;
                    } else try endRun(allocator, &best, &run, &last);
                } else try endRun(allocator, &best, &run, &last);
            },
            '^', '$', '.', ')' => try endRun(allocator, &best, &run, &last),
            else => {
                // A UTF-8 continuation byte belongs to the character before.
                if (ch & 0xC0 != 0x80 or last == null) last = run.items.len;
                try run.append(allocator, ch);
            },
        }
        i += 1;
    }
    try endRun(allocator, &best, &run, &last);
    return best.toOwnedSlice(allocator);
}

fn endRun(allocator: Allocator, best: *std.ArrayList(u8), run: *std.ArrayList(u8), last: *?usize) !void {
    if (run.items.len > best.items.len) {
        best.clearRetainingCapacity();
        try best.appendSlice(allocator, run.items);
    }
    run.clearRetainingCapacity();
    last.* = null;
}

/// The index just past the bracket expression that starts at `start`.
fn skipBracket(pattern: []const u8, start: usize) usize {
    var j = start + 1;
    if (j < pattern.len and pattern[j] == '^') j += 1;
    // A leading ']' is a member, not the end.
    if (j < pattern.len and pattern[j] == ']') j += 1;
    while (j < pattern.len) : (j += 1) {
        if (pattern[j] == '[' and j + 1 < pattern.len and std.mem.indexOfScalar(u8, ":.=", pattern[j + 1]) != null) {
            // [:class:], [.coll.] and [=equiv=] end with their own "X]".
            const close = [2]u8{ pattern[j + 1], ']' };
            const end = std.mem.indexOfPos(u8, pattern, j + 2, &close) orelse return pattern.len;
            j = end + 1;
        } else if (pattern[j] == ']') return j + 1;
    }
    return pattern.len;
}

// ── Tests ────────────────────────────────────────────────────────────

fn expectLiteral(pattern: []const u8, expected: []const u8) !void {
    const got = try longestLiteral(std.testing.allocator, pattern);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

test "longestLiteral of a plain term is the term" {
    try expectLiteral("firefox", "firefox");
}

test "longestLiteral skips anchors and wildcards" {
    try expectLiteral("^python-.*-git$", "python-");
    try expectLiteral("^vi", "vi");
    try expectLiteral("a.bcd", "bcd");
}

test "longestLiteral drops a character made optional" {
    try expectLiteral("colou?r", "colo");
    try expectLiteral("abcx*yz", "abc");
    try expectLiteral("abcx{0,2}yz", "abc");
}

test "longestLiteral keeps a repeated character in both runs" {
    try expectLiteral("ab+cde", "bcde");
    try expectLiteral("abcd+e", "abcd");
}

test "longestLiteral unescapes punctuation and stops at escape classes" {
    try expectLiteral("lib\\+\\+", "lib++");
    try expectLiteral("foo\\.so", "foo.so");
    try expectLiteral("ab\\wcde", "cde");
}

test "longestLiteral skips groups and bracket expressions" {
    try expectLiteral("(foo|bar)baz", "baz");
    try expectLiteral("qt[56]-base", "-base");
    try expectLiteral("x[]a(]yz", "yz");
    try expectLiteral("x[[:digit:]]yz", "yz");
}

test "longestLiteral of a top-level alternation is empty" {
    try expectLiteral("firefox|chromium", "");
}

test "longestLiteral keeps multibyte characters whole" {
    try expectLiteral("abcé?", "abc");
    try expectLiteral("é+tude", "étude");
}

test "pickQuery takes the longest literal, the first on ties" {
    const a = std.testing.allocator;
    const q = try pickQuery(a, &.{ "qt", "^foobar", "bazqux" }, false);
    defer a.free(q.text);
    try std.testing.expectEqual(@as(usize, 1), q.index);
    try std.testing.expectEqualStrings("foobar", q.text);
}

test "pickQuery with literal uses the terms as-is" {
    const a = std.testing.allocator;
    const q = try pickQuery(a, &.{ "lib++", "x" }, true);
    defer a.free(q.text);
    try std.testing.expectEqualStrings("lib++", q.text);
    try std.testing.expect(q.usable());
}

test "pickQuery reports a query under the AUR minimum as unusable" {
    const a = std.testing.allocator;
    const q = try pickQuery(a, &.{ "^v", "a|b" }, false);
    defer a.free(q.text);
    try std.testing.expect(!q.usable());
}

test "Filter matches every term against name or description, ignoring case" {
    var diag: Diagnostic = .{};
    var f = try Filter.init(std.testing.allocator, &.{ "^python-", "GIT$" }, false, &diag);
    defer f.deinit();
    try std.testing.expect(try f.matchesAll("python-foo-git", null, false));
    try std.testing.expect(!try f.matchesAll("python-foo", null, false));
    try std.testing.expect(try f.matchesAll("python-foo", "from git", false));
    try std.testing.expect(!try f.matchesAll("python-foo", "from git", true));
}

test "Filter with literal matches substrings" {
    var diag: Diagnostic = .{};
    var f = try Filter.init(std.testing.allocator, &.{"lib++"}, true, &diag);
    defer f.deinit();
    try std.testing.expect(try f.matchesAll("mylib++-git", null, false));
    try std.testing.expect(!try f.matchesAll("libb", null, false));
}

test "Filter reports an invalid regex" {
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.InvalidRegex, Filter.init(std.testing.allocator, &.{ "ok", "a(b" }, false, &diag));
    try std.testing.expectEqualStrings("a(b", diag.term);
    try std.testing.expect(diag.message().len > 0);
}
