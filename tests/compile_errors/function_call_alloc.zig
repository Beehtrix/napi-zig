const napi = @import("napi");

/// `napi.Record` allocates its entries, so `call` (which has no allocator
/// to give it) must not compile: `callAlloc` is the way.
pub fn countKeys(f: napi.Function(fn () napi.Record(i32))) !usize {
    const record = try f.call(.{});
    return record.entries.len;
}

comptime {
    napi.module(@This());
}
