//! JS promises from the Zig side.
//!
//! `Promise(T)` is a promise handle: accept one as a parameter (any thenable
//! or plain value is adopted, like `await` does) and react to it with `then`,
//! or return one created by a `Deferred(T)` that you settle yourself later.
//!
//!     pub fn delayed(env: napi.Env) !napi.Promise(u32) {
//!         const deferred = try napi.Deferred(u32).init(env);
//!         ...keep `deferred` somewhere, call deferred.resolve(env, 42) later on the JS thread...
//!         return deferred.promise();
//!     }

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;

pub fn Promise(comptime T: type) type {
    return struct {
        env: Env,
        raw: c.napi_value,

        const Self = @This();
        pub const napi_ts = .{ .promise = T };

        /// Converting from JS never allocates (see `napi.Function.call`).
        pub const napi_no_arena = true;

        /// Adopts any value the way `await` does: promises are used as they
        /// are, thenables are followed, plain values are already resolved.
        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            var is_promise = false;
            try env.check(c.napi_is_promise(env.raw, raw, &is_promise));
            if (is_promise) return .{ .env = env, .raw = raw };
            const global: Value = .{ .env = env, .raw = try env.getGlobal() };
            const promise_ctor = try global.get("Promise");
            const adopted = try (try promise_ctor.get("resolve")).call(promise_ctor, .{Value{ .env = env, .raw = raw }});
            return .{ .env = env, .raw = adopted.raw };
        }

        pub fn toNapi(self: Self, _: Env) Error!c.napi_value {
            return self.raw;
        }

        /// Registers reactions, like `promise.then(onResolved, onRejected)`.
        ///
        /// `context` is passed to whichever callback runs (exactly one of
        /// them runs, once, on the JS thread, in a later tick):
        ///
        ///     fn onResolved(ctx: Ctx, env: napi.Env, value: T) !void
        ///     fn onRejected(ctx: Ctx, env: napi.Env, reason: napi.Value) !void
        ///
        /// The resolved value is converted to `T`; if that fails,
        /// `on_rejected` receives the `TypeError`. An error returned by a
        /// callback becomes an unhandled rejection.
        pub fn then(
            self: Self,
            context: anytype,
            comptime on_resolved: fn (@TypeOf(context), Env, T) anyerror!void,
            comptime on_rejected: fn (@TypeOf(context), Env, Value) anyerror!void,
        ) Error!void {
            const Context = @TypeOf(context);
            const Reaction = struct {
                context: Context,
                // Whichever callback runs frees the state; the other JS
                // function is then never called (promises settle once).

                fn take(info: c.napi_callback_info, env: Env, arg: *c.napi_value) ?Context {
                    var data: ?*anyopaque = null;
                    var argc: usize = 1;
                    var argv: [1]c.napi_value = undefined;
                    if (c.napi_get_cb_info(env.raw, info, &argc, &argv, null, &data) != .ok) return null;
                    arg.* = argv[0];
                    const reaction: *@This() = @ptrCast(@alignCast(data.?));
                    defer config.allocator.destroy(reaction);
                    return reaction.context;
                }

                fn resolved(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                    const env: Env = .{ .raw = raw_env };
                    var arg: c.napi_value = null;
                    const ctx = take(info, env, &arg) orelse return null;
                    var arena: std.heap.ArenaAllocator = .init(config.allocator);
                    defer arena.deinit();
                    if (convert.fromJs(T, env, arg, arena.allocator())) |value| {
                        on_resolved(ctx, env, value) catch |err| env.throwZigError(err);
                    } else |err| {
                        const reason = env.takeException() orelse (env.createZigError(err) catch return null);
                        on_rejected(ctx, env, .{ .env = env, .raw = reason }) catch |e| env.throwZigError(e);
                    }
                    return null;
                }

                fn rejected(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                    const env: Env = .{ .raw = raw_env };
                    var arg: c.napi_value = null;
                    const ctx = take(info, env, &arg) orelse return null;
                    on_rejected(ctx, env, .{ .env = env, .raw = arg }) catch |err| env.throwZigError(err);
                    return null;
                }
            };

            const env = self.env;
            const reaction = try config.allocator.create(Reaction);
            reaction.* = .{ .context = context };
            errdefer config.allocator.destroy(reaction);

            var on_ok: c.napi_value = null;
            var on_err: c.napi_value = null;
            try env.check(c.napi_create_function(env.raw, null, 0, &Reaction.resolved, reaction, &on_ok));
            try env.check(c.napi_create_function(env.raw, null, 0, &Reaction.rejected, reaction, &on_err));
            const promise: Value = .{ .env = env, .raw = self.raw };
            _ = try (try promise.get("then")).call(promise, .{ Value{ .env = env, .raw = on_ok }, Value{ .env = env, .raw = on_err } });
        }
    };
}

/// A promise you settle yourself. Settle it exactly once, on the JS thread
/// (from another thread, go through a `ThreadsafeFunction` or use `Async`).
pub fn Deferred(comptime T: type) type {
    return struct {
        raw: c.napi_deferred,
        promise_raw: c.napi_value,
        env: Env,

        const Self = @This();

        pub fn init(env: Env) Error!Self {
            var self: Self = .{ .raw = null, .promise_raw = null, .env = env };
            try env.check(c.napi_create_promise(env.raw, &self.raw, &self.promise_raw));
            return self;
        }

        /// The promise to hand to JS. Only valid during the call that
        /// created the deferred; the deferred itself may be kept.
        pub fn promise(self: Self) Promise(T) {
            return .{ .env = self.env, .raw = self.promise_raw };
        }

        pub fn resolve(self: Self, env: Env, value: T) Error!void {
            const js = convert.toJs(env, value) catch |err| {
                // Never leave the promise pending.
                const reason = env.takeException() orelse try env.createZigError(err);
                return env.check(c.napi_reject_deferred(env.raw, self.raw, reason));
            };
            try env.check(c.napi_resolve_deferred(env.raw, self.raw, js));
        }

        /// Rejects with an `Error` whose message and code are the Zig error name.
        pub fn reject(self: Self, env: Env, err: anyerror) Error!void {
            try env.check(c.napi_reject_deferred(env.raw, self.raw, try env.createZigError(err)));
        }

        /// Rejects with an arbitrary JS value.
        pub fn rejectValue(self: Self, env: Env, reason: Value) Error!void {
            try env.check(c.napi_reject_deferred(env.raw, self.raw, reason.raw));
        }
    };
}
