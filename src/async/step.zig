//! Internal: one unit of work on the thread pool whose outcome is handled
//! by native code on the JS thread, rather than handed to JS as a promise.
//! The building block of `AsyncIterator`'s scheduling and of the streams,
//! which decide on their next step from the outcome of the last one.

const std = @import("std");
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const work = @import("work.zig");

/// The outcome of a step: the result converted to JS, or the rejection
/// reason (the error the work returned, or a conversion error). A reason
/// is null only if not even the error object could be created.
pub const Outcome = work.Task.Settlement;

/// Runs `func(args...)` on the pool exactly like `Async(T).spawn` (a
/// leading `Allocator` parameter gets an arena that lives until the result
/// has been converted), then calls `done(context, env, outcome)` on the JS
/// thread. If this returns an error nothing was scheduled and `done` never
/// runs; otherwise `done` runs exactly once (unless the env shuts down
/// first).
pub fn run(
    env: Env,
    comptime T: type,
    comptime func: anytype,
    args: anytype,
    context: anytype,
    comptime done: fn (@TypeOf(context), Env, Outcome) void,
) Error!void {
    const arena = try config.allocator.create(ArenaAllocator);
    arena.* = .init(config.allocator);
    return runIn(env, arena, T, func, args, context, done);
}

/// `run` with an arena the caller has already allocated from (e.g. for
/// the arguments). Takes ownership of `arena`, also on failure.
pub fn runIn(
    env: Env,
    arena: *ArenaAllocator,
    comptime T: type,
    comptime func: anytype,
    args: anytype,
    context: anytype,
    comptime done: fn (@TypeOf(context), Env, Outcome) void,
) Error!void {
    const Context = @TypeOf(context);
    if (@typeInfo(Context) != .pointer) @compileError("step.run: the context must be a pointer");
    const Erased = struct {
        fn call(erased: *anyopaque, e: Env, outcome: Outcome) void {
            done(@ptrCast(@alignCast(erased)), e, outcome);
        }
    };
    try work.Async(T).spawn(func, args).startNative(env, arena, @ptrCast(@constCast(context)), &Erased.call);
}

/// A reference to any JS value (Node-API 8 only references objects, so a
/// primitive is kept in a holder object).
pub const Held = struct {
    ref: c.napi_ref,

    pub fn init(env: Env, value: c.napi_value) Error!Held {
        const holder = try env.createObject();
        try env.check(c.napi_set_named_property(env.raw, holder, "v", value));
        var ref: c.napi_ref = null;
        try env.check(c.napi_create_reference(env.raw, holder, 1, &ref));
        return .{ .ref = ref };
    }

    /// The value; releases the reference.
    pub fn take(self: Held, env: Env) Error!c.napi_value {
        defer self.deinit(env);
        return self.get(env);
    }

    /// The value; the reference stays.
    pub fn get(self: Held, env: Env) Error!c.napi_value {
        var holder: c.napi_value = null;
        try env.check(c.napi_get_reference_value(env.raw, self.ref, &holder));
        var value: c.napi_value = null;
        try env.check(c.napi_get_named_property(env.raw, holder, "v", &value));
        return value;
    }

    pub fn deinit(self: Held, env: Env) void {
        _ = c.napi_delete_reference(env.raw, self.ref);
    }
};
