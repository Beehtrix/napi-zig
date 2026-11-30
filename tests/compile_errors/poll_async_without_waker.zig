// An Async work function that may return .pending must take the
// napi.Waker that wakes it.
const napi = @import("napi");

fn waitWork(n: u32) napi.Poll(u32) {
    return .{ .ready = n };
}

pub fn wait(n: u32) napi.Async(u32) {
    return .spawn(waitWork, .{n});
}

comptime {
    napi.module(@This());
}
