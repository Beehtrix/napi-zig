//! Threads on WebAssembly: built for wasm32-wasi with the `atomics` and
//! `bulk_memory` features, `std.Thread`, `napi.Async` and
//! `napi.ThreadsafeFunction` work as they do natively.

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

comptime {
    napi.module(@This());
}
