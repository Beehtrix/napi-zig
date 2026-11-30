//! `AsyncIterator(Iter)`: a Zig iterator whose `next` runs on the thread
//! pool, consumed from JS with `for await`.
//!
//!     const Lines = struct {
//!         file: File,
//!         pub fn next(self: *Lines, alloc: std.mem.Allocator) !?[]const u8 { ...blocking read... }
//!         pub fn deinit(self: *Lines) void { self.file.close(); }
//!     };
//!
//!     pub fn lines(path: []const u8) !napi.AsyncIterator(Lines) {
//!         return .{ .state = .{ .file = try open(path) } };
//!     }
//!
//!     for await (const line of addon.lines('big.log')) { ... }
//!
//! Each `next()` call returns a promise and runs `Iter.next` off the JS
//! thread, so `next` may block or compute for as long as it likes. Calls are
//! serialized: the iterator state is never used by two threads at once.
//! `next` has the same shapes as for `napi.Iterator` (`?Item` or `!?Item`,
//! optional allocator - here an arena that lives until the promise settles).
//! Leaving a `for await` loop early calls `return()`, which ends the
//! iteration; `deinit` runs once the JS object is collected and no step is
//! in flight - possibly on a pool thread.
//!
//! The JS object is an `AsyncIterableIterator`, so it also feeds anything
//! that accepts one: `stream.Readable.from(it)`, `ReadableStream.from(it)`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;
const Async = @import("work.zig").Async;

pub fn AsyncIterator(comptime Iter: type) type {
    const next_info = @typeInfo(@TypeOf(Iter.next)).@"fn";
    const wants_allocator = next_info.param_types.len == 2 and next_info.param_types[1] == Allocator;
    if (next_info.param_types.len == 0 or next_info.param_types[0] != *Iter or (next_info.param_types.len > 1 and !wants_allocator)) {
        @compileError("napi.AsyncIterator: " ++ @typeName(Iter) ++ ".next must be fn (*Self) ?Item or fn (*Self, Allocator) ?Item");
    }
    const Returned = switch (@typeInfo(next_info.return_type.?)) {
        .error_union => |eu| eu.payload,
        else => next_info.return_type.?,
    };
    const ItemType = switch (@typeInfo(Returned)) {
        .optional => |o| o.child,
        else => @compileError("napi.AsyncIterator: " ++ @typeName(Iter) ++ ".next must return an optional (null ends the iteration)"),
    };

    return struct {
        state: Iter,

        const Self = @This();
        pub const Item = ItemType;
        pub const napi_ts = .{ .async_iterator = ItemType };

        /// Shared by the JS object and the steps in flight.
        const Box = struct {
            state: Iter,
            /// One for the JS object, one per pending step.
            refs: std.atomic.Value(u32) = .init(1),
            busy: std.atomic.Value(bool) = .init(false),
            done: std.atomic.Value(bool) = .init(false),

            fn release(box: *Box) void {
                if (box.refs.fetchSub(1, .acq_rel) != 1) return;
                if (@hasDecl(Iter, "deinit")) box.state.deinit();
                config.allocator.destroy(box);
            }
        };

        /// What a step resolves with: `{ value, done }`.
        const Step = struct {
            item: ?ItemType,

            pub fn toNapi(step: Step, env: Env) Error!c.napi_value {
                const result = try env.createObject();
                const value = if (step.item) |item| try convert.toJs(env, item) else try env.getUndefined();
                var done: c.napi_value = null;
                try env.check(c.napi_get_boolean(env.raw, step.item == null, &done));
                try env.check(c.napi_set_named_property(env.raw, result, "value", value));
                try env.check(c.napi_set_named_property(env.raw, result, "done", done));
                return result;
            }
        };

        const type_tag: c.napi_type_tag = .{
            .lower = 0x6e6170692d616974, // "napi-ait"
            .upper = std.hash.Wyhash.hash(3, @typeName(Iter)),
        };

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            const box = try config.allocator.create(Box);
            box.* = .{ .state = self.state };
            var owned = false;
            errdefer if (!owned) box.release();

            const object = try env.createObject();
            inline for (.{ .{ "next", &nextCallback }, .{ "return", &returnCallback } }) |method| {
                var function: c.napi_value = null;
                try env.check(c.napi_create_function(env.raw, method[0], method[0].len, method[1], null, &function));
                try env.check(c.napi_set_named_property(env.raw, object, method[0], function));
            }
            // [Symbol.asyncIterator]() { return this }
            var self_fn: c.napi_value = null;
            try env.check(c.napi_create_function(env.raw, "[Symbol.asyncIterator]", 22, &returnThis, null, &self_fn));
            const global: Value = .{ .env = env, .raw = try env.getGlobal() };
            const symbol = try (try global.get("Symbol")).get("asyncIterator");
            try env.check(c.napi_set_property(env.raw, object, symbol.raw, self_fn));

            try env.check(c.napi_type_tag_object(env.raw, object, &type_tag));
            try env.check(c.napi_wrap(env.raw, object, box, &finalize, null, null));
            owned = true;
            return object;
        }

        fn finalize(_: c.napi_env, raw: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            const box: *Box = @ptrCast(@alignCast(raw.?));
            box.release();
        }

        fn returnThis(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            var this: c.napi_value = null;
            _ = c.napi_get_cb_info(raw_env, info, null, null, &this, null);
            return this;
        }

        fn boxOf(env: Env, info: c.napi_callback_info) Error!*Box {
            var this: c.napi_value = null;
            try env.check(c.napi_get_cb_info(env.raw, info, null, null, &this, null));
            var tagged = false;
            if (c.napi_check_object_type_tag(env.raw, this, &type_tag, &tagged) != .ok or !tagged) {
                return env.throw(.type_error, "called on an incompatible receiver", .{});
            }
            var raw: ?*anyopaque = null;
            try env.check(c.napi_unwrap(env.raw, this, &raw));
            return @ptrCast(@alignCast(raw.?));
        }

        /// On a pool thread: one step of the Zig iterator.
        fn stepWork(alloc: Allocator, box: *Box) anyerror!Step {
            defer box.release();
            // Steps requested concurrently take turns.
            while (box.busy.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
            defer box.busy.store(false, .release);

            if (box.done.load(.acquire)) return .{ .item = null };
            const produced = if (wants_allocator) box.state.next(alloc) else box.state.next();
            const item: ?ItemType = if (@typeInfo(@TypeOf(produced)) == .error_union) produced catch |err| {
                box.done.store(true, .release);
                return err;
            } else produced;
            if (item == null) box.done.store(true, .release);
            return .{ .item = item };
        }

        fn nextCallback(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return startStep(env, info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn startStep(env: Env, info: c.napi_callback_info) Error!c.napi_value {
            const box = try boxOf(env, info);
            const arena = try config.allocator.create(ArenaAllocator);
            arena.* = .init(config.allocator);
            _ = box.refs.fetchAdd(1, .acq_rel);
            const task = Async(Step).spawn(stepWork, .{box});
            if (task.task == null) box.release(); // never spawned: the step's reference goes unused
            // Takes ownership of the arena, also on failure.
            return task.start(env, arena) catch |err| {
                if (task.task != null) box.release();
                return err;
            };
        }

        /// `return()`: the consumer is done (e.g. `break` in `for await`).
        fn returnCallback(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return finish(env, info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn finish(env: Env, info: c.napi_callback_info) Error!c.napi_value {
            const box = try boxOf(env, info);
            box.done.store(true, .release);
            var deferred: c.napi_deferred = null;
            var promise: c.napi_value = null;
            try env.check(c.napi_create_promise(env.raw, &deferred, &promise));
            const result = try (Step{ .item = null }).toNapi(env);
            try env.check(c.napi_resolve_deferred(env.raw, deferred, result));
            return promise;
        }
    };
}
