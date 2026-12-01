//! `Date`: a JS `Date` as milliseconds since the epoch.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

/// A JS `Date`, as milliseconds since the Unix epoch.
pub const Date = struct {
    ms: f64,

    pub const napi_ts = .{ .literal = "Date" };

    /// Converting from JS never allocates (see `napi.Function.call`).
    pub const napi_no_arena = true;

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Date {
        var is_date = false;
        try env.check(c.napi_is_date(env.raw, raw, &is_date));
        if (!is_date) return env.throw(.type_error, "expected a Date", .{});
        var ms: f64 = 0;
        try env.check(c.napi_get_date_value(env.raw, raw, &ms));
        return .{ .ms = ms };
    }

    pub fn toNapi(self: Date, env: Env) Error!c.napi_value {
        var result: c.napi_value = null;
        try env.check(c.napi_create_date(env.raw, self.ms, &result));
        return result;
    }

    /// Whole seconds since the epoch (rounded toward negative infinity).
    pub fn seconds(self: Date) i64 {
        return @intFromFloat(@floor(self.ms / 1000));
    }

    pub fn fromSeconds(s: i64) Date {
        return .{ .ms = @as(f64, @floatFromInt(s)) * 1000 };
    }
};
