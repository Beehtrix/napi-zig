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

    /// The furthest a JS `Date` reaches either side of the epoch, in
    /// milliseconds (100 000 000 days).
    pub const max_ms: f64 = 8.64e15;

    /// An Invalid Date (`new Date(NaN)`) is refused with `RangeError:
    /// invalid date`: a `Date` that reaches Zig always has a time (#22).
    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Date {
        var is_date = false;
        try env.check(c.napi_is_date(env.raw, raw, &is_date));
        if (!is_date) return env.throw(.type_error, "expected a Date", .{});
        var ms: f64 = 0;
        try env.check(c.napi_get_date_value(env.raw, raw, &ms));
        const date: Date = .{ .ms = ms };
        if (!date.isValid()) return env.throw(.range_error, "invalid date", .{});
        return date;
    }

    pub fn toNapi(self: Date, env: Env) Error!c.napi_value {
        var result: c.napi_value = null;
        try env.check(c.napi_create_date(env.raw, self.ms, &result));
        return result;
    }

    /// Whether the time is one a JS `Date` can hold: not NaN, and at most
    /// `max_ms` from the epoch. A `Date` converted from JS always is; one
    /// made in Zig need not be (it becomes an Invalid Date in JS).
    pub fn isValid(self: Date) bool {
        return @abs(self.ms) <= max_ms; // (false for NaN)
    }

    /// Whole seconds since the epoch (rounded toward negative infinity).
    /// The date must be valid (`isValid()`), as every date from JS is.
    pub fn seconds(self: Date) i64 {
        std.debug.assert(self.isValid());
        return @intFromFloat(@floor(self.ms / 1000));
    }

    pub fn fromSeconds(s: i64) Date {
        return .{ .ms = @as(f64, @floatFromInt(s)) * 1000 };
    }
};
