// A task is typed by what its promise resolves with: a work function that
// returns napi.Poll(u32) makes a napi.Async(u32), not a
// napi.Async(napi.Poll(u32)).
const napi = @import("napi");

fn waitWork(_: napi.Waker, n: u32) napi.Poll(u32) {
    return .{ .ready = n };
}

pub fn wait(n: u32) napi.Async(napi.Poll(u32)) {
    return .spawn(waitWork, .{n});
}

comptime {
    napi.module(@This());
}
