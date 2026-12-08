//! Facts from the AUR metadata that call for a closer look at a package's
//! build files: no maintainer, a recent first submission, no votes, or a
//! maintainer change since the build files were last accepted. No
//! heuristics: each signal is a plain fact the review reports.

const std = @import("std");

/// The AUR metadata a build entry carries for these checks.
pub const AurFacts = struct {
    /// Null for an orphaned package.
    maintainer: ?[]const u8,
    /// Unix time of the first submission.
    first_submitted: i64,
    votes: u32,
};

/// A package first submitted less than this many days ago counts as new.
pub const new_package_days = 30;

pub const MaintainerChange = struct {
    /// Null when the package was orphaned when last accepted.
    from: ?[]const u8,
    to: []const u8,
};

pub const Signals = struct {
    no_maintainer: bool = false,
    /// Days since the first submission, for a new package.
    new_days: ?u64 = null,
    no_votes: bool = false,
    maintainer_change: ?MaintainerChange = null,

    pub fn any(self: Signals) bool {
        return self.no_maintainer or self.new_days != null or self.no_votes or self.maintainer_change != null;
    }
};

/// Assess `facts` at Unix time `now`. `accepted` is the maintainer recorded
/// when the build files were last accepted: null if none was recorded, the
/// empty string if the package was orphaned then.
pub fn assess(facts: AurFacts, accepted: ?[]const u8, now: i64) Signals {
    var signals: Signals = .{
        .no_maintainer = facts.maintainer == null,
        .no_votes = facts.votes == 0,
    };

    const age = now - facts.first_submitted;
    if (age >= 0 and age < new_package_days * std.time.s_per_day) {
        signals.new_days = @intCast(@divFloor(age, std.time.s_per_day));
    }

    if (accepted) |old| if (facts.maintainer) |new| {
        if (!std.mem.eql(u8, old, new)) {
            signals.maintainer_change = .{ .from = if (old.len == 0) null else old, .to = new };
        }
    };

    return signals;
}

// ── Tests ────────────────────────────────────────────────────────────

const testing = std.testing;
const day = std.time.s_per_day;
const t: i64 = 1_800_000_000;

test "assess finds nothing for an established, maintained package" {
    const s = assess(.{ .maintainer = "alice", .first_submitted = t - 400 * day, .votes = 12 }, "alice", t);
    try testing.expect(!s.any());
}

test "assess reports an orphaned package without votes" {
    const s = assess(.{ .maintainer = null, .first_submitted = t - 400 * day, .votes = 0 }, null, t);
    try testing.expect(s.no_maintainer);
    try testing.expect(s.no_votes);
    try testing.expect(s.new_days == null);
    try testing.expect(s.maintainer_change == null);
}

test "assess reports a package first submitted under 30 days ago" {
    const s = assess(.{ .maintainer = "alice", .first_submitted = t - 3 * day - 60, .votes = 1 }, null, t);
    try testing.expectEqual(@as(?u64, 3), s.new_days);
    const old = assess(.{ .maintainer = "alice", .first_submitted = t - 30 * day, .votes = 1 }, null, t);
    try testing.expect(old.new_days == null);
}

test "assess reports a maintainer change against the accepted one" {
    const changed = assess(.{ .maintainer = "bob", .first_submitted = 0, .votes = 1 }, "alice", t);
    try testing.expectEqualStrings("alice", changed.maintainer_change.?.from.?);
    try testing.expectEqualStrings("bob", changed.maintainer_change.?.to);

    const adopted = assess(.{ .maintainer = "bob", .first_submitted = 0, .votes = 1 }, "", t);
    try testing.expect(adopted.maintainer_change.?.from == null);

    // Nothing recorded yet, or orphaned since: no change to report.
    try testing.expect(assess(.{ .maintainer = "bob", .first_submitted = 0, .votes = 1 }, null, t).maintainer_change == null);
    try testing.expect(assess(.{ .maintainer = null, .first_submitted = 0, .votes = 1 }, "alice", t).maintainer_change == null);
}
