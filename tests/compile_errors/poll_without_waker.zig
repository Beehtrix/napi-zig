// A step that may return .pending must take the napi.Waker that wakes it.
const napi = @import("napi");

const Socket = struct {
    pub const napi_duplex = .concurrent;

    pub fn write(_: *Socket, _: []const u8) void {}

    pub fn next(_: *Socket) napi.Poll(?u32) {
        return .pending;
    }
};

pub fn socket() napi.Duplex(Socket) {
    return .{ .state = .{} };
}

comptime {
    napi.module(@This());
}
