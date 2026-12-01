//! `Captured` and `Outcome(T)`: a JS value - often one that was thrown, or
//! a promise rejection - held so that it can cross threads and come back to
//! JS as itself.
//!
//!     // On a worker thread: what did the JS callback do?
//!     switch (try callback.callWait(alloc, .{42})) {
//!         .returned => |n| ...,
//!         .threw => |thrown| return .{ .threw = thrown },   // rethrown as-is in JS
//!     }
//!
//! A `Captured` keeps the value alive until it is handed back to JS
//! (returned, passed to a JS function, or rethrown through an `Outcome`) or
//! released with `deinit`, which works from any thread while the JS
//! environment lives - and after it is gone (a worker that exited), when
//! `deinit` only frees napi-zig's memory (#35). Any value can be held - an `Error` keeps its class,
//! `cause` and own properties; a thrown string or `undefined` stays one.
//! As a parameter it captures whatever JS passed (TypeScript: `unknown`),
//! e.g. to hand it to a `ThreadsafeFunction` later. (1.8)

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const env_mod = @import("../core/env.zig");
const Env = env_mod.Env;
const Error = env_mod.Error;
const Value = @import("../core/value.zig").Value;

pub const Captured = struct {
    box: *Box,

    const Box = struct {
        /// A one-element array holding the value: below Node-API 10 a
        /// reference can only point to an object, and the value may be a
        /// primitive.
        holder: c.napi_ref,
        /// The env's release queue (see `deinit`).
        release: c.napi_threadsafe_function,
        /// The env's serial: `release` is only used while it is alive.
        serial: u32,
    };

    /// May be moved to another thread (and through a `ThreadsafeFunction`).
    pub const napi_sendable = true;
    pub const napi_ts = .{ .literal = "unknown" };

    /// Converting from JS never allocates (see `napi.Function.call`).
    pub const napi_no_arena = true;

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Captured {
        return capture(env, raw);
    }

    /// Holds `value` (JS thread).
    pub fn capture(env: Env, js_value: c.napi_value) Error!Captured {
        const data = try env.instanceData();
        if (data.release_tsfn == null) {
            const name = try env.createString("napi-zig:release");
            var tsfn: c.napi_threadsafe_function = null;
            try env.check(c.napi_create_threadsafe_function(env.raw, null, null, name, 0, 1, null, null, null, &releaseOnJsThread, &tsfn));
            // A queued release never keeps the process alive.
            _ = c.napi_unref_threadsafe_function(env.raw, tsfn);
            data.release_tsfn = tsfn;
        }
        const holder = try env.createArray(1);
        try env.check(c.napi_set_element(env.raw, holder, 0, js_value));
        const box = try config.allocator.create(Box);
        errdefer config.allocator.destroy(box);
        box.* = .{ .holder = null, .release = data.release_tsfn, .serial = data.serial };
        try env.check(c.napi_create_reference(env.raw, holder, 1, &box.holder));
        return .{ .box = box };
    }

    /// Takes the pending JS exception, if there is one (JS thread).
    pub fn takePending(env: Env) Error!?Captured {
        const exception = env.takeException() orelse return null;
        return try capture(env, exception);
    }

    /// The value (JS thread). It stays held. Throws an `Error` in another
    /// env than the one it was captured in (e.g. a worker's value on the
    /// main thread): its reference means nothing there.
    pub fn value(self: Captured, env: Env) Error!Value {
        if (!self.ownedBy(env)) {
            return env.throw(.@"error", "napi.Captured: the value belongs to another JavaScript environment (a worker thread, or one that has exited)", .{});
        }
        var holder: c.napi_value = null;
        try env.check(c.napi_get_reference_value(env.raw, self.box.holder, &holder));
        var result: c.napi_value = null;
        try env.check(c.napi_get_element(env.raw, holder, 0, &result));
        return .{ .env = env, .raw = result };
    }

    /// The value, handed back to JS: the `Captured` is released.
    pub fn toNapi(self: Captured, env: Env) Error!c.napi_value {
        defer self.deinitOnJsThread(env);
        return (try self.value(env)).raw;
    }

    /// Throws the value in JS (JS thread); the `Captured` is released.
    pub fn rethrow(self: Captured, env: Env) error{PendingException} {
        const raw = self.toNapi(env) catch return error.PendingException;
        return env.throwValue(raw);
    }

    /// Releases the value without handing it back. Any thread (from
    /// another thread the reference is dropped on the JS thread a little
    /// later). Once the JS environment is gone - a worker that exited -
    /// its references went with it, and this only frees napi-zig's memory.
    pub fn deinit(self: Captured) void {
        const box = self.box;
        if (env_mod.live.enter(box.serial)) {
            defer env_mod.live.leave(box.serial);
            if (c.napi_call_threadsafe_function(box.release, box, .nonblocking) == .ok) return;
        }
        // The env is going away, and its references with it.
        config.allocator.destroy(box);
    }

    /// `deinit` on the JS thread, at once (in another env: `deinit`).
    pub fn deinitOnJsThread(self: Captured, env: Env) void {
        if (!self.ownedBy(env)) return self.deinit();
        _ = c.napi_delete_reference(env.raw, self.box.holder);
        config.allocator.destroy(self.box);
    }

    /// Whether `env` is the env the value was captured in.
    fn ownedBy(self: Captured, env: Env) bool {
        const data = env.existingInstanceData() orelse return false;
        return data.serial == self.box.serial;
    }

    pub fn napiAbandon(self: Captured, env: Env) void {
        self.deinitOnJsThread(env);
    }

    fn releaseOnJsThread(raw_env: c.napi_env, _: c.napi_value, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const box: *Box = @ptrCast(@alignCast(data orelse return));
        if (raw_env != null) _ = c.napi_delete_reference(raw_env, box.holder);
        config.allocator.destroy(box);
    }
};

/// What a JS call did: returned a `T` (converted), or threw (or, for a
/// returned promise, rejected) a value. As a result of an exported
/// function or of a `napi.Async` task, `.returned` is converted as `T` and
/// `.threw` is thrown again - the promise rejects with the very value JS
/// threw. TypeScript sees `T`. (1.8)
pub fn Outcome(comptime T: type) type {
    return union(enum) {
        returned: T,
        threw: Captured,

        const Self = @This();
        pub const napi_ts = .{ .type = T };
        pub const napi_outcome = T;

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            switch (self) {
                .returned => |v| return convert.toJs(env, v),
                .threw => |thrown| return thrown.rethrow(env),
            }
        }

        /// The returned value, or `error.JsException` (the thrown value is
        /// released). Any thread.
        pub fn unwrap(self: Self) error{JsException}!T {
            switch (self) {
                .returned => |v| return v,
                .threw => |thrown| {
                    thrown.deinit();
                    return error.JsException;
                },
            }
        }

        /// Releases a thrown value, if any. Any thread.
        pub fn deinit(self: Self) void {
            if (self == .threw) self.threw.deinit();
        }
    };
}
