//! `Value`: an untyped handle to a JS value, and `Ref`: a persistent reference.

const std = @import("std");
const c = @import("napi-sys");
const convert = @import("../convert/convert.zig");
const Env = @import("env.zig").Env;
const Error = @import("env.zig").Error;

/// Any JS value. Use it as a parameter or return type to bypass automatic
/// conversion (TypeScript sees `unknown`).
///
/// A `Value` is only valid during the native call that produced it; use
/// `Ref` to keep a value alive across calls.
pub const Value = struct {
    env: Env,
    raw: c.napi_value,

    pub const napi_ts = .{ .literal = "unknown" };

    /// Converting from JS never allocates (see `napi.Function.call`).
    pub const napi_no_arena = true;

    pub fn fromNapi(env: Env, raw: c.napi_value, _: std.mem.Allocator) Error!Value {
        return .{ .env = env, .raw = raw };
    }

    pub fn toNapi(self: Value, _: Env) Error!c.napi_value {
        return self.raw;
    }

    /// Converts any supported Zig value into a JS value.
    pub fn from(env: Env, value: anytype) Error!Value {
        return .{ .env = env, .raw = try convert.toJs(env, value) };
    }

    /// Converts this JS value to `T`. Memory for strings/slices comes from `arena`.
    pub fn as(self: Value, comptime T: type, arena: std.mem.Allocator) Error!T {
        return convert.fromJs(T, self.env, self.raw, arena);
    }

    pub fn typeOf(self: Value) Error!c.napi_valuetype {
        return self.env.typeOf(self.raw);
    }

    pub fn isNullish(self: Value) bool {
        const t = self.typeOf() catch return false;
        return t == .undefined or t == .null;
    }

    pub fn isArray(self: Value) bool {
        var result = false;
        _ = c.napi_is_array(self.env.raw, self.raw, &result);
        return result;
    }

    /// `object[name]`
    pub fn get(self: Value, name: [:0]const u8) Error!Value {
        var result: c.napi_value = null;
        try self.env.check(c.napi_get_named_property(self.env.raw, self.raw, name.ptr, &result));
        return .{ .env = self.env, .raw = result };
    }

    /// `object[name] = value` where `value` is any supported Zig value.
    pub fn set(self: Value, name: [:0]const u8, value: anytype) Error!void {
        const raw = try convert.toJs(self.env, value);
        try self.env.check(c.napi_set_named_property(self.env.raw, self.raw, name.ptr, raw));
    }

    /// `object[key]` for any key: a `napi.Symbol`, a string, a number.
    pub fn getProperty(self: Value, key: anytype) Error!Value {
        const js_key = try convert.toJs(self.env, key);
        var result: c.napi_value = null;
        try self.env.check(c.napi_get_property(self.env.raw, self.raw, js_key, &result));
        return .{ .env = self.env, .raw = result };
    }

    /// `object[key] = value` for any key.
    pub fn setProperty(self: Value, key: anytype, value: anytype) Error!void {
        const js_key = try convert.toJs(self.env, key);
        const js_value = try convert.toJs(self.env, value);
        try self.env.check(c.napi_set_property(self.env.raw, self.raw, js_key, js_value));
    }

    /// `key in object` for any key.
    pub fn hasProperty(self: Value, key: anytype) Error!bool {
        const js_key = try convert.toJs(self.env, key);
        var result = false;
        try self.env.check(c.napi_has_property(self.env.raw, self.raw, js_key, &result));
        return result;
    }

    pub fn has(self: Value, name: [:0]const u8) Error!bool {
        var result = false;
        try self.env.check(c.napi_has_named_property(self.env.raw, self.raw, name.ptr, &result));
        return result;
    }

    /// `array[index]`
    pub fn at(self: Value, index: u32) Error!Value {
        var result: c.napi_value = null;
        try self.env.check(c.napi_get_element(self.env.raw, self.raw, index, &result));
        return .{ .env = self.env, .raw = result };
    }

    pub fn setAt(self: Value, index: u32, value: anytype) Error!void {
        const raw = try convert.toJs(self.env, value);
        try self.env.check(c.napi_set_element(self.env.raw, self.raw, index, raw));
    }

    /// `array.length`
    pub fn len(self: Value) Error!u32 {
        var result: u32 = 0;
        try self.env.check(c.napi_get_array_length(self.env.raw, self.raw, &result));
        return result;
    }

    /// Calls this value as a function with `args` (a tuple of Zig values).
    pub fn call(self: Value, this: ?Value, args: anytype) Error!Value {
        var argv: [args.len]c.napi_value = undefined;
        inline for (args, 0..) |arg, i| argv[i] = try convert.toJs(self.env, arg);
        const recv = if (this) |t| t.raw else try self.env.getUndefined();
        var result: c.napi_value = null;
        try self.env.check(c.napi_call_function(self.env.raw, recv, self.raw, argv.len, &argv, &result));
        return .{ .env = self.env, .raw = result };
    }

    /// Creates a persistent (strong) reference to this value.
    pub fn ref(self: Value) Error!Ref {
        var result: c.napi_ref = null;
        try self.env.check(c.napi_create_reference(self.env.raw, self.raw, 1, &result));
        return .{ .raw = result };
    }
};

/// The target of a weak reference (refcount 0), or null once it has been
/// collected. Node returns a null handle for a collected target, but
/// emnapi may return a handle to `undefined` between the collection and
/// its finalization callback; both mean "gone". (A weak reference is only
/// ever made to an object or function, so `undefined` is never a target.)
pub fn derefWeak(env: Env, ref: c.napi_ref) ?c.napi_value {
    var result: c.napi_value = null;
    if (c.napi_get_reference_value(env.raw, ref, &result) != .ok or result == null) return null;
    var kind: c.napi_valuetype = .undefined;
    if (c.napi_typeof(env.raw, result, &kind) != .ok or kind == .undefined) return null;
    return result;
}

/// A persistent reference that keeps a JS value alive across native calls.
/// Must be released with `deinit` on the JS thread.
pub const Ref = struct {
    raw: c.napi_ref,

    pub fn get(self: Ref, env: Env) Error!Value {
        var result: c.napi_value = null;
        try env.check(c.napi_get_reference_value(env.raw, self.raw, &result));
        return .{ .env = env, .raw = result };
    }

    pub fn deinit(self: Ref, env: Env) void {
        _ = c.napi_delete_reference(env.raw, self.raw);
    }
};

/// The `this` value of the current call. Declare a parameter of this type to
/// receive it; it does not consume a JS argument.
pub const This = struct {
    value: Value,
};
