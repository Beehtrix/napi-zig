//! Wrapper types with custom conversions: binary data, BigInt, JS functions.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("c.zig");
const convert = @import("convert.zig");
const Env = @import("env.zig").Env;
const Error = @import("env.zig").Error;
const Value = @import("value.zig").Value;

/// A Node.js `Buffer` (any `Uint8Array` is accepted as input).
///
/// As a parameter, `data` is a zero-copy view of the JS memory: it is valid
/// for the duration of the call only (copy it before handing it to another
/// thread). As a return value, `data` is copied into a new `Buffer`.
pub const Buffer = struct {
    data: []u8,

    pub const napi_ts = .{ .literal = "Buffer" };

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Buffer {
        var is_buffer = false;
        try env.check(c.napi_is_buffer(env.raw, raw, &is_buffer));
        if (!is_buffer) return env.throw(.type_error, "expected a Buffer or Uint8Array", .{});
        var ptr: ?*anyopaque = null;
        var len: usize = 0;
        try env.check(c.napi_get_buffer_info(env.raw, raw, &ptr, &len));
        return .{ .data = bytes(ptr, len) };
    }

    pub fn toNapi(self: Buffer, env: Env) Error!c.napi_value {
        var result: c.napi_value = null;
        try env.check(c.napi_create_buffer_copy(env.raw, self.data.len, self.data.ptr, null, &result));
        return result;
    }
};

/// A JS `ArrayBuffer`. Same borrowing rules as `Buffer`.
pub const ArrayBuffer = struct {
    data: []u8,

    pub const napi_ts = .{ .literal = "ArrayBuffer" };

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!ArrayBuffer {
        var is_ab = false;
        try env.check(c.napi_is_arraybuffer(env.raw, raw, &is_ab));
        if (!is_ab) return env.throw(.type_error, "expected an ArrayBuffer", .{});
        var ptr: ?*anyopaque = null;
        var len: usize = 0;
        try env.check(c.napi_get_arraybuffer_info(env.raw, raw, &ptr, &len));
        return .{ .data = bytes(ptr, len) };
    }

    pub fn toNapi(self: ArrayBuffer, env: Env) Error!c.napi_value {
        var result: c.napi_value = null;
        var ptr: ?*anyopaque = null;
        try env.check(c.napi_create_arraybuffer(env.raw, self.data.len, &ptr, &result));
        if (self.data.len != 0) @memcpy(bytes(ptr, self.data.len), self.data);
        return result;
    }
};

fn bytes(ptr: ?*anyopaque, len: usize) []u8 {
    if (len == 0 or ptr == null) return &.{};
    return @as([*]u8, @ptrCast(ptr.?))[0..len];
}

/// A JS typed array with element type `T` (`TypedArray(f64)` is a
/// `Float64Array`). Same borrowing rules as `Buffer`.
pub fn TypedArray(comptime T: type) type {
    const kind: c.napi_typedarray_type, const ts_name: []const u8 = switch (T) {
        i8 => .{ .int8_array, "Int8Array" },
        u8 => .{ .uint8_array, "Uint8Array" },
        i16 => .{ .int16_array, "Int16Array" },
        u16 => .{ .uint16_array, "Uint16Array" },
        i32 => .{ .int32_array, "Int32Array" },
        u32 => .{ .uint32_array, "Uint32Array" },
        f32 => .{ .float32_array, "Float32Array" },
        f64 => .{ .float64_array, "Float64Array" },
        i64 => .{ .bigint64_array, "BigInt64Array" },
        u64 => .{ .biguint64_array, "BigUint64Array" },
        else => @compileError("napi: no typed array with element type '" ++ @typeName(T) ++ "'"),
    };
    return struct {
        data: []T,

        const Self = @This();
        pub const napi_ts = .{ .literal = ts_name };

        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            var is_ta = false;
            try env.check(c.napi_is_typedarray(env.raw, raw, &is_ta));
            if (!is_ta) return env.throw(.type_error, "expected a " ++ ts_name, .{});
            var actual: c.napi_typedarray_type = undefined;
            var len: usize = 0;
            var ptr: ?*anyopaque = null;
            try env.check(c.napi_get_typedarray_info(env.raw, raw, &actual, &len, &ptr, null, null));
            if (actual != kind and !(T == u8 and actual == .uint8_clamped_array)) {
                return env.throw(.type_error, "expected a " ++ ts_name, .{});
            }
            if (len == 0 or ptr == null) return .{ .data = &.{} };
            return .{ .data = @as([*]T, @ptrCast(@alignCast(ptr.?)))[0..len] };
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            var buffer: c.napi_value = null;
            var ptr: ?*anyopaque = null;
            const byte_len = self.data.len * @sizeOf(T);
            try env.check(c.napi_create_arraybuffer(env.raw, byte_len, &ptr, &buffer));
            if (byte_len != 0) @memcpy(bytes(ptr, byte_len), std.mem.sliceAsBytes(self.data));
            var result: c.napi_value = null;
            try env.check(c.napi_create_typedarray(env.raw, kind, self.data.len, buffer, 0, &result));
            return result;
        }
    };
}

/// A 64-bit integer that crosses the boundary as a JS `bigint` instead of a
/// `number`: `BigInt(i64)` or `BigInt(u64)`.
pub fn BigInt(comptime T: type) type {
    if (T != i64 and T != u64) @compileError("napi.BigInt supports i64 and u64; use i128/u128 directly for wider values");
    return struct {
        value: T,

        const Self = @This();
        pub const napi_ts = .{ .literal = "bigint" };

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

/// A typed JS function, described by a Zig function type:
///
///     pub fn map(items: []const i32, f: napi.Function(fn (i32) i32)) ![]i32
///
/// The handle is valid during the current call only. To call JS from another
/// thread use `ThreadsafeFunction`.
pub fn Function(comptime Signature: type) type {
    const info = switch (@typeInfo(Signature)) {
        .@"fn" => |f| f,
        else => @compileError("napi.Function expects a function type, e.g. napi.Function(fn (i32) void)"),
    };
    const Ret = info.return_type orelse @compileError("napi.Function: generic return types are not supported");

    return struct {
        env: Env,
        raw: c.napi_value,

        const Self = @This();
        pub const Args = std.meta.ArgsTuple(Signature);
        pub const Return = Ret;
        pub const napi_ts = .{ .function = Signature };

        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            if (try env.typeOf(raw) != .function) return env.throw(.type_error, "expected a function", .{});
            return .{ .env = env, .raw = raw };
        }

        pub fn toNapi(self: Self, _: Env) Error!c.napi_value {
            return self.raw;
        }

        pub fn value(self: Self) Value {
            return .{ .env = self.env, .raw = self.raw };
        }

        /// Calls the JS function. A JS exception surfaces as
        /// `error.PendingException` and keeps propagating if returned.
        pub fn call(self: Self, args: Args) Error!Ret {
            if (comptime needsArena(Ret)) {
                @compileError("napi.Function: return type '" ++ @typeName(Ret) ++ "' needs memory; use callAlloc(arena, args)");
            }
            return self.callAlloc(undefined, args);
        }

        /// Like `call`, for return types that allocate (strings, slices).
        pub fn callAlloc(self: Self, arena: Allocator, args: Args) Error!Ret {
            var argv: [args.len]c.napi_value = undefined;
            inline for (0..args.len) |i| argv[i] = try convert.toJs(self.env, args[i]);
            var result: c.napi_value = null;
            try self.env.check(c.napi_call_function(self.env.raw, try self.env.getUndefined(), self.raw, argv.len, &argv, &result));
            return convert.fromJs(Ret, self.env, result, arena);
        }
    };
}

/// Whether converting a JS value to `T` may allocate.
pub fn needsArena(comptime T: type) bool {
    if (convert.hasHook(T, "fromNapi")) return false;
    return switch (@typeInfo(T)) {
        .pointer => |p| p.size == .slice,
        .optional => |o| needsArena(o.child),
        .array => |a| needsArena(a.child),
        .@"struct" => |s| blk: {
            if (convert.structKind(T) == .class) break :blk false;
            for (s.field_types) |F| if (needsArena(F)) break :blk true;
            break :blk false;
        },
        .@"union" => |u| blk: {
            for (u.field_types) |F| if (needsArena(F)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}
