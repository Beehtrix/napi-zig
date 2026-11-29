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

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("c.zig");
const config = @import("config.zig");
const convert = @import("convert.zig");
const Env = @import("env.zig").Env;
const Error = @import("env.zig").Error;

pub fn isAsync(comptime T: type) bool {
    return convert.hasHook(T, "napi_async_result");
}

/// Type-erased part of a queued task.
pub const Task = struct {
    vtable: *const VTable,
    arena: ?*ArenaAllocator = null,
    deferred: c.napi_deferred = null,
    work: c.napi_async_work = null,

    pub const VTable = struct {
        /// Worker thread: run the user function and store its result.
        execute: *const fn (task: *Task) void,
        /// JS thread: convert the stored result. An error result becomes
        /// `.rejected`; a conversion failure is returned as an error.
        settle: *const fn (task: *Task, env: Env) Error!Settlement,
        destroy: *const fn (task: *Task) void,
    };

    pub const Settlement = union(enum) { resolved: c.napi_value, rejected: c.napi_value };

    fn deinit(task: *Task, env: Env) void {
        if (task.work != null) _ = c.napi_delete_async_work(env.raw, task.work);
        const arena = task.arena;
        task.vtable.destroy(task);
        if (arena) |a| {
            a.deinit();
            config.allocator.destroy(a);
        }
    }

    fn executeCallback(_: c.napi_env, data: ?*anyopaque) callconv(.c) void {
        const task: *Task = @ptrCast(@alignCast(data.?));
        task.vtable.execute(task);
    }

    fn completeCallback(raw_env: c.napi_env, status: c.napi_status, data: ?*anyopaque) callconv(.c) void {
        const env: Env = .{ .raw = raw_env };
        const task: *Task = @ptrCast(@alignCast(data.?));
        defer task.deinit(env);

        const settlement: Task.Settlement = if (status != .ok)
            .{ .rejected = env.createZigError(error.AsyncWorkCancelled) catch return }
        else
            task.vtable.settle(task, env) catch |err| .{
                .rejected = env.takeException() orelse (env.createZigError(err) catch return),
            };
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
            const name = try env.createString("napi-zig:async");
            try env.check(c.napi_create_async_work(env.raw, null, name, &Task.executeCallback, &Task.completeCallback, task, &task.work));
            try env.check(c.napi_queue_async_work(env.raw, task.work));
            return promise;
        }

        fn Job(comptime func: anytype, comptime Args: type) type {
            const fn_info = @typeInfo(@TypeOf(func)).@"fn";
            const wants_allocator = fn_info.param_types.len > 0 and fn_info.param_types[0] == Allocator;

            return struct {
                task: Task,
                args: Args,
                result: anyerror!T,

                const J = @This();
                const vtable: Task.VTable = .{ .execute = &execute, .settle = &settle, .destroy = &destroy };

                fn execute(task: *Task) void {
                    const job: *J = @alignCast(@fieldParentPtr("task", task));
                    job.result = if (wants_allocator)
                        @call(.auto, func, .{task.arena.?.allocator()} ++ job.args)
                    else
                        @call(.auto, func, job.args);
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
