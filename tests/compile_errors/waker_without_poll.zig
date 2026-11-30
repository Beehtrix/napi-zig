// A step that takes a napi.Waker must be able to say it is waiting: it
// returns napi.Poll.
const napi = @import("napi");

const Log = struct {
    pub fn write(_: *Log, _: napi.Waker, _: []const u8) !void {}
};

pub fn log() napi.Sink(Log) {
    return .{ .state = .{} };
}

comptime {
    napi.module(@This());
}
