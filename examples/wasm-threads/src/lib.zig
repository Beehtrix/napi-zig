//! Threads on WebAssembly: built for wasm32-wasi with the `atomics` and
//! `bulk_memory` features, `std.Thread`, `napi.Async`,
//! `napi.ThreadsafeFunction` and the streams work as they do natively.

const std = @import("std");
const napi = @import("napi");

pub fn sum(a: i32, b: i32) i32 {
    return a + b;
}

pub fn greet(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "Hello, {s}!", .{name});
}

// --- Async: a bounded thread pool ----------------------------------------------

/// `Async` tasks run on at most this many threads; the rest wait in a queue.
/// (The default is 4.)
pub const napi_wasm_pool_size: usize = 2;

var running = std.atomic.Value(u32).init(0);
var peak = std.atomic.Value(u32).init(0);

fn trackedWork(token: napi.CancelToken, iterations: u64) !u64 {
    const now = running.fetchAdd(1, .acq_rel) + 1;
    _ = peak.fetchMax(now, .acq_rel);
    defer _ = running.fetchSub(1, .acq_rel);
    return spinWork(token, iterations);
}

/// Like `spin`, but records how many of these ran at the same time.
pub fn trackedSpin(iterations: u64, signal: ?napi.AbortSignal) napi.Async(u64) {
    return napi.Async(u64).spawn(trackedWork, .{iterations}).cancelOn(signal);
}

/// How many `trackedSpin` tasks are running right now.
pub fn runningCount() u32 {
    return running.load(.acquire);
}

/// The highest number of `trackedSpin` tasks that were running at once.
pub fn peakConcurrency() u32 {
    return peak.load(.acquire);
}

fn fibWork(n: u32) u64 {
    return if (n < 2) n else fibWork(n - 1) + fibWork(n - 2);
}

/// Runs off the main thread and resolves a promise.
pub fn fibAsync(n: u32) napi.Async(u64) {
    return .spawn(fibWork, .{n});
}

fn shoutWork(alloc: std.mem.Allocator, text: []const u8, times: u32) ![]const u8 {
    if (times == 0) return error.NothingToShout;
    const upper = try std.ascii.allocUpperString(alloc, text);
    var out: std.ArrayList(u8) = .empty;
    for (0..times) |_| try out.appendSlice(alloc, upper);
    return out.items;
}

pub fn shoutAsync(text: []const u8, times: u32) napi.Async([]const u8) {
    return .spawn(shoutWork, .{ text, times });
}

fn spinWork(token: napi.CancelToken, iterations: u64) !u64 {
    var i: u64 = 0;
    while (i < iterations) : (i += 1) {
        if (i % 1024 == 0 and token.isCancelled()) return error.Cancelled;
        std.atomic.spinLoopHint();
    }
    return i;
}

pub fn spin(iterations: u64, signal: ?napi.AbortSignal) napi.Async(u64) {
    return napi.Async(u64).spawn(spinWork, .{iterations}).cancelOn(signal);
}

// --- ThreadsafeFunction from std.Thread ----------------------------------------

const Progress = napi.ThreadsafeFunction(fn (u32, []const u8) void);

fn countdownThread(from: u32, progress: Progress) void {
    defer progress.release();
    var buf: [32]u8 = undefined;
    var i = from;
    while (i > 0) : (i -= 1) {
        const label = std.fmt.bufPrint(&buf, "tick {d}", .{i}) catch unreachable;
        progress.callBlocking(.{ i, label }) catch return;
    }
    progress.callBlocking(.{ 0, "done" }) catch return;
}

/// Calls `progress` from a background thread, `from` + 1 times.
pub fn countdown(from: u32, progress: Progress) !void {
    errdefer progress.release();
    // Like spawn + detach, but also safe on WebAssembly.
    try napi.spawnDetached(countdownThread, .{ from, progress });
}

// --- streams ---------------------------------------------------------------------

/// Upper-cases text as it streams through; each step runs on the pool.
const Upper = struct {
    pending: ?[]u8 = null,

    pub fn write(self: *Upper, chunk: napi.Bytes) !void {
        self.pending = try std.ascii.allocUpperString(napi.allocator, chunk.data);
    }

    pub fn next(self: *Upper, alloc: std.mem.Allocator) !?napi.Bytes {
        const out = self.pending orelse return null;
        defer napi.allocator.free(out);
        self.pending = null;
        return .{ .data = try alloc.dupe(u8, out) };
    }

    pub fn deinit(self: *Upper) void {
        if (self.pending) |p| napi.allocator.free(p);
    }
};

/// A transform stream: `readable.pipeThrough(upperStream())`.
pub fn upperStream() napi.Duplex(Upper) {
    return .{ .state = .{} };
}

// --- ThreadsafeFunction from the pool -------------------------------------------

/// Distinct threads that ran a pooled countdown.
var pooled_threads: [64]std.atomic.Value(u32) = @splat(.init(0));
var pooled_thread_count = std.atomic.Value(u32).init(0);

fn notePooledThread() void {
    const id: u32 = @truncate(std.Thread.getCurrentId());
    const known = pooled_thread_count.load(.acquire);
    for (pooled_threads[0..@min(known, pooled_threads.len)]) |*slot| {
        if (slot.load(.acquire) == id +% 1) return;
    }
    const index = pooled_thread_count.fetchAdd(1, .acq_rel);
    if (index < pooled_threads.len) pooled_threads[index].store(id +% 1, .release);
}

fn pooledCountdown(from: u32, progress: Progress) void {
    notePooledThread();
    countdownThread(from, progress);
}

/// `countdown`, but run as a job on the Async pool: no thread (on wasm: no
/// Web Worker) is created for it.
pub fn countdownPooled(env: napi.Env, from: u32, progress: Progress) !void {
    errdefer progress.release();
    try napi.spawnOnPool(env, pooledCountdown, .{ from, progress });
}

/// How many different threads have run pooled countdowns (at most the
/// pool size).
pub fn pooledThreadCount() u32 {
    return pooled_thread_count.load(.acquire);
}

comptime {
    napi.module(@This());
}
