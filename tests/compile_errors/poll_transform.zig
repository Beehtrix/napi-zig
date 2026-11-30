// A step that returns napi.Poll needs a concurrent duplex: in a transform,
// null from `next` already means "wait for the next write".
const napi = @import("napi");

const Upper = struct {
    pub fn write(_: *Upper, _: []const u8) void {}

    pub fn next(_: *Upper, _: napi.Waker) napi.Poll(?u32) {
        return .pending;
    }
};

pub fn upper() napi.Duplex(Upper) {
    return .{ .state = .{} };
}

comptime {
    napi.module(@This());
}
