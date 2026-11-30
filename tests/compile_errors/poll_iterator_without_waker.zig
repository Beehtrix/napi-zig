// An async iterator's next that may return .pending must take the
// napi.Waker that wakes it.
const napi = @import("napi");

const Ticks = struct {
    pub fn next(_: *Ticks) napi.Poll(?u32) {
        return .pending;
    }
};

pub fn ticks() napi.AsyncIterator(Ticks) {
    return .{ .state = .{} };
}

comptime {
    napi.module(@This());
}
