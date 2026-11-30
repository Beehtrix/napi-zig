//! `spawnDetached`: fire-and-forget threads that work on every target.
//!
//! On native targets this is `std.Thread.spawn` followed by `detach`.
//!
//! On threaded WebAssembly a thread must not be detached: a detached wasi
//! thread frees its own stack while still running, on its creator's stack.
//! There, finished threads are joined lazily instead - each call first reaps
//! the threads that have completed since the last one (a join that never
//! waits longer than the last few instructions of the thread).

const std = @import("std");
const config = @import("../core/config.zig");
const work = @import("work.zig");
const Waker = @import("waker.zig").Waker;
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

/// Starts `func(args...)` on a new thread that nobody will join.
pub fn spawnDetached(comptime func: anytype, args: anytype) std.Thread.SpawnError!void {
    if (!config.wasm_threads) {
        const thread = try std.Thread.spawn(.{}, func, args);
        thread.detach();
        return;
    }
    reap();

    const Args = @TypeOf(args);
    const Runner = struct {
        fn run(node: *Node, runner_args: Args) void {
            // std records the thread id after `spawn` returns in the
            // creator; finishing before that would leave `join` waiting
            // for an id that is never cleared. So start only once it has.
            while (!node.spawned.load(.acquire)) std.atomic.spinLoopHint();
            const result = @call(.auto, func, runner_args);
            // (Errors have nowhere to go from a detached thread.)
            if (@typeInfo(@TypeOf(result)) == .error_union) result catch {};
            node.done.store(true, .release);
        }
    };

    const node = config.allocator.create(Node) catch return error.OutOfMemory;
    node.* = .{ .thread = undefined };
    node.thread = std.Thread.spawn(.{ .allocator = config.allocator }, Runner.run, .{ node, args }) catch |err| {
        config.allocator.destroy(node);
        return err;
    };
    {
        lock();
        defer unlock();
        node.next = running;
        running = node;
    }
    node.spawned.store(true, .release);
}

const Node = struct {
    thread: std.Thread,
    spawned: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    next: ?*Node = null,
};

var running: ?*Node = null;
var locked = std.atomic.Value(bool).init(false);

fn lock() void {
    while (locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

fn unlock() void {
    locked.store(false, .release);
}

/// Joins every thread that has finished its function.
fn reap() void {
    var finished: ?*Node = null;
    {
        lock();
        defer unlock();
        var link: *?*Node = &running;
        while (link.*) |node| {
            if (node.done.load(.acquire)) {
                link.* = node.next;
                node.next = finished;
                finished = node;
            } else {
                link = &node.next;
            }
        }
    }
    while (finished) |node| {
        finished = node.next;
        node.thread.join();
        config.allocator.destroy(node);
    }
}

/// Runs `func(args...)` on the thread pool that `Async` uses - libuv's
/// natively, napi-zig's own on threaded WebAssembly - and forgets about it:
/// errors it returns are dropped. Call it on the JS thread (it takes the
/// `napi.Env` of the current call).
///
/// This is the cheap way to run a short background job that reports back
/// through a `ThreadsafeFunction`: no thread is created for it, which
/// matters most on WebAssembly, where every thread is a Web Worker (slow
/// to start, and a browser page has only so many). Jobs that live long or
/// wait for JS - an event loop, a watcher - would hold a pool thread the
/// whole time; give those `spawnDetached`. (1.3)
///
/// A job that has to wait can instead take a `napi.Waker` and return
/// `napi.Poll(void)` (or `!napi.Poll(void)`), like the work function of a
/// `napi.Async` task: `.pending` frees the pool thread, and the job runs
/// again after `waker.wake()`. A parked job keeps the process alive
/// until it finishes. (1.8)
pub fn spawnOnPool(env: Env, comptime func: anytype, args: anytype) Error!void {
    const Args = @TypeOf(args);
    const takes_waker = comptime for (@typeInfo(@TypeOf(func)).@"fn".param_types) |P| {
        if (P == Waker) break true;
    } else false;
    if (takes_waker) {
        // The task machinery runs it as is: injected waker, re-runs.
        const Polled = struct {
            fn done(_: *anyopaque, _: Env, _: work.Task.Settlement) void {}
            var no_context: u8 = 0;
        };
        const arena = try config.allocator.create(std.heap.ArenaAllocator);
        arena.* = .init(config.allocator);
        return work.Async(void).spawn(func, args).startNative(env, arena, &Polled.no_context, &Polled.done);
    }
    const Job = struct {
        fn run(job_args: Args) void {
            const result = @call(.auto, func, job_args);
            if (@typeInfo(@TypeOf(result)) == .error_union) result catch {};
        }

        fn done(_: *anyopaque, _: Env, _: work.Task.Settlement) void {}

        var no_context: u8 = 0;
    };
    const arena = try config.allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(config.allocator);
    try work.Async(void).spawn(Job.run, .{args}).startNative(env, arena, &Job.no_context, &Job.done);
}
