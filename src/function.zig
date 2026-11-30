//! Turns plain Zig functions into `napi_callback`s.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("c.zig");
const config = @import("config.zig");
const convert = @import("convert.zig");
const class = @import("class.zig");
const async_mod = @import("async.zig");
const Env = @import("env.zig").Env;
const Value = @import("value.zig").Value;
const This = @import("value.zig").This;

/// What a parameter receives. Everything except `.js` is injected by the
/// framework and does not consume a JS argument.
pub const ParamKind = enum { js, env, allocator, this, self };

pub fn paramKind(comptime P: type, comptime index: usize, comptime Self: ?type) ParamKind {
    if (P == Env) return .env;
    if (P == Allocator) return .allocator;
    if (P == This) return .this;
    if (Self) |S| {
        if (index == 0 and isSelfType(P, S)) return .self;
    }
    return .js;
}

pub fn isSelfType(comptime P: type, comptime S: type) bool {
    return P == S or P == *S or P == *const S;
}

pub fn jsParamCount(comptime F: type, comptime Self: ?type) usize {
    var n: usize = 0;
    for (@typeInfo(F).@"fn".param_types, 0..) |P, i| {
        if (paramKind(P orelse return n, i, Self) == .js) n += 1;
    }
    return n;
}

/// The return type of `func` with the error union (if any) stripped.
pub fn Payload(comptime F: type) type {
    const R = @typeInfo(F).@"fn".return_type orelse
        @compileError("napi: functions with a generic return type cannot be exported");
    return switch (@typeInfo(R)) {
        .error_union => |eu| eu.payload,
        else => R,
    };
}

/// Compile-time check of an exported signature. `label` names the export
/// in the error, e.g. "function 'resize'" or "method 'Image.resize'".
pub fn validate(comptime label: []const u8, comptime F: type, comptime Self: ?type, comptime Root: ?type) void {
    const hint = " Use a supported type or napi.Value, or make the declaration non-pub.";
    const info = @typeInfo(F).@"fn";
    if (info.is_generic) @compileError("napi: " ++ label ++ " is generic and cannot be exported");
    for (info.param_types, 0..) |maybe, i| {
        const P = maybe.?;
        if (paramKind(P, i, Self) != .js) continue;
        if (convert.problem(P, .input, Root)) |p| {
            @compileError(std.fmt.comptimePrint("napi: {s}: parameter {d} ('{s}'): '{s}' {s}." ++ hint, .{
                label, i + 1, @typeName(P), @typeName(p.culprit), p.reason,
            }));
        }
    }
    const R = Payload(F);
    if (convert.problem(R, .output, Root)) |p| {
        @compileError(std.fmt.comptimePrint("napi: {s}: return type '{s}': '{s}' {s}." ++ hint, .{
            label, @typeName(R), @typeName(p.culprit), p.reason,
        }));
    }
}

/// Decodes the JS arguments of the current call and invokes `func`.
///
/// `Self` is the class the function is a method of (its first parameter may
/// then be `Self`, `*Self` or `*const Self`, taken from `this`).
pub fn invoke(
    comptime func: anytype,
    comptime Self: ?type,
    env: Env,
    info: c.napi_callback_info,
    arena: Allocator,
) anyerror!Payload(@TypeOf(func)) {
    const F = @TypeOf(func);
    const fn_info = @typeInfo(F).@"fn";
    if (fn_info.is_generic) @compileError("napi: generic functions cannot be exported");

    const js_count = comptime jsParamCount(F, Self);
    var argv: [js_count]c.napi_value = undefined;
    var argc: usize = js_count;
    var this: c.napi_value = null;
    try env.check(c.napi_get_cb_info(env.raw, info, &argc, if (js_count == 0) null else &argv, &this, null));

    var args: std.meta.ArgsTuple(F) = undefined;
    comptime var js_index: usize = 0;
    inline for (fn_info.param_types, 0..) |maybe_param, i| {
        const P = maybe_param.?;
        switch (comptime paramKind(P, i, Self)) {
            .env => args[i] = env,
            .allocator => args[i] = arena,
            .this => args[i] = .{ .value = .{ .env = env, .raw = this } },
            .self => {
                const ptr = try class.Class(Self.?).unwrap(env, this);
                args[i] = if (P == Self.?) ptr.* else ptr;
            },
            .js => {
                args[i] = convert.fromJs(P, env, argv[js_index], arena) catch |err| {
                    // The function will not run: give back what earlier
                    // arguments acquired (e.g. thread-safe functions).
                    inline for (0..i) |done| abandon(env, args[done]);
                    return err;
                };
                js_index += 1;
            },
        }
    }

    const result = @call(.auto, func, args);
    return if (@typeInfo(@TypeOf(result)) == .error_union) try result else result;
}

/// Releases a converted argument that owns a resource, when the call is
/// aborted before the user function could take ownership of it.
fn abandon(env: Env, arg: anytype) void {
    if (comptime convert.hasHook(@TypeOf(arg), "napiAbandon")) arg.napiAbandon(env);
}

/// Wraps a free function (or, with `Self`, a method) as a `napi_callback`.
pub fn callback(comptime func: anytype, comptime Self: ?type) c.napi_callback {
    const P = Payload(@TypeOf(func));
    const is_async = comptime async_mod.isAsync(P);

    return &struct {
        fn cb(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return run(env, info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn run(env: Env, info: c.napi_callback_info) anyerror!c.napi_value {
            if (is_async) {
                // The arena outlives this call: it is handed to the task and
                // released when the promise settles.
                const arena = try config.allocator.create(ArenaAllocator);
                arena.* = .init(config.allocator);
                const task = invoke(func, Self, env, info, arena.allocator()) catch |err| {
                    arena.deinit();
                    config.allocator.destroy(arena);
                    return err;
                };
                return task.start(env, arena);
            }
            var arena: ArenaAllocator = .init(config.allocator);
            defer arena.deinit();
            const result = try invoke(func, Self, env, info, arena.allocator());
            return convert.toJs(env, result);
        }
    }.cb;
}
