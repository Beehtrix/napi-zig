//! The thread pool behind `Async` on threaded WebAssembly.
//!
//! emnapi's own pool is a C library on pthreads, which Zig's wasi-libc does
//! not provide, so this is a small pool on `std.Thread` and wasm atomics:
//! a FIFO queue behind a spin lock, and workers that sleep on a futex word
//! (`memory.atomic.wait32`) while the queue is empty.
//!
//! Workers are started on demand, up to `size`, and then live for the rest
//! of the program: they are never joined or detached (a detached wasi
//! thread frees its own stack while still running).
//!
//! The size comes from the addon's root file:
//!
//!     pub const napi_wasm_pool_size: usize = 8;   // default 4

const std = @import("std");
const builtin = @import("builtin");
const config = @import("../core/config.zig");

/// The maximum number of worker threads.
pub const size: usize = config.wasm_pool_size;

/// Embed one of these in whatever should run on the pool.
pub const Node = struct {
    run: *const fn (node: *Node) void,
    next: ?*Node = null,
};

var locked = std.atomic.Value(bool).init(false);
var head: ?*Node = null;
var tail: ?*Node = null;
var workers: usize = 0;
var idle: usize = 0;
/// Jobs in the queue that no worker has taken yet.
var queued: usize = 0;
/// Bumped on every submit; idle workers sleep on it.
var wakeups = std.atomic.Value(u32).init(0);

fn lock() void {
    while (locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

fn unlock() void {
    locked.store(false, .release);
}

pub const SubmitError = error{ OutOfMemory, SystemResources, Unexpected, ThreadQuotaExceeded, LockedMemoryLimitExceeded };

/// Queues `node`. Fails only if no worker exists and none can be started.
pub fn submit(node: *Node) SubmitError!void {
    node.next = null;
    lock();
    if (tail) |t| t.next = node else head = node;
    tail = node;
    queued += 1;
    // Start another worker when the idle ones cannot take every queued job.
    // An idle worker that was woken but has not run yet still counts as
    // idle, so comparing against `idle == 0` alone would leave the pool one
    // worker short whenever jobs are submitted faster than workers wake.
    const start_worker = queued > idle and workers < size;
    if (start_worker) workers += 1;
    unlock();

    if (start_worker) {
        if (std.Thread.spawn(.{ .allocator = config.allocator }, workerMain, .{})) |_| {
            // The handle is dropped on purpose: workers never exit.
        } else |err| {
            lock();
            workers -= 1;
            const stranded = workers == 0 and remove(node);
            unlock();
            // With other workers alive the job simply waits its turn.
            if (stranded) return err;
        }
    }
    _ = wakeups.fetchAdd(1, .release);
    notify(&wakeups.raw, 1);
}

/// Takes a job that has not started yet out of the queue. Returns false if
/// a worker already has it (or it was never queued).
pub fn cancel(node: *Node) bool {
    lock();
    defer unlock();
    return remove(node);
}

/// Caller holds the lock.
fn remove(node: *Node) bool {
    var previous: ?*Node = null;
    var current = head;
    while (current) |candidate| : ({
        previous = candidate;
        current = candidate.next;
    }) {
        if (candidate != node) continue;
        if (previous) |p| p.next = candidate.next else head = candidate.next;
        if (tail == candidate) tail = previous;
        candidate.next = null;
        queued -= 1;
        return true;
    }
    return false;
}

fn workerMain() void {
    while (true) {
        // Read the wake-up counter before looking at the queue: a submit
        // that slips in between changes it and the wait returns at once.
        const seen = wakeups.load(.acquire);
        lock();
        const job = head;
        if (job) |node| {
            head = node.next;
            if (head == null) tail = null;
            queued -= 1;
        } else {
            idle += 1;
        }
        unlock();

        if (job) |node| {
            node.next = null;
            node.run(node);
        } else {
            wait(&wakeups.raw, seen);
            lock();
            idle -= 1;
            unlock();
        }
    }
}

/// Sleeps while `ptr.* == expected`.
fn wait(ptr: *const u32, expected: u32) void {
    _ = asm volatile (
        \\local.get %[ptr]
        \\local.get %[expected]
        \\i64.const -1
        \\memory.atomic.wait32 0
        \\local.set %[ret]
        : [ret] "=r" (-> u32),
        : [ptr] "r" (ptr),
          [expected] "r" (expected),
    );
}

fn notify(ptr: *const u32, count: u32) void {
    _ = asm volatile (
        \\local.get %[ptr]
        \\local.get %[count]
        \\memory.atomic.notify 0
        \\local.set %[ret]
        : [ret] "=r" (-> u32),
        : [ptr] "r" (ptr),
          [count] "r" (count),
    );
}
