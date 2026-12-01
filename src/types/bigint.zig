//! `BigInt(T)`: 64-bit integers as JS `bigint`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

/// A 64-bit integer that crosses the boundary as a JS `bigint` instead of a
/// `number`: `BigInt(i64)` or `BigInt(u64)`.
pub fn BigInt(comptime T: type) type {
    if (T != i64 and T != u64) @compileError("napi.BigInt supports i64 and u64; use i128/u128 directly for wider values");
    return struct {
        value: T,

        const Self = @This();
        pub const napi_ts = .{ .literal = "bigint" };

        /// Converting from JS never allocates (see `napi.Function.call`).
        pub const napi_no_arena = true;

        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            var lossless = false;
            var result: T = 0;
            const status = if (T == i64)
                c.napi_get_value_bigint_int64(env.raw, raw, &result, &lossless)
            else
                c.napi_get_value_bigint_uint64(env.raw, raw, &result, &lossless);
            try env.check(status);
            if (!lossless) return env.throw(.range_error, "bigint does not fit in " ++ @typeName(T), .{});
            return .{ .value = result };
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            var result: c.napi_value = null;
            const status = if (T == i64)
                c.napi_create_bigint_int64(env.raw, self.value, &result)
            else
                c.napi_create_bigint_uint64(env.raw, self.value, &result);
            try env.check(status);
            return result;
        }
    };
}
