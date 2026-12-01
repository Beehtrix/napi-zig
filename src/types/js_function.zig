//! `Function(Signature)`: a typed handle to a JS function.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;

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
        pub const napi_no_arena = true;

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
        /// Return types whose conversion may allocate (strings, slices,
        /// `Record`, `Map`, `Bytes`, types with a custom `fromNapi` that do
        /// not declare `napi_no_arena`) need `callAlloc` instead.
        pub fn call(self: Self, args: Args) Error!Ret {
            if (comptime needsArena(Ret)) {
                @compileError("napi.Function: return type '" ++ @typeName(Ret) ++ "' needs memory; use callAlloc(arena, args)" ++
                    " (a type with its own fromNapi that never allocates can declare `pub const napi_no_arena = true;`)");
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

/// Whether converting a JS value to `T` may allocate. A type with its own
/// `fromNapi` is assumed to use the allocator it is handed (as `Record`,
/// `Map`, `Bytes` or a user hook type may) unless it declares
/// `pub const napi_no_arena = true;`.
pub fn needsArena(comptime T: type) bool {
    if (convert.hasHook(T, "fromNapi")) {
        if (@hasDecl(T, "napi_no_arena")) return !T.napi_no_arena;
        return true;
    }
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
