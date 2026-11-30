// An Async work function that takes a napi.Waker must be able to return
// .pending, i.e. return napi.Poll(T).
const napi = @import("napi");

fn waitWork(_: napi.Waker, n: u32) !u32 {
    return n;
}

pub fn wait(n: u32) napi.Async(u32) {
    return .spawn(waitWork, .{n});
}

comptime {
    napi.module(@This());
}
