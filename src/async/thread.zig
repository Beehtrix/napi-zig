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
