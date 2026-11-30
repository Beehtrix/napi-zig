// A sink's close that waits produces nothing when it is ready.
const napi = @import("napi");

const Log = struct {
    pub fn write(_: *Log, _: []const u8) void {}

    pub fn close(_: *Log, _: napi.Waker) napi.Poll(u32) {
        return .pending;
    }
};

pub fn log() napi.Sink(Log) {
    return .{ .state = .{} };
}

comptime {
    napi.module(@This());
}
