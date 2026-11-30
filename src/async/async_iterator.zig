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
//! thread, so `next` may block or compute for as long as it likes. Steps
//! never overlap: the iterator state is never used by two threads at once
//! (concurrent `next()` calls queue up). `next` has the same shapes as for
//! `napi.Iterator` (`?Item` or `!?Item`, optional allocator - here an arena
//! that lives until the item has been converted). Leaving a `for await`
//! loop early calls `return()`, which ends the iteration; `deinit` runs on
//! the JS thread once the JS object is collected and no step is in flight.
//!
//! ## Read-ahead and backpressure
//!
//!     return .{ .state = ..., .read_ahead = 16 };
//!
//! By default a step runs only when the consumer asks for an item. With
//! `read_ahead = n` the producer keeps going on the pool while the consumer
//! is busy, until `n` items are waiting (a bounded buffer of converted
//! values); then it pauses - no thread is held - and resumes as soon as the
//! consumer takes one. An error is delivered in order, after the items
//! produced before it.
//!
//! The JS object is an `AsyncIterableIterator`, so it also feeds anything
//! that accepts one: `stream.Readable.from(it)`, `ReadableStream.from(it)`.
//!
//! ## Waiting without a thread (`napi.Poll`)
//!
//!     pub fn next(self: *Iter, [allocator,] waker: napi.Waker) !napi.Poll(?Item)
//!
//! A producer that waits for something - a message, a timer, a socket -
//! can return `.pending` after arranging for `waker.wake()` to be called,
//! from any thread, once it may have an item; the step then gives its pool
//! thread back and runs again when woken (a wake that comes while it is
//! still running is not lost). So any number of iterators can wait at
//! once, whatever the size of the pool. A parked step that a `next()`
//! waits for keeps the process alive, like a pending socket read;
//! `return()` ends it without running it again, and so does collecting
//! the iterator when no `next()` waits (a read-ahead step). The waker is
//! the same for every step and stays valid until `deinit` returns.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;
const step = @import("step.zig");
const waker = @import("waker.zig");
const Waker = waker.Waker;

pub fn AsyncIterator(comptime Iter: type) type {
    const next_info = @typeInfo(@TypeOf(Iter.next)).@"fn";
    const params = next_info.param_types;
    const what = "napi.AsyncIterator: " ++ @typeName(Iter) ++ ".next";
    const wants_allocator = params.len > 1 and params[1] == Allocator;
    const waker_index = 1 + @as(usize, @intFromBool(wants_allocator));
    const wants_waker = params.len > waker_index and params[waker_index] == Waker;
    if (params.len == 0 or params[0] != *Iter or params.len != waker_index + @as(usize, @intFromBool(wants_waker))) {
        @compileError(what ++ " must be fn (*Self, [Allocator,] [napi.Waker]) ?Item");
    }
    const Payload = switch (@typeInfo(next_info.return_type.?)) {
        .error_union => |eu| eu.payload,
        else => next_info.return_type.?,
    };
    const polls = waker.isPoll(Payload);
    if (polls and !wants_waker) @compileError(what ++ " returns napi.Poll, so it must take a napi.Waker (after the allocator, if any) to be woken with");
    if (wants_waker and !polls) @compileError(what ++ " takes a napi.Waker, so it must return napi.Poll(?Item) (.pending until woken)");
    const Returned = if (polls) Payload.napi_poll else Payload;
    const ItemType = switch (@typeInfo(Returned)) {
        .optional => |o| o.child,
        else => @compileError("napi.AsyncIterator: " ++ @typeName(Iter) ++ ".next must return an optional (null ends the iteration)"),
    };

    return struct {
        state: Iter,
        /// How many items the producer may run ahead of the consumer
        /// (see "Read-ahead and backpressure" above). 0: one step per `next()`.
        read_ahead: u32 = 0,

        const Self = @This();
        pub const Item = ItemType;
        pub const napi_ts = .{ .async_iterator = ItemType };

        /// Shared by the JS object and the step in flight. Everything but
        /// `state` (used by one step at a time) and `stopped` is only
        /// touched on the JS thread.
        const Box = struct {
            state: Iter,
            read_ahead: u32,
            /// One for the JS object, one for the step in flight.
            refs: u32 = 1,
            /// `return()` was called; a step that has not started yet ends
            /// the iteration instead of calling `next`.
            stopped: std.atomic.Value(bool) = .init(false),
            /// Set by the step that saw the end (or an error).
            exhausted: std.atomic.Value(bool) = .init(false),
            in_flight: bool = false,
            /// No step will be started any more.
            finished: bool = false,
            /// Results produced ahead of the consumer, oldest first.
            buffered: std.ArrayList(Buffered) = .empty,
            /// `next()` calls waiting for a step, oldest first.
            waiters: std.ArrayList(c.napi_deferred) = .empty,

            // Steps that may return `.pending` (`napi.Poll`):
            /// Wakes the parked step.
            hub: if (polls) waker.Hub else void = if (polls) undefined else {},
            /// The step in flight returned `.pending` and waits for a wake
            /// (it stays `in_flight`, with its reference).
            parked: bool = false,
            /// The epoch the current step started at.
            started_at: u32 = 0,
            /// Set by a step that returned `.pending`.
            returned_pending: std.atomic.Value(bool) = .init(false),
            /// The JS object is gone: only waiting `next()` calls remain.
            collected: bool = false,
            /// Released while a wake was still on its way to the JS
            /// thread; the wake frees the memory.
            dead: bool = false,

            fn release(box: *Box, env: Env) void {
                box.refs -= 1;
                if (box.refs != 0) return;
                for (box.buffered.items) |entry| entry.held.deinit(env);
                box.buffered.deinit(config.allocator);
                // (Waiters cannot outlive the producer: a step is always in
                // flight while there are any.)
                box.waiters.deinit(config.allocator);
                if (@hasDecl(Iter, "deinit")) box.state.deinit();
                // A waker may be called until `deinit` returns, so a wake
                // posted just before may still be on its way.
                if (polls and box.hub.postInFlight()) {
                    box.dead = true;
                    return;
                }
                config.allocator.destroy(box);
            }
        };

        /// The parked step's bit in the hub.
        const lane_bit: u32 = 1;

        const Buffered = struct { ok: bool, held: step.Held };

        /// What a step resolves with: `{ value, done }`.
        const Step = struct {
            item: ?ItemType,

            pub fn toNapi(s: Step, env: Env) Error!c.napi_value {
                return result(env, s.item);
            }
        };

        fn result(env: Env, item: ?ItemType) Error!c.napi_value {
            const object = try env.createObject();
            const value = if (item) |i| try convert.toJs(env, i) else try env.getUndefined();
            var done: c.napi_value = null;
            try env.check(c.napi_get_boolean(env.raw, item == null, &done));
            try env.check(c.napi_set_named_property(env.raw, object, "value", value));
            try env.check(c.napi_set_named_property(env.raw, object, "done", done));
            return object;
        }

        const type_tag: c.napi_type_tag = .{
            .lower = 0x6e6170692d616974, // "napi-ait"
            .upper = std.hash.Wyhash.hash(3, @typeName(Iter)),
        };

        /// What JS calls the function. emnapi (WebAssembly) only accepts
        /// identifiers as function names, so it stays anonymous there.
        const self_fn_name: [:0]const u8 = if (@import("builtin").cpu.arch.isWasm()) "" else "[Symbol.asyncIterator]";

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            const box = try config.allocator.create(Box);
            box.* = .{ .state = self.state, .read_ahead = self.read_ahead };
            if (polls) box.hub = .{ .tsfn = null, .instance = undefined, .on_wake = &onWake };
            var owned = false;
            errdefer if (!owned) box.release(env);
            if (polls) box.hub = try waker.Hub.init(env, &onWake);

            const object = try env.createObject();
            inline for (.{ .{ "next", &nextCallback }, .{ "return", &returnCallback } }) |method| {
                var function: c.napi_value = null;
                try env.check(c.napi_create_function(env.raw, method[0], method[0].len, method[1], null, &function));
                try env.check(c.napi_set_named_property(env.raw, object, method[0], function));
            }
            // [Symbol.asyncIterator]() { return this }
            var self_fn: c.napi_value = null;
            try env.check(c.napi_create_function(env.raw, self_fn_name.ptr, self_fn_name.len, &returnThis, null, &self_fn));
            const global: Value = .{ .env = env, .raw = try env.getGlobal() };
            const symbol = try (try global.get("Symbol")).get("asyncIterator");
            try env.check(c.napi_set_property(env.raw, object, symbol.raw, self_fn));

            try env.check(c.napi_type_tag_object(env.raw, object, &type_tag));
            try env.check(c.napi_wrap(env.raw, object, box, &finalize, null, null));
            owned = true;
            return object;
        }

        fn finalize(raw_env: c.napi_env, raw: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            const box: *Box = @ptrCast(@alignCast(raw.?));
            const env: Env = .{ .raw = raw_env };
            // A parked step nobody waits for (a read-ahead) can no longer
            // be observed: it ends, rather than keep the process alive.
            // (One still running ends when it returns `.pending`.)
            box.collected = true;
            if (polls and box.parked and box.waiters.items.len == 0) {
                box.finished = true;
                endParked(env, box);
            }
            box.release(env);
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
            if (box.stopped.load(.acquire)) {
                box.exhausted.store(true, .release);
                return .{ .item = null };
            }
            var args: std.meta.ArgsTuple(@TypeOf(Iter.next)) = undefined;
            args[0] = &box.state;
            if (wants_allocator) args[1] = alloc;
            if (wants_waker) args[waker_index] = .{ .hub = &box.hub };
            const produced = @call(.auto, Iter.next, args);
            const returned = if (@typeInfo(@TypeOf(produced)) == .error_union) produced catch |err| {
                box.exhausted.store(true, .release);
                return err;
            } else produced;
            const item: ?ItemType = if (polls) switch (returned) {
                .pending => {
                    box.returned_pending.store(true, .release);
                    return .{ .item = null };
                },
                .ready => |item| item,
            } else returned;
            if (polls) box.returned_pending.store(false, .release);
            if (item == null) box.exhausted.store(true, .release);
            return .{ .item = item };
        }

        /// Starts a step if one is wanted: for a waiting `next()`, or to
        /// fill the read-ahead buffer.
        fn pump(env: Env, box: *Box) Error!void {
            if (box.in_flight or box.finished) return;
            if (box.buffered.items.len >= box.waiters.items.len + box.read_ahead) return;
            try box.buffered.ensureUnusedCapacity(config.allocator, 1);
            box.in_flight = true;
            box.refs += 1;
            if (polls) box.started_at = box.hub.epochNow();
            step.run(env, Step, stepWork, .{box}, box, stepDone) catch |err| {
                box.in_flight = false;
                box.refs -= 1;
                return err;
            };
        }

        /// On the JS thread: a step is over.
        fn stepDone(box: *Box, env: Env, outcome: step.Outcome) void {
            if (polls and outcome == .resolved and box.returned_pending.load(.acquire)) {
                // Nobody can observe a read-ahead step of a collected
                // iterator: it is the end.
                if (box.collected and box.waiters.items.len == 0) box.finished = true;
            }
            if (polls and outcome == .resolved and box.returned_pending.load(.acquire) and !box.finished) {
                // Not over: it waits for a wake, or runs again at once if
                // one came while it ran. (After `return()` it is the end.)
                if (box.hub.park(env, lane_bit, box.started_at)) {
                    box.parked = true;
                } else {
                    rerun(env, box);
                }
                return;
            }
            defer box.release(env);
            box.in_flight = false;
            if (box.exhausted.load(.acquire)) box.finished = true;
            deliver(env, box, outcome) catch {};
            if (box.finished) {
                // Nothing more is coming for the others.
                endWaiters(env, box);
            } else {
                pump(env, box) catch |err| failWaiters(env, box, err);
            }
        }

        /// Runs the parked (or just returned) step again; it is still in
        /// flight, with its reference.
        fn rerun(env: Env, box: *Box) void {
            box.started_at = box.hub.epochNow();
            step.run(env, Step, stepWork, .{box}, box, stepDone) catch |err| {
                box.in_flight = false;
                failWaiters(env, box, err);
                box.release(env);
            };
        }

        /// A wake arrived on the JS thread.
        fn onWake(hub: *waker.Hub, maybe_env: ?Env) void {
            const box: *Box = @alignCast(@fieldParentPtr("hub", hub));
            hub.received();
            if (box.dead) return config.allocator.destroy(box);
            const env = maybe_env orelse return;
            if (!box.parked or !hub.wokenSince(box.started_at)) return;
            box.parked = false;
            hub.unpark(env, lane_bit);
            rerun(env, box);
        }

        /// Ends the parked step without running it again (`finished` is
        /// set: nothing more will be produced).
        fn endParked(env: Env, box: *Box) void {
            box.parked = false;
            box.hub.unpark(env, lane_bit);
            box.in_flight = false;
            endWaiters(env, box);
            box.release(env);
        }

        fn deliver(env: Env, box: *Box, outcome: step.Outcome) Error!void {
            const ok = outcome == .resolved;
            const value = switch (outcome) {
                .resolved, .rejected => |v| v orelse try env.createZigError(error.OutOfMemory),
            };
            if (box.waiters.items.len > 0) {
                const deferred = box.waiters.orderedRemove(0);
                try env.check(if (ok) c.napi_resolve_deferred(env.raw, deferred, value) else c.napi_reject_deferred(env.raw, deferred, value));
                return;
            }
            // An end needs no buffering (`finished` answers later calls),
            // and after `return()` nothing is delivered any more.
            if ((ok and box.finished) or box.stopped.load(.acquire)) return;
            // `pump` reserved the capacity.
            box.buffered.appendAssumeCapacity(.{ .ok = ok, .held = try step.Held.init(env, value) });
        }

        fn endWaiters(env: Env, box: *Box) void {
            while (box.waiters.items.len > 0) {
                const deferred = box.waiters.orderedRemove(0);
                const end = result(env, null) catch env.getUndefined() catch null;
                _ = c.napi_resolve_deferred(env.raw, deferred, end);
            }
        }

        fn failWaiters(env: Env, box: *Box, err: anyerror) void {
            box.finished = true;
            const reason = env.takeException() orelse (env.createZigError(err) catch null);
            while (box.waiters.items.len > 0) {
                _ = c.napi_reject_deferred(env.raw, box.waiters.orderedRemove(0), reason);
            }
        }

        fn nextCallback(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return next(env, info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn next(env: Env, info: c.napi_callback_info) Error!c.napi_value {
            const box = try boxOf(env, info);
            var deferred: c.napi_deferred = null;
            var promise: c.napi_value = null;
            try env.check(c.napi_create_promise(env.raw, &deferred, &promise));
            if (box.buffered.items.len > 0) {
                const entry = box.buffered.orderedRemove(0);
                const value = try entry.held.take(env);
                try env.check(if (entry.ok) c.napi_resolve_deferred(env.raw, deferred, value) else c.napi_reject_deferred(env.raw, deferred, value));
            } else if (box.finished) {
                try env.check(c.napi_resolve_deferred(env.raw, deferred, try result(env, null)));
                return promise;
            } else {
                try box.waiters.append(config.allocator, deferred);
            }
            pump(env, box) catch |err| {
                // Only reachable with a waiter queued: reject it rather
                // than throw (the promise is already the caller's).
                failWaiters(env, box, err);
            };
            return promise;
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
            box.stopped.store(true, .release);
            box.finished = true;
            for (box.buffered.items) |entry| entry.held.deinit(env);
            box.buffered.clearRetainingCapacity();
            if (polls and box.parked) {
                // A parked step is not run again: every waiter ends now.
                endParked(env, box);
            } else if (!box.in_flight) {
                // (A step in flight still answers the oldest waiter.)
                endWaiters(env, box);
            }
            var deferred: c.napi_deferred = null;
            var promise: c.napi_value = null;
            try env.check(c.napi_create_promise(env.raw, &deferred, &promise));
            try env.check(c.napi_resolve_deferred(env.raw, deferred, try result(env, null)));
            return promise;
        }
    };
}
