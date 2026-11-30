//! `Async(T)`: run Zig code on the libuv thread pool and hand the result to
//! JS as a `Promise<T>`.
//!
//!     fn fibWork(n: u32) u64 { ... }                 // runs on a worker thread
//!
//!     pub fn fib(n: u32) napi.Async(u64) {           // runs on the JS thread
//!         return .spawn(fibWork, .{n});
//!     }
//!
//! The work function may return `T` or `!T` (an error rejects the promise)
//! and may take a leading `std.mem.Allocator` parameter. That allocator is
//! the call's arena: it also owns the decoded JS arguments (strings, slices)
//! and lives until the promise settles, so arguments can be passed straight
//! through and results can be allocated from it.
//!
//! The work function must not touch JS values: no `Env`, `Value`, `Function`.
//!
//! ## Cancellation
//!
//!     fn searchWork(token: napi.CancelToken, haystack: []const u8) !usize {
//!         for (haystack, 0..) |byte, i| {
//!             if (i % 4096 == 0 and token.isCancelled()) return error.Cancelled;
//!             ...
//!         }
//!     }
//!
//!     pub fn search(haystack: []const u8, signal: ?napi.AbortSignal) napi.Async(usize) {
//!         return napi.Async(usize).spawn(searchWork, .{haystack}).cancelOn(signal);
//!     }
//!
//! When the signal aborts, the promise rejects with `signal.reason`. A task
//! still waiting in the queue never runs; a running one can poll its
//! `CancelToken` (a leading parameter, like the allocator) to stop early.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const wasm_pool = @import("wasm_pool.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;

/// A JS `AbortSignal` (`AbortController.signal`, `AbortSignal.timeout(ms)`).
pub const AbortSignal = struct {
    env: Env,
    raw: c.napi_value,

    pub const napi_ts = .{ .literal = "AbortSignal" };

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!AbortSignal {
        const signal: Value = .{ .env = env, .raw = raw };
        if (try env.typeOf(raw) == .object and
            try (try signal.get("aborted")).typeOf() == .boolean and
            try (try signal.get("addEventListener")).typeOf() == .function)
        {
            return .{ .env = env, .raw = raw };
        }
        return env.throw(.type_error, "expected an AbortSignal", .{});
    }

    pub fn toNapi(self: AbortSignal, _: Env) Error!c.napi_value {
        return self.raw;
    }

    pub fn isAborted(self: AbortSignal) Error!bool {
        const signal: Value = .{ .env = self.env, .raw = self.raw };
        return (try signal.get("aborted")).as(bool, undefined);
    }
};

/// Lets a work function running on a worker thread see that its task was
/// cancelled. Declare it as a leading parameter of the work function.
pub const CancelToken = struct {
    flag: *const std.atomic.Value(bool),

    pub fn isCancelled(self: CancelToken) bool {
        return self.flag.load(.acquire);
    }
};

pub fn isAsync(comptime T: type) bool {
    return convert.hasHook(T, "napi_async_result");
}

/// Type-erased part of a queued task.
pub const Task = struct {
    vtable: *const VTable,
    arena: ?*ArenaAllocator = null,
    deferred: c.napi_deferred = null,
    work: c.napi_async_work = null,
    cancelled: std.atomic.Value(bool) = .init(false),
    /// Only valid between `cancelOn` and `start` (the same native call).
    pending_signal: c.napi_value = null,
    signal_ref: c.napi_ref = null,
    listener_ref: c.napi_ref = null,
    /// Threaded WebAssembly only: how the task's thread reports back.
    wasm_notify: c.napi_threadsafe_function = null,
    /// Set by `startNative`: native code receives the outcome instead of a
    /// promise (internal; see `step.zig`).
    native_done: ?*const fn (context: *anyopaque, env: Env, settlement: Settlement) void = null,
    native_context: *anyopaque = undefined,
    pool_node: wasm_pool.Node = .{ .run = undefined },

    pub const VTable = struct {
        /// Worker thread: run the user function and store its result.
        execute: *const fn (task: *Task) void,
        /// JS thread: convert the stored result. An error result becomes
        /// `.rejected`; a conversion failure is returned as an error.
        settle: *const fn (task: *Task, env: Env) Error!Settlement,
        destroy: *const fn (task: *Task) void,
    };

    pub const Settlement = union(enum) { resolved: c.napi_value, rejected: c.napi_value };

    /// `signal.addEventListener('abort', listener)`: the listener cancels
    /// the task; it is removed again when the task completes.
    fn listen(task: *Task, env: Env, signal: c.napi_value) Error!void {
        var listener: c.napi_value = null;
        try env.check(c.napi_create_function(env.raw, "abort", 5, &abortCallback, task, &listener));
        const target: Value = .{ .env = env, .raw = signal };
        _ = try (try target.get("addEventListener")).call(target, .{ @as([]const u8, "abort"), Value{ .env = env, .raw = listener } });
        try env.check(c.napi_create_reference(env.raw, signal, 1, &task.signal_ref));
        try env.check(c.napi_create_reference(env.raw, listener, 1, &task.listener_ref));
    }

    fn unlisten(task: *Task, env: Env) void {
        defer {
            if (task.signal_ref != null) _ = c.napi_delete_reference(env.raw, task.signal_ref);
            if (task.listener_ref != null) _ = c.napi_delete_reference(env.raw, task.listener_ref);
            task.signal_ref = null;
            task.listener_ref = null;
        }
        if (task.signal_ref == null or task.listener_ref == null) return;
        var signal: c.napi_value = null;
        var listener: c.napi_value = null;
        if (c.napi_get_reference_value(env.raw, task.signal_ref, &signal) != .ok) return;
        if (c.napi_get_reference_value(env.raw, task.listener_ref, &listener) != .ok) return;
        const target: Value = .{ .env = env, .raw = signal };
        const remove = target.get("removeEventListener") catch return;
        _ = remove.call(target, .{ @as([]const u8, "abort"), Value{ .env = env, .raw = listener } }) catch {};
    }

    fn abortCallback(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
        var data: ?*anyopaque = null;
        if (c.napi_get_cb_info(raw_env, info, null, null, null, &data) != .ok) return null;
        const task: *Task = @ptrCast(@alignCast(data.?));
        task.cancelled.store(true, .release);
        // Succeeds only while the work is still queued; a running work
        // function finds out through its CancelToken.
        if (task.work != null) _ = c.napi_cancel_async_work(raw_env, task.work);
        if (config.wasm_threads and wasm_pool.cancel(&task.pool_node)) {
            // Still queued: no pool thread will ever see it, so settle it
            // here (this is the JS thread).
            const notify = task.wasm_notify;
            completeCallback(raw_env, .ok, task);
            _ = c.napi_release_threadsafe_function(notify, .release);
        }
        return null;
    }

    /// What a cancelled task rejects with: `signal.reason`.
    fn abortReason(task: *Task, env: Env) Error!c.napi_value {
        if (task.signal_ref != null) {
            var signal: c.napi_value = null;
            try env.check(c.napi_get_reference_value(env.raw, task.signal_ref, &signal));
            const reason = try (Value{ .env = env, .raw = signal }).get("reason");
            if (try reason.typeOf() != .undefined) return reason.raw;
        }
        return env.createZigError(error.Aborted);
    }

    fn deinit(task: *Task, env: Env) void {
        task.unlisten(env);
        if (task.work != null) _ = c.napi_delete_async_work(env.raw, task.work);
        const arena = task.arena;
        task.vtable.destroy(task);
        if (arena) |a| {
            a.deinit();
            config.allocator.destroy(a);
        }
    }

    // --- threaded WebAssembly ----------------------------------------------
    // emnapi's thread pool lives in a C library that needs a libc with
    // pthreads, which Zig's wasi-libc does not have. There tasks run on
    // napi-zig's own pool (wasm_pool.zig) and report back through a
    // thread-safe function - the one emnapi primitive that crosses threads
    // without C.

    fn startOnWasmPool(task: *Task, env: Env) Error!void {
        const name = try env.createString("napi-zig:async");
        try env.check(c.napi_create_threadsafe_function(env.raw, null, null, name, 0, 1, null, null, task, &wasmComplete, &task.wasm_notify));
        task.pool_node = .{ .run = &wasmRun };
        wasm_pool.submit(&task.pool_node) catch {
            _ = c.napi_release_threadsafe_function(task.wasm_notify, .abort);
            task.wasm_notify = null;
            return env.throw(.@"error", "could not start a thread for the async task", .{});
        };
    }

    /// On a pool thread.
    fn wasmRun(node: *wasm_pool.Node) void {
        const task: *Task = @alignCast(@fieldParentPtr("pool_node", node));
        if (!task.cancelled.load(.acquire)) task.vtable.execute(task);
        _ = c.napi_call_threadsafe_function(task.wasm_notify, null, .blocking);
    }

    /// On the JS thread, after the pool thread is done with the task.
    fn wasmComplete(raw_env: c.napi_env, _: c.napi_value, context: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const task: *Task = @ptrCast(@alignCast(context.?));
        const notify = task.wasm_notify;
        // (raw_env is null if the env is going away: nothing to settle then.)
        if (raw_env != null) completeCallback(raw_env, .ok, task);
        _ = c.napi_release_threadsafe_function(notify, .release);
    }

    fn executeCallback(_: c.napi_env, data: ?*anyopaque) callconv(.c) void {
        const task: *Task = @ptrCast(@alignCast(data.?));
        task.vtable.execute(task);
    }

    fn completeCallback(raw_env: c.napi_env, status: c.napi_status, data: ?*anyopaque) callconv(.c) void {
        const env: Env = .{ .raw = raw_env };
        const task: *Task = @ptrCast(@alignCast(data.?));
        defer task.deinit(env);

        // (A null rejection: not even the error object could be created.)
        const settlement: Task.Settlement = if (task.cancelled.load(.acquire))
            .{ .rejected = task.abortReason(env) catch null }
        else if (status != .ok)
            .{ .rejected = env.createZigError(error.AsyncWorkCancelled) catch null }
        else
            task.vtable.settle(task, env) catch |err| .{
                .rejected = env.takeException() orelse (env.createZigError(err) catch null),
            };
        if (task.native_done) |done| return done(task.native_context, env, settlement);
        if (settlement == .rejected and settlement.rejected == null) return;
        _ = switch (settlement) {
            .resolved => |v| c.napi_resolve_deferred(raw_env, task.deferred, v),
            .rejected => |v| c.napi_reject_deferred(raw_env, task.deferred, v),
        };
    }
};

pub fn Async(comptime T: type) type {
    return struct {
        task: ?*Task,

        const Self = @This();
        pub const napi_async_result = T;
        pub const napi_ts = .{ .promise = T };

        /// Schedules `func(args...)` on the thread pool. Call it from an
        /// exported function and return the result.
        pub fn spawn(comptime func: anytype, args: anytype) Self {
            const J = Job(func, @TypeOf(args));
            const job = config.allocator.create(J) catch return .{ .task = null };
            job.* = .{ .task = .{ .vtable = &J.vtable }, .args = args, .result = undefined };
            return .{ .task = &job.task };
        }

        /// Ties the task to an `AbortSignal`: aborting rejects the promise
        /// with `signal.reason`. `null` (no signal given) is a no-op.
        pub fn cancelOn(self: Self, signal: ?AbortSignal) Self {
            if (self.task) |task| {
                if (signal) |s| task.pending_signal = s.raw;
            }
            return self;
        }

        /// Queues the task and returns its promise. Takes ownership of `arena`.
        pub fn start(self: Self, env: Env, arena: *ArenaAllocator) Error!c.napi_value {
            const task = self.task orelse {
                arena.deinit();
                config.allocator.destroy(arena);
                return error.OutOfMemory;
            };
            task.arena = arena;
            errdefer task.deinit(env);

            var promise: c.napi_value = null;
            try env.check(c.napi_create_promise(env.raw, &task.deferred, &promise));
            if (task.pending_signal) |signal| {
                const aborted = try (AbortSignal{ .env = env, .raw = signal }).isAborted();
                if (aborted) {
                    // Already aborted: never run the work.
                    var reason: c.napi_value = null;
                    try env.check(c.napi_get_named_property(env.raw, signal, "reason", &reason));
                    try env.check(c.napi_reject_deferred(env.raw, task.deferred, reason));
                    task.deinit(env);
                    return promise;
                }
            }
            const name = try env.createString("napi-zig:async");
            if (config.wasm_threads) {
                try task.startOnWasmPool(env);
                if (task.pending_signal) |signal| try task.listen(env, signal);
                return promise;
            }
            try env.check(c.napi_create_async_work(env.raw, null, name, &Task.executeCallback, &Task.completeCallback, task, &task.work));
            if (task.pending_signal) |signal| try task.listen(env, signal);
            try env.check(c.napi_queue_async_work(env.raw, task.work));
            return promise;
        }

        /// Like `start`, but instead of a promise `done(context, env,
        /// settlement)` receives the outcome on the JS thread (with the
        /// result already converted, before the arena is freed). Takes
        /// ownership of `arena`. If this fails, nothing was queued and
        /// `done` is never called; otherwise it is called exactly once.
        /// Internal: the building block of `step.zig`.
        pub fn startNative(
            self: Self,
            env: Env,
            arena: *ArenaAllocator,
            context: *anyopaque,
            done: *const fn (context: *anyopaque, env: Env, settlement: Task.Settlement) void,
        ) Error!void {
            const task = self.task orelse {
                arena.deinit();
                config.allocator.destroy(arena);
                return error.OutOfMemory;
            };
            task.arena = arena;
            task.native_done = done;
            task.native_context = context;
            errdefer task.deinit(env);
            if (config.wasm_threads) return task.startOnWasmPool(env);
            const name = try env.createString("napi-zig:async");
            try env.check(c.napi_create_async_work(env.raw, null, name, &Task.executeCallback, &Task.completeCallback, task, &task.work));
            try env.check(c.napi_queue_async_work(env.raw, task.work));
        }

        fn Job(comptime func: anytype, comptime Args: type) type {
            const FnArgs = std.meta.ArgsTuple(@TypeOf(func));

            return struct {
                task: Task,
                args: Args,
                result: anyerror!T,

                const J = @This();
                const vtable: Task.VTable = .{ .execute = &execute, .settle = &settle, .destroy = &destroy };

                fn execute(task: *Task) void {
                    const job: *J = @alignCast(@fieldParentPtr("task", task));
                    // Leading Allocator / CancelToken parameters are
                    // injected; the rest come from `spawn`'s tuple.
                    var call_args: FnArgs = undefined;
                    comptime var user_index: usize = 0;
                    inline for (0..call_args.len) |i| {
                        const P = @TypeOf(call_args[i]);
                        if (P == Allocator) {
                            call_args[i] = task.arena.?.allocator();
                        } else if (P == CancelToken) {
                            call_args[i] = .{ .flag = &task.cancelled };
                        } else {
                            call_args[i] = job.args[user_index];
                            user_index += 1;
                        }
                    }
                    job.result = @call(.auto, func, call_args);
                }

                fn settle(task: *Task, env: Env) Error!Task.Settlement {
                    const job: *J = @alignCast(@fieldParentPtr("task", task));
                    if (job.result) |value| {
                        return .{ .resolved = try convert.toJs(env, value) };
                    } else |err| {
                        return .{ .rejected = try env.createZigError(err) };
                    }
                }

                fn destroy(task: *Task) void {
                    const job: *J = @alignCast(@fieldParentPtr("task", task));
                    config.allocator.destroy(job);
                }
            };
        }
    };
}
