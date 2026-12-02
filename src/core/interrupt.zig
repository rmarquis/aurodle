//! Ctrl+C during a build. The terminal sends SIGINT to the whole foreground
//! process group, so makepkg and the other children get it and stop by
//! themselves. Catching it meanwhile keeps aurodle alive to remove what the
//! interrupted build left behind and to stop cleanly.
//!
//! Only builds catch it. Elsewhere a prompt would retry its read and
//! swallow Ctrl+C, so the default, exiting at once, stays.

const std = @import("std");
const posix = std.posix;

var requested_flag = std.atomic.Value(bool).init(false);

fn handle(_: posix.SIG) callconv(.c) void {
    requested_flag.store(true, .release);
}

/// SIGINT caught until `end`.
pub const Catch = struct {
    previous: posix.Sigaction,

    /// Restore the previous SIGINT action. `requested` keeps its value.
    pub fn end(self: *const Catch) void {
        posix.sigaction(.INT, &self.previous, null);
    }
};

/// Catch SIGINT, recording it for `requested`. SA_RESTART keeps waiting
/// for a child going: the child is what stops.
pub fn catchInterrupts() Catch {
    requested_flag.store(false, .release);
    const act: posix.Sigaction = .{
        .handler = .{ .handler = handle },
        .mask = posix.sigemptyset(),
        .flags = posix.SA.RESTART,
    };
    var previous: posix.Sigaction = undefined;
    posix.sigaction(.INT, &act, &previous);
    return .{ .previous = previous };
}

/// Whether SIGINT arrived since the last `catchInterrupts`.
pub fn requested() bool {
    return requested_flag.load(.acquire);
}

test "a caught SIGINT is recorded, and the previous action restored" {
    const interrupts = catchInterrupts();
    try std.testing.expect(!requested());
    try posix.raise(.INT);
    try std.testing.expect(requested());
    interrupts.end();

    var now: posix.Sigaction = undefined;
    posix.sigaction(.INT, null, &now);
    try std.testing.expect(now.handler.handler != @as(?posix.Sigaction.handler_fn, handle));
}
