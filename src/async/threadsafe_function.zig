//! `ThreadsafeFunction`: call a JS function from any thread.
//!
//!     pub fn watch(cb: napi.ThreadsafeFunction(fn (u32, []const u8) void)) !void {
//!         const t = try std.Thread.spawn(.{}, worker, .{cb});
//!         t.detach();
//!     }
//!     fn worker(cb: napi.ThreadsafeFunction(fn (u32, []const u8) void)) void {
//!         defer cb.release();
//!         cb.call(.{ 1, "hello" }) catch {};
//!     }
//!
//! Arguments are deep-copied when `call` is made, so they may point to
//! memory that is freed right afterwards. The function keeps the event loop
//! alive until `release` is called (or use `unref`).
//!
//! ## Getting the result back (1.8)
//!
//! When the signature has a return type, a call can wait for what the JS
//! function returned - or threw:
//!
//!     const Ask = napi.ThreadsafeFunction(fn (u32) []const u8);
//!
//!     fn worker(alloc: Allocator, ask: Ask) !void {
//!         switch (try ask.callWait(alloc, .{42})) {      // blocks this thread
//!             .returned => |answer| ...,                  // converted into `alloc`
//!             .threw => |thrown| thrown.deinit(),         // or hand it back to JS
//!         }
//!     }
//!
//! If the JS function returns a promise (or any thenable), the call waits
//! for it to settle. The result is converted on the JS thread; a value
//! that does not convert counts as a throw of the conversion's `TypeError`.
//! `start` queues the call and returns a `Pending` instead, which can be
//! waited for (`wait`, `timedWait`) or polled from a step that takes a
//! `napi.Waker` (`poll`), e.g. the work function of a `napi.Async` task,
//! so that no thread is held while JS runs. Never wait on the JS thread
//! itself: that would deadlock (`error.WouldDeadlock`).
//!
//! Arguments may also be Zig errors (`?anyerror` for an err-first
//! callback: `null`, or an `Error` whose message and `code` are the error
//! name) and handles made on the JS thread that are `napi_sendable`
//! (`napi.Captured`, `napi.Reference(T)`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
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
const captured_mod = @import("../types/captured.zig");
const Captured = captured_mod.Captured;
const Outcome = captured_mod.Outcome;

pub const CallError = error{
    /// The function has been released/aborted or the env is shutting down.
    Closing,
    QueueFull,
    OutOfMemory,
    Unexpected,
    /// A wait on the JS thread, which is the one that would have to run
    /// the call. (1.8)
    WouldDeadlock,
};

pub fn ThreadsafeFunction(comptime Signature: type) type {
    const fn_info = switch (@typeInfo(Signature)) {
        .@"fn" => |f| f,
        else => @compileError("napi.ThreadsafeFunction expects a function type, e.g. napi.ThreadsafeFunction(fn (u32) void)"),
    };

    return struct {
        raw: c.napi_threadsafe_function,
        /// The thread the function was received on (the JS thread).
        js_thread: std.Thread.Id,
        /// The serial of its env: once the env is gone (a worker that
        /// exited), the host has freed the function, and a call, `acquire`
        /// or `release` must not reach it (#35).
        env_serial: u32,

        const Self = @This();
        pub const Args = std.meta.ArgsTuple(Signature);
        /// What the JS function returns (converted on the JS thread).
        pub const Result = fn_info.return_type.?;
        pub const napi_ts = if (Result == void)
            .{ .function = Signature, .returns_void = true }
        else
            .{ .function = Signature, .returns_awaitable = true };

        const Packet = struct {
            arena: ArenaAllocator,
            args: Args,
            /// Set for a call whose result is waited for.
            reply: ?*Reply = null,
            /// The reply's key in its env's tracked results (`live.track`).
            key: u32 = 0,
            /// How many arguments were handed to JS.
            args_taken: usize = 0,
        };

        /// Converting from JS never allocates (see `napi.Function.call`).
        pub const napi_no_arena = true;

        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            if (try env.typeOf(raw) != .function) return env.throw(.type_error, "expected a function", .{});
            const serial = (try env.instanceData()).serial;
            const name = try env.createString("napi-zig:tsfn");
            var result: c.napi_threadsafe_function = null;
            try env.check(c.napi_create_threadsafe_function(env.raw, raw, null, name, 0, 1, null, null, null, &callJs, &result));
            return .{ .raw = result, .js_thread = std.Thread.getCurrentId(), .env_serial = serial };
        }

        /// A thread-safe function for `js_fn` whose `finalize(data)` runs
        /// on the JS thread once it is released for good or the env goes
        /// away; it does not keep the event loop alive. Internal (the
        /// building block of `napi.ReadableStreamReader`).
        pub fn createInternal(
            env: Env,
            js_fn: c.napi_value,
            data: ?*anyopaque,
            finalize: *const fn (env: c.napi_env, data: ?*anyopaque, hint: ?*anyopaque) callconv(.c) void,
        ) Error!Self {
            const serial = (try env.instanceData()).serial;
            const name = try env.createString("napi-zig:tsfn");
            var result: c.napi_threadsafe_function = null;
            try env.check(c.napi_create_threadsafe_function(env.raw, js_fn, null, name, 0, 1, data, finalize, null, &callJs, &result));
            _ = c.napi_unref_threadsafe_function(env.raw, result);
            return .{ .raw = result, .js_thread = std.Thread.getCurrentId(), .env_serial = serial };
        }

        /// A `Pending` for a value JS already returned (JS thread): settled
        /// like the result of a call - a promise or thenable is followed as
        /// `await` follows it. Internal.
        pub fn pendingFor(env: Env, value: c.napi_value) Error!Pending {
            const reply = try config.allocator.create(Reply);
            reply.* = .{ .arena = .init(config.allocator), .js_thread = std.Thread.getCurrentId() };
            reply.settleWith(env, value);
            return .{ .reply = reply };
        }

        /// Called by the binding layer when a later argument fails to
        /// convert, so the exported function never sees this handle.
        pub fn napiAbandon(self: Self, _: Env) void {
            self.release();
        }

        /// Queues a call to the JS function; returns immediately. What it
        /// returns is ignored (an exception it throws is uncaught).
        pub fn call(self: Self, args: Args) CallError!void {
            return self.enqueue(args, .nonblocking, null, 0);
        }

        /// Like `call`, but blocks while the queue is full.
        pub fn callBlocking(self: Self, args: Args) CallError!void {
            return self.enqueue(args, .blocking, null, 0);
        }

        /// Calls the JS function and blocks the calling thread until it has
        /// returned (or a promise it returned has settled). The result is
        /// converted into `alloc`. Not on the JS thread. (1.8)
        pub fn callWait(self: Self, alloc: Allocator, args: Args) CallError!Outcome(Result) {
            const pending = try self.start(args);
            return pending.wait(alloc);
        }

        /// Queues a call whose result is wanted later: wait for it, poll it
        /// or drop it (`deinit`). Any thread. (1.8)
        pub fn start(self: Self, args: Args) CallError!Pending {
            const reply = try config.allocator.create(Reply);
            reply.* = .{ .arena = .init(config.allocator), .js_thread = self.js_thread };
            // From here until the call runs (and while a promise it
            // returns is pending), the env's teardown settles the reply
            // with `Closing`: a host that never runs a call queued at
            // teardown (Deno 2.9) must not keep its caller waiting (#44).
            const key = env_mod.live.track(self.env_serial, &reply.settle) catch |err| {
                reply.arena.deinit();
                config.allocator.destroy(reply);
                return err;
            };
            self.enqueue(args, .nonblocking, reply, key) catch |err| {
                // The teardown took it meanwhile: it settles it.
                if (env_mod.live.untrack(key) == null) return .{ .reply = reply };
                reply.arena.deinit();
                config.allocator.destroy(reply);
                return err;
            };
            return .{ .reply = reply };
        }

        /// Arguments made of a few bytes of plain values (numbers, bools,
        /// enums) travel in the data pointer of the call itself, so that a
        /// call allocates nothing (and frees nothing on the JS thread).
        const inline_args = @sizeOf(Args) < @sizeOf(usize) and isInlineable(Args);

        fn isInlineable(comptime T: type) bool {
            return switch (@typeInfo(T)) {
                .int, .float, .bool => true,
                .@"enum" => !convert.hasHook(T, "toNapi"),
                .@"struct" => |s| blk: {
                    if (s.layout == .@"packed" or convert.hasHook(T, "napi_sendable") or
                        convert.hasHook(T, "toNapi") or convert.hasHook(T, "fromNapi")) break :blk false;
                    for (s.field_types) |F| if (!isInlineable(F)) break :blk false;
                    break :blk true;
                },
                else => false,
            };
        }

        /// The data pointer for inline arguments: their bytes above a low
        /// bit that is always set (a null pointer would mean "no data").
        fn packInline(args: Args) *anyopaque {
            var bits: usize = 0;
            @memcpy(std.mem.asBytes(&bits)[0..@sizeOf(Args)], std.mem.asBytes(&args));
            return @ptrFromInt((bits << 8) | 1);
        }

        fn unpackInline(data: *anyopaque) Args {
            const bits = @intFromPtr(data) >> 8;
            var args: Args = undefined;
            @memcpy(std.mem.asBytes(&args), std.mem.asBytes(&bits)[0..@sizeOf(Args)]);
            return args;
        }

        fn enqueue(self: Self, args: Args, mode: c.napi_threadsafe_function_call_mode, reply: ?*Reply, key: u32) CallError!void {
            if (inline_args and reply == null) {
                if (!env_mod.live.enter(self.env_serial)) return error.Closing;
                defer env_mod.live.leave(self.env_serial);
                return switch (c.napi_call_threadsafe_function(self.raw, packInline(args), mode)) {
                    .ok => {},
                    .closing => error.Closing,
                    .queue_full => error.QueueFull,
                    else => error.Unexpected,
                };
            }
            const packet = try config.allocator.create(Packet);
            packet.arena = .init(config.allocator);
            errdefer {
                packet.arena.deinit();
                config.allocator.destroy(packet);
            }
            packet.args = try clone(Args, packet.arena.allocator(), args);
            packet.reply = reply;
            packet.key = key;
            packet.args_taken = 0;
            if (!env_mod.live.enter(self.env_serial)) return error.Closing;
            defer env_mod.live.leave(self.env_serial);
            switch (c.napi_call_threadsafe_function(self.raw, packet, mode)) {
                .ok => {},
                .closing => return error.Closing,
                .queue_full => return error.QueueFull,
                else => return error.Unexpected,
            }
        }

        /// Declares that one more thread uses the function.
        pub fn acquire(self: Self) CallError!void {
            if (!env_mod.live.enter(self.env_serial)) return error.Closing;
            defer env_mod.live.leave(self.env_serial);
            if (c.napi_acquire_threadsafe_function(self.raw) != .ok) return error.Closing;
        }

        /// Declares that the calling thread is done with the function. When
        /// every user has released it, the function is destroyed. After
        /// its env is gone (a worker that exited) it is a no-op: the
        /// function went with the env.
        pub fn release(self: Self) void {
            if (!env_mod.live.enter(self.env_serial)) return;
            defer env_mod.live.leave(self.env_serial);
            _ = c.napi_release_threadsafe_function(self.raw, .release);
        }

        /// Releases the function and makes further `call`s fail with `Closing`.
        pub fn abort(self: Self) void {
            if (!env_mod.live.enter(self.env_serial)) return;
            defer env_mod.live.leave(self.env_serial);
            _ = c.napi_release_threadsafe_function(self.raw, .abort);
        }

        /// Lets the process exit even if the function has not been released. JS thread only.
        pub fn unref(self: Self, env: Env) void {
            _ = c.napi_unref_threadsafe_function(env.raw, self.raw);
        }

        /// Undoes `unref`. JS thread only.
        pub fn ref(self: Self, env: Env) void {
            _ = c.napi_ref_threadsafe_function(env.raw, self.raw);
        }

        fn callJs(raw_env: c.napi_env, js_callback: c.napi_value, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
            if (inline_args and @intFromPtr(data) & 1 != 0) {
                if (raw_env == null or js_callback == null) return;
                const env: Env = .{ .raw = raw_env };
                const args = unpackInline(data.?);
                var argv: [args.len]c.napi_value = undefined;
                inline for (0..args.len) |i| argv[i] = convert.toJs(env, args[i]) catch return;
                const recv = env.getUndefined() catch return;
                // (A pending exception is reported as uncaught, as below.)
                _ = c.napi_call_function(raw_env, recv, js_callback, argv.len, &argv, null);
                return;
            }
            const packet: *Packet = @ptrCast(@alignCast(data orelse return));
            defer {
                abandonArgs(raw_env, packet);
                packet.arena.deinit();
                config.allocator.destroy(packet);
            }
            // The env's teardown has settled the reply (which may be freed
            // by now): nobody waits for the call.
            const reply = if (packet.reply) |r| (if (env_mod.live.untrack(packet.key) != null) r else return) else null;
            // Both are null when the env is being torn down.
            if (raw_env == null or js_callback == null) {
                if (reply) |r| r.complete(error.Closing);
                return;
            }
            const env: Env = .{ .raw = raw_env };

            var argv: [packet.args.len]c.napi_value = undefined;
            var converted: usize = 0;
            inline for (0..packet.args.len) |i| {
                argv[i] = convert.toJs(env, packet.args[i]) catch {
                    packet.args_taken = converted;
                    // (Without a reply, the exception is reported as
                    // uncaught, like a throw of the callback.)
                    if (reply) |r| r.settleWithException(env);
                    return;
                };
                converted = i + 1;
            }
            packet.args_taken = converted;
            const recv = env.getUndefined() catch {
                if (reply) |r| r.complete(error.Unexpected);
                return;
            };
            if (reply == null) {
                // A JS exception left pending here is reported by Node.js
                // as an uncaught exception, which is the right outcome for
                // a callback.
                _ = c.napi_call_function(raw_env, recv, js_callback, argv.len, &argv, null);
                return;
            }
            var result: c.napi_value = null;
            if (c.napi_call_function(raw_env, recv, js_callback, argv.len, &argv, &result) != .ok) {
                return reply.?.settleWithException(env);
            }
            reply.?.settleWith(env, result);
        }

        /// Sendable handles among the arguments that were never converted
        /// (so never handed to JS) are released.
        fn abandonArgs(raw_env: c.napi_env, packet: *Packet) void {
            inline for (0..packet.args.len) |i| {
                const A = @TypeOf(packet.args[i]);
                if (comptime convert.hasHook(A, "napi_sendable") and convert.hasHook(A, "napiAbandon")) {
                    if (i >= packet.args_taken) {
                        if (raw_env != null) packet.args[i].napiAbandon(.{ .raw = raw_env });
                    }
                }
            }
        }

        /// A call in flight whose result is wanted. Shared by the caller
        /// and the JS thread; freed by whichever lets go last.
        const Reply = struct {
            /// The caller and the JS side.
            holders: std.atomic.Value(u8) = .init(2),
            done: std.Io.Event = .unset,
            /// Guards `waker` against `complete`.
            locked: std.atomic.Value(bool) = .init(false),
            waker: ?Waker = null,
            finished: bool = false,
            /// What `outcome` points into.
            arena: ArenaAllocator,
            outcome: CallError!Outcome(Result) = error.Closing,
            js_thread: std.Thread.Id,
            /// While a promise the callback returned is pending, its env
            /// tracks the reply (`live.track`), and settles it with
            /// `Closing` if it is torn down first (#44).
            settle: env_mod.live.Settle = .{ .close = closeTracked },

            fn lock(r: *Reply) void {
                while (r.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
            }

            fn unlock(r: *Reply) void {
                r.locked.store(false, .release);
            }

            /// JS thread: the callback returned `value`. A promise (or
            /// thenable) is waited for.
            fn settleWith(r: *Reply, env: Env, value: c.napi_value) void {
                switch (thenable(env, value)) {
                    .yes => r.adopt(env, value),
                    .no => r.settleWithValue(env, value),
                    // As for `await`: a `then` getter that throws rejects.
                    .threw => r.settleWithException(env),
                }
            }

            fn settleWithValue(r: *Reply, env: Env, value: c.napi_value) void {
                if (Result == void) return r.complete(.{ .returned = {} });
                const converted = convert.fromJs(Result, env, value, r.arena.allocator()) catch
                    return r.settleWithException(env);
                r.complete(.{ .returned = converted });
            }

            /// JS thread: what is pending in the env is the outcome.
            /// Nothing pending (or nothing that can still be held) while
            /// JS did not run means that the env is going away - a worker
            /// terminated in the middle of the call: `Closing` (#44).
            fn settleWithException(r: *Reply, env: Env) void {
                const pending = Captured.takePending(env) catch |err| return r.complete(switch (err) {
                    error.OutOfMemory => error.OutOfMemory,
                    error.PendingException => error.Closing,
                });
                const thrown = pending orelse return r.complete(error.Closing);
                r.complete(.{ .threw = thrown });
            }

            fn settleWithCaptured(r: *Reply, env: Env, value: c.napi_value) void {
                const thrown = Captured.capture(env, value) catch return r.complete(error.OutOfMemory);
                r.complete(.{ .threw = thrown });
            }

            /// Waits for the thenable `value` to settle - or for its env's
            /// teardown, which settles the reply with `Closing` (the
            /// JS side's hold then goes with it): a promise that never
            /// settles must not keep a waiting thread forever (#44).
            fn adopt(r: *Reply, env: Env, value: c.napi_value) void {
                const data = env.existingInstanceData() orelse return r.complete(error.Closing);
                const key = env_mod.live.track(data.serial, &r.settle) catch |err| return r.complete(err);
                react(env, value, key) catch {
                    // (Its settle functions will not run; this is the env's
                    // thread, so its teardown cannot have taken it.)
                    if (env_mod.live.untrack(key) != null) r.settleWithException(env);
                };
            }

            fn closeTracked(settle: *env_mod.live.Settle) void {
                const r: *Reply = @alignCast(@fieldParentPtr("settle", settle));
                r.complete(error.Closing);
            }

            /// `Promise.prototype.then.call(Promise.resolve(value),
            /// onFulfilled, onRejected)`: like `await`, a native promise is
            /// followed without looking up its own `then`. The settle
            /// functions carry the reply's `key`, not its address: one
            /// called after the env's teardown settled the reply (which
            /// may be freed by then) finds the key gone.
            fn react(env: Env, value: c.napi_value, key: u32) Error!void {
                const global: Value = .{ .env = env, .raw = try env.getGlobal() };
                const promise_ctor = try global.get("Promise");
                const promise = try (try promise_ctor.get("resolve")).call(promise_ctor, .{Value{ .env = env, .raw = value }});
                const then = try (try promise_ctor.get("prototype")).get("then");
                var on_fulfilled: c.napi_value = null;
                var on_rejected: c.napi_value = null;
                const data: *anyopaque = @ptrFromInt(key);
                try env.check(c.napi_create_function(env.raw, "", 0, &fulfilled, data, &on_fulfilled));
                try env.check(c.napi_create_function(env.raw, "", 0, &rejected, data, &on_rejected));
                _ = try then.call(promise, .{ Value{ .env = env, .raw = on_fulfilled }, Value{ .env = env, .raw = on_rejected } });
            }

            fn fulfilled(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                const r, const arg = settledArg(raw_env, info) orelse return null;
                r.settleWithValue(.{ .raw = raw_env }, arg);
                return null;
            }

            fn rejected(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                const r, const arg = settledArg(raw_env, info) orelse return null;
                r.settleWithCaptured(.{ .raw = raw_env }, arg);
                return null;
            }

            fn settledArg(raw_env: c.napi_env, info: c.napi_callback_info) ?struct { *Reply, c.napi_value } {
                var argv: [1]c.napi_value = .{null};
                var argc: usize = 1;
                var data: ?*anyopaque = null;
                if (c.napi_get_cb_info(raw_env, info, &argc, &argv, null, &data) != .ok) return null;
                // Gone if the env's teardown settled it.
                const settle = env_mod.live.untrack(@intCast(@intFromPtr(data.?))) orelse return null;
                const r: *Reply = @alignCast(@fieldParentPtr("settle", settle));
                if (argv[0] == null) argv[0] = (Env{ .raw = raw_env }).getUndefined() catch return null;
                return .{ r, argv[0] };
            }

            /// JS thread (or teardown): hands the outcome over, once.
            fn complete(r: *Reply, outcome: CallError!Outcome(Result)) void {
                r.lock();
                r.outcome = outcome;
                r.finished = true;
                const w = r.waker;
                r.unlock();
                r.done.set(io);
                if (w) |w_| w_.wake();
                r.let_go();
            }

            fn let_go(r: *Reply) void {
                if (r.holders.fetchSub(1, .acq_rel) != 1) return;
                // The caller dropped it first: nobody takes the outcome.
                if (r.outcome) |o| o.deinit() else |_| {}
                r.arena.deinit();
                config.allocator.destroy(r);
            }
        };

        /// A call queued by `start`. Exactly one of `wait`, a `timedWait`
        /// that does not time out, a `poll` that returns `.ready`, or
        /// `deinit` consumes it. (1.8)
        pub const Pending = struct {
            reply: *Reply,

            /// Blocks until the call has completed; the result is copied
            /// into `alloc`. Not on the JS thread.
            pub fn wait(self: Pending, alloc: Allocator) CallError!Outcome(Result) {
                if (std.Thread.getCurrentId() == self.reply.js_thread) {
                    self.deinit();
                    return error.WouldDeadlock;
                }
                self.reply.done.waitUncancelable(io);
                return self.take(alloc);
            }

            /// `wait`, giving up after `timeout_ns` nanoseconds with
            /// `error.Timeout` (the call stays pending: wait again or
            /// `deinit`).
            pub fn timedWait(self: Pending, alloc: Allocator, timeout_ns: u64) (CallError || error{Timeout})!Outcome(Result) {
                if (std.Thread.getCurrentId() == self.reply.js_thread) return error.WouldDeadlock;
                self.reply.done.waitTimeout(io, .{ .duration = .{
                    .raw = .fromNanoseconds(@intCast(timeout_ns)),
                    .clock = .awake,
                } }) catch |err| switch (err) {
                    error.Timeout => if (!self.reply.done.isSet()) return error.Timeout,
                    error.Canceled => return error.Timeout,
                };
                return self.take(alloc);
            }

            /// For a step that takes a `napi.Waker`: `.ready` (the result
            /// copied into `alloc`) once the call has completed, else
            /// `.pending`, and `waker` is woken when it completes.
            pub fn poll(self: Pending, alloc: Allocator, waker: Waker) Poll(CallError!Outcome(Result)) {
                const r = self.reply;
                r.lock();
                if (!r.finished) {
                    r.waker = waker;
                    r.unlock();
                    return .pending;
                }
                r.unlock();
                return .{ .ready = self.take(alloc) };
            }

            /// Whether the call has completed (`wait` would not block).
            pub fn isDone(self: Pending) bool {
                return self.reply.done.isSet();
            }

            /// Drops the call: its result, when it comes, is discarded.
            /// Any thread.
            pub fn deinit(self: Pending) void {
                const r = self.reply;
                r.lock();
                r.waker = null;
                r.unlock();
                r.let_go();
            }

            fn take(self: Pending, alloc: Allocator) CallError!Outcome(Result) {
                const r = self.reply;
                defer {
                    // Ownership of a thrown value has moved to the result.
                    r.outcome = error.Closing;
                    r.let_go();
                }
                const outcome = try r.outcome;
                return switch (outcome) {
                    .returned => |v| .{ .returned = try clone(Result, alloc, v) },
                    .threw => |t| .{ .threw = t },
                };
            }
        };
    };
}

/// What callers block with. napi-zig's threads are not tasks of an `Io`
/// instance; the futexes of the process-wide one work from any thread.
const io = std.Io.Threaded.global_single_threaded.io();

/// Whether `await` would follow `value`. `.threw`: reading its `then`
/// threw, and the exception is pending.
fn thenable(env: Env, value: c.napi_value) enum { yes, no, threw } {
    const kind = env.typeOf(value) catch return .no;
    if (kind != .object and kind != .function) return .no;
    var is_promise = false;
    if (c.napi_is_promise(env.raw, value, &is_promise) == .ok and is_promise) return .yes;
    const then = (Value{ .env = env, .raw = value }).get("then") catch return .threw;
    return if ((then.typeOf() catch return .no) == .function) .yes else .no;
}

/// Deep-copies `value` into `arena` so it can cross threads.
pub fn clone(comptime T: type, arena: Allocator, value: T) Allocator.Error!T {
    switch (@typeInfo(T)) {
        .pointer => |p| switch (p.size) {
            .slice => {
                const out = if (comptime p.sentinel()) |s|
                    try arena.allocSentinel(p.child, value.len, s)
                else
                    try arena.alloc(p.child, value.len);
                for (out, value) |*dst, src| dst.* = (if (comptime isErrorSet(p.child)) src else try clone(p.child, arena, src));
                return out;
            },
            else => @compileError("napi: '" ++ @typeName(T) ++ "' cannot be sent to a thread-safe function"),
        },
        .optional => |o| {
            if (comptime isErrorSet(o.child)) return @as(T, value);
            return if (value) |v| try clone(o.child, arena, v) else null;
        },
        .array => |a| {
            var out: T = undefined;
            for (&out, value) |*dst, src| dst.* = (if (comptime isErrorSet(a.child)) src else try clone(a.child, arena, src));
            return out;
        },
        .@"struct" => |s| {
            // A handle made on the JS thread for exactly this: moved as is.
            if (comptime convert.hasHook(T, "napi_sendable")) return value;
            // Plain data with conversion hooks (`napi.Bytes`): copied field
            // by field.
            if (comptime convert.hasHook(T, "toNapi") and !convert.hasHook(T, "napi_plain_data")) {
                @compileError("napi: '" ++ @typeName(T) ++ "' cannot be sent to a thread-safe function; send plain data instead");
            }
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, F| {
                @field(out, name) = if (comptime isErrorSet(F)) @field(value, name) else try clone(F, arena, @field(value, name));
            }
            return out;
        },
        .@"union" => |u| {
            if (u.tag_type == null) @compileError("napi: untagged union '" ++ @typeName(T) ++ "' cannot be cloned");
            switch (value) {
                inline else => |payload, tag| return @unionInit(T, @tagName(tag), (if (comptime isErrorSet(@TypeOf(payload))) payload else try clone(@TypeOf(payload), arena, payload))),
            }
        },
        else => return value,
    }
}

fn isErrorSet(comptime T: type) bool {
    return @typeInfo(T) == .error_set;
}

test clone {
    const Message = struct {
        id: u32,
        text: []const u8,
        tags: []const []const u8,
        extra: ?[:0]const u8,
        kind: union(enum) { ok, failed: []const u8 },
    };
    var arena: ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    var text = "hello".*;
    const tags = [_][]const u8{ "a", "b" };
    const original: struct { Message, f64 } = .{
        .{ .id = 7, .text = &text, .tags = &tags, .extra = "x", .kind = .{ .failed = &text } },
        1.5,
    };
    const copy = try clone(@TypeOf(original), arena.allocator(), original);
    text[0] = 'J';

    try std.testing.expectEqual(7, copy[0].id);
    try std.testing.expectEqualStrings("hello", copy[0].text);
    try std.testing.expectEqualStrings("b", copy[0].tags[1]);
    try std.testing.expect(copy[0].tags.ptr != original[0].tags.ptr);
    try std.testing.expectEqualStrings("x", copy[0].extra.?);
    try std.testing.expectEqualStrings("hello", copy[0].kind.failed);
    try std.testing.expectEqual(1.5, copy[1]);
}
