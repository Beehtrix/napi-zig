//! `ReadableStreamReader(T)`: read a JS `ReadableStream` from Zig. (1.9)
//!
//!     const Reader = napi.ReadableStreamReader(napi.Bytes);
//!
//!     fn countWork(alloc: Allocator, waker: napi.Waker, reader: Reader, n: *u32) !napi.Poll(napi.Outcome(u32)) {
//!         while (true) switch (reader.next(alloc, waker)) {
//!             .pending => return .pending,                // no thread waits for JS
//!             .ready => |step| switch (try step) {
//!                 .returned => |chunk| if (chunk == null) return .{ .ready = .{ .returned = n.* } } else n.* += 1,
//!                 .threw => |err| return .{ .ready = .{ .threw = err } },  // rejects with the stream's error
//!             },
//!         };
//!     }
//!
//!     pub fn count(alloc: Allocator, stream: Reader) !napi.Async(napi.Outcome(u32)) {
//!         const n = try alloc.create(u32);
//!         n.* = 0;
//!         return .spawn(countWork, .{ stream, n });            // the task owns the reader
//!     }
//!
//! As a parameter it takes a `ReadableStream` (anything with a
//! `getReader()`, `.d.ts`: `ReadableStream<T>`) and locks it: the reader is
//! taken on the JS thread when the call is made and never released, as a
//! consumer that owns the stream does. `next` then reads one chunk at a
//! time from any thread, through a thread-safe function: `reader.read()`
//! runs on the JS thread, the promise it returns is followed, and the
//! chunk is converted there as `T` (anything a thread-safe function can
//! return: `napi.Bytes`, strings, numbers, plain structs), then copied into
//! the allocator `next` is given. A read is only started when `next` asks
//! for one, so the stream's own queueing (`highWaterMark`) decides how far
//! ahead its source runs. `next` takes a `napi.Waker` and returns
//! `.pending` while the read is in flight; it is meant for the work
//! function of a `napi.Async` task (or a stream step) that polls.
//!
//! `next` returns, once ready, `.returned` with a chunk or `null` at the
//! end, `.threw` with what the read rejected with (or threw) - a
//! `napi.Captured`, so that a task can reject with the stream's very error -
//! or a `ReadError` when the env is going away. After the end, an error or
//! a cancel, it keeps returning `null`.
//!
//! `cancel(reason)` (any thread) and `cancelNow(env, reason)` (the JS
//! thread, the source's `cancel` runs before it returns, a synchronous
//! throw is thrown at once) call `reader.cancel(reason)` and end the reader
//! at once: a `next` that waits for a read is woken and returns `null`,
//! even if the read never settles. Both return a `Cancel`: what
//! `reader.cancel()` returned, followed as `await` follows it, to poll or
//! wait for (or `deinit` to ignore).
//!
//! Each handle (the value received, and each `share()`) must be released
//! with `deinit` (any thread) - unless it was handed to
//! `napi.Async(...).spawn`, whose task owns it and releases it when it
//! ends. Reading through two handles at once is not supported; a shared
//! handle is for cancelling from elsewhere.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const env_mod = @import("../core/env.zig");
const Env = env_mod.Env;
const Error = env_mod.Error;
const Value = @import("../core/value.zig").Value;
const waker_mod = @import("waker.zig");
const Waker = waker_mod.Waker;
const Poll = waker_mod.Poll;
const tsfn_mod = @import("threadsafe_function.zig");
const ThreadsafeFunction = tsfn_mod.ThreadsafeFunction;
const Outcome = @import("../types/captured.zig").Outcome;

/// Why `next` or `cancel` could not reach JS: the env is going away
/// (`Closing`), or memory ran out.
pub const ReadError = tsfn_mod.CallError;

pub fn ReadableStreamReader(comptime T: type) type {
    return struct {
        state: *State,

        const Self = @This();
        pub const Chunk = T;
        pub const napi_ts = .{ .readable_stream = T };
        /// May be moved to another thread.
        pub const napi_sendable = true;
        /// Released by a `napi.Async` task it is handed to, when the task
        /// ends.
        pub const napi_task_owned = true;

        /// What one `reader.read()` resolved with.
        const Step = struct {
            done: bool,
            value: ?T,

            pub fn fromNapi(env: Env, raw: c.napi_value, arena: Allocator) Error!Step {
                if (try env.typeOf(raw) != .object) return env.throw(.type_error, "ReadableStream reader: read() did not resolve with an object", .{});
                const result: Value = .{ .env = env, .raw = raw };
                const done = try result.get("done");
                var truthy: c.napi_value = null;
                var is_done = false;
                try env.check(c.napi_coerce_to_bool(env.raw, done.raw, &truthy));
                try env.check(c.napi_get_value_bool(env.raw, truthy, &is_done));
                if (is_done) return .{ .done = true, .value = null };
                const value = try result.get("value");
                return .{ .done = false, .value = try convert.fromJs(T, env, value.raw, arena) };
            }
        };

        /// The reason handed to `reader.cancel()`: `undefined` for none,
        /// as when JS calls it without one.
        const Reason = struct {
            text: ?[]const u8,

            pub const napi_plain_data = true;

            pub fn toNapi(self: Reason, env: Env) Error!c.napi_value {
                return if (self.text) |t| env.createString(t) else env.getUndefined();
            }
        };

        const ReadFn = ThreadsafeFunction(fn () Step);
        const CancelFn = ThreadsafeFunction(fn (Reason) void);

        /// A cancel in flight: `poll(alloc, waker)`, `wait(alloc)`,
        /// `isDone()`, `deinit()` as for a thread-safe function call
        /// (`.returned` when `reader.cancel()` fulfilled, `.threw` with
        /// its rejection).
        pub const Cancel = CancelFn.Pending;

        const State = struct {
            /// Zig handles.
            handles: std.atomic.Value(u32) = .init(1),
            locked: std.atomic.Value(bool) = .init(false),
            read_fn: ReadFn = undefined,
            cancel_fn: CancelFn = undefined,
            /// Thread-safe functions not finalized yet (JS side).
            open: u8 = 0,
            /// The last handle is gone.
            released: bool = false,
            /// The JS reader (deleted with `cancel_fn`).
            reader_ref: c.napi_ref = null,
            env_serial: u32,
            js_thread: std.Thread.Id,
            reading: ?ReadFn.Pending = null,
            waker: ?Waker = null,
            ended: bool = false,

            fn lock(s: *State) void {
                while (s.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
            }

            fn unlock(s: *State) void {
                s.locked.store(false, .release);
            }

            /// Ends the reader: a read in flight is dropped and a waiting
            /// `next` woken. Locked.
            fn endLocked(s: *State) void {
                s.ended = true;
                if (s.reading) |p| p.deinit();
                s.reading = null;
                if (s.waker) |w| w.wake();
                s.waker = null;
            }

            fn finalize(raw_env: c.napi_env, data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
                const s: *State = @ptrCast(@alignCast(data.?));
                s.lock();
                s.open -= 1;
                if (s.open == 0) {
                    if (s.reader_ref != null and raw_env != null) _ = c.napi_delete_reference(raw_env, s.reader_ref);
                    s.reader_ref = null;
                    // (The env is going away: nothing can be read any more.)
                    if (!s.ended) s.endLocked();
                }
                const free = s.open == 0 and s.released;
                s.unlock();
                if (free) config.allocator.destroy(s);
            }
        };

        /// Converting from JS never allocates (see `napi.Function.call`).
        pub const napi_no_arena = true;

        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            const stream: Value = .{ .env = env, .raw = raw };
            const kind = try env.typeOf(raw);
            if (kind != .object and kind != .function) return env.throw(.type_error, "expected a ReadableStream", .{});
            const get_reader = try stream.get("getReader");
            if (try get_reader.typeOf() != .function) return env.throw(.type_error, "expected a ReadableStream", .{});
            const reader = try get_reader.call(stream, .{});
            if (try reader.typeOf() != .object) return env.throw(.type_error, "ReadableStream: getReader() did not return a reader", .{});
            return open(env, reader.raw);
        }

        /// A reader for `reader`, a JS stream reader (`stream.getReader()`)
        /// already in hand. JS thread.
        pub fn open(env: Env, reader: c.napi_value) Error!Self {
            const serial = (try env.instanceData()).serial;
            const reader_value: Value = .{ .env = env, .raw = reader };
            const read_js = try bound(env, reader_value, "read", &readJs);
            const cancel_js = try bound(env, reader_value, "cancel", &cancelJs);
            const s = try config.allocator.create(State);
            s.* = .{ .env_serial = serial, .js_thread = std.Thread.getCurrentId() };
            env.check(c.napi_create_reference(env.raw, reader, 1, &s.reader_ref)) catch |err| {
                config.allocator.destroy(s);
                return err;
            };
            s.read_fn = ReadFn.createInternal(env, read_js, s, &State.finalize) catch |err| {
                _ = c.napi_delete_reference(env.raw, s.reader_ref);
                config.allocator.destroy(s);
                return err;
            };
            s.open = 1;
            s.cancel_fn = CancelFn.createInternal(env, cancel_js, s, &State.finalize) catch |err| {
                // The finalizer of `read_fn` frees the state.
                s.released = true;
                s.read_fn.release();
                return err;
            };
            s.open = 2;
            return .{ .state = s };
        }

        /// `native.bind(reader)`.
        fn bound(env: Env, reader: Value, name: [:0]const u8, native: c.napi_callback) Error!c.napi_value {
            var func: c.napi_value = null;
            try env.check(c.napi_create_function(env.raw, name.ptr, name.len, native, null, &func));
            const f: Value = .{ .env = env, .raw = func };
            return (try (try f.get("bind")).call(f, .{reader})).raw;
        }

        /// `this.read()`, `this` being the JS reader.
        fn readJs(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            var this: c.napi_value = null;
            if (c.napi_get_cb_info(raw_env, info, null, null, &this, null) != .ok) return null;
            const reader: Value = .{ .env = env, .raw = this };
            const read = reader.get("read") catch return null;
            if ((read.typeOf() catch return null) != .function) {
                env.throw(.type_error, "ReadableStream reader has no read method", .{}) catch {};
                return null;
            }
            return (read.call(reader, .{}) catch return null).raw;
        }

        /// `this.cancel(reason)`; throws if the reader has no `cancel`.
        fn cancelJs(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            var argv: [1]c.napi_value = .{null};
            var argc: usize = 1;
            var this: c.napi_value = null;
            if (c.napi_get_cb_info(raw_env, info, &argc, &argv, &this, null) != .ok) return null;
            if (argc == 0 or argv[0] == null) argv[0] = env.getUndefined() catch return null;
            return callCancel(env, .{ .env = env, .raw = this }, argv[0]) catch null;
        }

        fn callCancel(env: Env, reader: Value, reason: c.napi_value) Error!c.napi_value {
            const cancel_fn = try reader.get("cancel");
            if (try cancel_fn.typeOf() != .function) return env.throw(.@"error", "ReadableStream reader has no cancel method", .{});
            return (try cancel_fn.call(reader, .{Value{ .env = env, .raw = reason }})).raw;
        }

        /// The next chunk: `.pending` while a read is in flight (`waker`
        /// is woken when it settles), then `.returned` with the chunk
        /// (copied into `alloc`) or `null` at the end, or `.threw` with
        /// the stream's error. Any thread; one caller at a time.
        pub fn next(self: Self, alloc: Allocator, waker: Waker) Poll(ReadError!Outcome(?T)) {
            const s = self.state;
            s.lock();
            defer s.unlock();
            if (s.ended) return .{ .ready = .{ .returned = null } };
            s.waker = waker;
            const pending = s.reading orelse blk: {
                const p = s.read_fn.start(.{}) catch |err| {
                    s.ended = true;
                    s.waker = null;
                    return .{ .ready = err };
                };
                s.reading = p;
                break :blk p;
            };
            const result = switch (pending.poll(alloc, waker)) {
                .pending => return .pending,
                .ready => |r| r,
            };
            s.reading = null;
            s.waker = null;
            const outcome = result catch |err| {
                s.ended = true;
                return .{ .ready = err };
            };
            switch (outcome) {
                .returned => |step| {
                    if (step.done) {
                        s.ended = true;
                        return .{ .ready = .{ .returned = null } };
                    }
                    return .{ .ready = .{ .returned = step.value.? } };
                },
                .threw => |thrown| {
                    // A stream that errored keeps rejecting; it is over.
                    s.ended = true;
                    return .{ .ready = .{ .threw = thrown } };
                },
            }
        }

        /// Cancels the stream through its reader - `reader.cancel(reason)`
        /// runs on the JS thread a little later - and ends the reader at
        /// once. Any thread (also the JS thread, where the call is queued
        /// all the same).
        pub fn cancel(self: Self, reason: ?[]const u8) ReadError!Cancel {
            const s = self.state;
            s.lock();
            defer s.unlock();
            const pending = try s.cancel_fn.start(.{Reason{ .text = reason }});
            s.endLocked();
            return pending;
        }

        /// `cancel` on the JS thread, at once: the source's `cancel` has
        /// run when it returns, and a synchronous throw (or a reader
        /// without `cancel`) is thrown here. The reader ends either way.
        /// Throws an `Error` if called from another thread or env.
        pub fn cancelNow(self: Self, env: Env, reason: ?[]const u8) Error!Cancel {
            const s = self.state;
            const data = try env.instanceData();
            if (data.serial != s.env_serial or std.Thread.getCurrentId() != s.js_thread) {
                return env.throw(.@"error", "napi.ReadableStreamReader.cancelNow must be called on the stream's JavaScript thread, with its env", .{});
            }
            s.lock();
            const reader_ref = s.reader_ref;
            if (!s.ended) s.endLocked();
            // (Not locked while JS runs: the source's cancel may call here
            // again.)
            s.unlock();
            if (reader_ref == null) return env.throw(.@"error", "ReadableStream reader is closed", .{});
            var reader: c.napi_value = null;
            try env.check(c.napi_get_reference_value(env.raw, reader_ref, &reader));
            const js_reason = if (reason) |r| try env.createString(r) else try env.getUndefined();
            const returned = try callCancel(env, .{ .env = env, .raw = reader }, js_reason);
            return CancelFn.pendingFor(env, returned);
        }

        /// Whether the reader has ended (end of stream, error, cancel).
        pub fn isEnded(self: Self) bool {
            const s = self.state;
            s.lock();
            defer s.unlock();
            return s.ended;
        }

        /// Another handle to the same reader, e.g. to cancel from another
        /// thread or a later JS call. Released with its own `deinit`.
        pub fn share(self: Self) Self {
            _ = self.state.handles.fetchAdd(1, .monotonic);
            return self;
        }

        /// Releases this handle. When the last one goes, a read in flight is
        /// dropped and the JS side is released (the stream stays locked).
        /// Any thread.
        pub fn deinit(self: Self) void {
            const s = self.state;
            if (s.handles.fetchSub(1, .acq_rel) != 1) return;
            s.lock();
            s.released = true;
            if (s.reading) |p| p.deinit();
            s.reading = null;
            s.waker = null;
            s.ended = true;
            const open_now = s.open;
            if (open_now != 0) {
                // The finalizers free the state.
                s.read_fn.release();
                s.cancel_fn.release();
            }
            s.unlock();
            if (open_now == 0) config.allocator.destroy(s);
        }

        pub fn napiAbandon(self: Self, _: Env) void {
            self.deinit();
        }
    };
}
