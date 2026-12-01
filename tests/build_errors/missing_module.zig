//! A root file that forgets `comptime { napi.module(@This()); }`: it
//! compiles, but the addon would export no entry point. The `.d.ts` step
//! must stop the build and say what is missing (#24).

const napi = @import("napi");

pub fn sum(a: i32, b: i32) i32 {
    return a + b;
}
