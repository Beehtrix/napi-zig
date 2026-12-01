//! `Poll(T)` and `Waker`: stream steps (and `Async` tasks) that wait
//! without holding a thread.
//!
//! A step of a concurrent `napi.Duplex` (`next`, `write`, `close`), of a
//! `napi.Sink` (`write`, `close`) or of a `napi.AsyncIterator` (`next`) -
//! and, from 1.7, the work function of a `napi.Async` task (see
//! `work.zig`) - that has nothing to do yet can return `.pending` instead
//! of blocking its pool thread,
//! after arranging for `waker.wake()` to be called - from any thread - once
//! it may be able to make progress. The engine then runs the step again.
//!
//!     pub fn next(self: *Socket, alloc: Allocator, waker: napi.Waker) !napi.Poll(?[]u8) {
//!         self.mutex.lock(); defer self.mutex.unlock();
//!         if (self.received.items.len == 0 and !self.closed) {
//!             self.reader = waker;           // the receiving thread calls reader.wake()
//!             return .pending;
//!         }
//!         return .{ .ready = try self.takeMessage(alloc) };  // null: the end
//!     }
//!
//! How a wake reaches the step: `wake` bumps a counter (the epoch) and, if
//! a step of the stream is parked, posts the stream once to the JS thread
//! through one thread-safe function per env. A step records the epoch when
//! it starts; if the epoch has moved by the time it returns `.pending`, it
//! runs again at once, so a wake that races with the step is never lost.
//! Spurious wakes are harmless (the step returns `.pending` again).

const std = @import("std");
const c = @import("napi-sys");
const env_mod = @import("../core/env.zig");
const Env = env_mod.Env;
const Error = env_mod.Error;
const InstanceData = env_mod.InstanceData;

/// What a step that may wait returns: `.ready` with what the blocking form
/// would have returned, or `.pending` to be run again after a wake.
/// (1.5; stable from 1.6 in a concurrent duplex, from 1.7 in
/// `AsyncIterator` and `Sink` and for `close`; experimental for `Async`)
pub fn Poll(comptime T: type) type {
    return union(enum) {
        ready: T,
        pending,

        /// Marks the type for the stream engine.
        pub const napi_poll = T;
    };
}

/// Whether `T` is a `Poll(...)`.
pub fn isPoll(comptime T: type) bool {
    return @typeInfo(T) == .@"union" and @hasDecl(T, "napi_poll") and T == Poll(T.napi_poll);
}

/// Wakes the steps of one stream (or async iterator) that returned
/// `.pending`. Received as a parameter by `next` / `write` / `close` (after
/// the allocator, if any); the same value every time for a given stream,
/// so it can be stored once. Callable from any thread, any number of
/// times, cheap when nothing waits - until the value's `deinit` returns
/// (that is when the stream's memory goes). An `Async` task's waker stays
/// callable even after the task has settled (a late wake is ignored).
/// (1.5; stable from 1.6)
pub const Waker = struct {
    hub: *Hub,

    pub fn wake(self: Waker) void {
        self.hub.wake();
    }
};

/// The wake state of one stream (internal; embedded in the stream's box).
pub const Hub = struct {
    tsfn: c.napi_threadsafe_function,
    instance: *InstanceData,
    /// The env's serial: a wake only posts while the env is alive (an
    /// `Async` task's waker may be called after the env is gone).
    serial: u32,
    /// Runs on the JS thread for each post; `env` is null if the env is
    /// going away.
    on_wake: *const fn (hub: *Hub, env: ?Env) void,
    /// Bumped by every wake.
    epoch: std.atomic.Value(u32) = .init(0),
    /// One bit per parked step.
    parked: std.atomic.Value(u32) = .init(0),
    /// A post to the JS thread is in flight.
    posted: std.atomic.Value(bool) = .init(false),

    pub fn init(env: Env, on_wake: *const fn (hub: *Hub, env: ?Env) void) Error!Hub {
        const data = try env.instanceData();
        if (data.wake_tsfn == null) {
            const name = try env.createString("napi-zig:wake");
            var tsfn: c.napi_threadsafe_function = null;
            try env.check(c.napi_create_threadsafe_function(env.raw, null, null, name, 0, 1, null, null, null, &dispatch, &tsfn));
            // Only parked steps keep the event loop alive (see `park`).
            _ = c.napi_unref_threadsafe_function(env.raw, tsfn);
            data.wake_tsfn = tsfn;
        }
        return .{ .tsfn = data.wake_tsfn, .instance = data, .serial = data.serial, .on_wake = on_wake };
    }

    /// Any thread.
    fn wake(hub: *Hub) void {
        _ = hub.epoch.fetchAdd(1, .seq_cst);
        // Nothing parked: a step that is running sees the new epoch when
        // it returns, and one that has not started needs no wake.
        if (hub.parked.load(.seq_cst) == 0) return;
        if (hub.posted.swap(true, .seq_cst)) return;
        // (The env may be tearing down right now, on its own thread.)
        if (env_mod.live.enter(hub.serial)) {
            defer env_mod.live.leave(hub.serial);
            if (c.napi_call_threadsafe_function(hub.tsfn, hub, .nonblocking) == .ok) return;
        }
        // (The env is shutting down: nothing will run any more.)
        hub.posted.store(false, .seq_cst);
    }

    fn dispatch(raw_env: c.napi_env, _: c.napi_value, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
        const hub: *Hub = @ptrCast(@alignCast(data.?));
        hub.on_wake(hub, if (raw_env == null) null else .{ .raw = raw_env });
    }

    // --- JS thread ---------------------------------------------------------

    /// The epoch a step starts at.
    pub fn epochNow(hub: *Hub) u32 {
        return hub.epoch.load(.seq_cst);
    }

    /// Whether the epoch has moved since `seen`.
    pub fn wokenSince(hub: *Hub, seen: u32) bool {
        return hub.epoch.load(.seq_cst) != seen;
    }

    /// Parks the step `bit`, which started at epoch `seen` and returned
    /// `.pending`. False if a wake came in the meantime: then nothing is
    /// parked and the caller runs the step again.
    pub fn park(hub: *Hub, env: Env, bit: u32, seen: u32) bool {
        _ = hub.parked.fetchOr(bit, .seq_cst);
        // (Either this sees a wake's new epoch, or that wake sees the bit
        // and posts.)
        if (hub.wokenSince(seen)) {
            _ = hub.parked.fetchAnd(~bit, .seq_cst);
            return false;
        }
        // A parked step is like a pending read on a socket: it keeps the
        // process alive until it is woken or torn down.
        hub.instance.parked_steps += 1;
        if (hub.instance.parked_steps == 1) _ = c.napi_ref_threadsafe_function(env.raw, hub.tsfn);
        return true;
    }

    pub fn unpark(hub: *Hub, env: Env, bit: u32) void {
        _ = hub.parked.fetchAnd(~bit, .seq_cst);
        hub.instance.parked_steps -= 1;
        if (hub.instance.parked_steps == 0) _ = c.napi_unref_threadsafe_function(env.raw, hub.tsfn);
    }

    /// Called first by `on_wake`: from here on a new wake posts again.
    pub fn received(hub: *Hub) void {
        hub.posted.store(false, .seq_cst);
    }

    /// Whether a post is still to arrive (the stream's memory must outlive
    /// it).
    pub fn postInFlight(hub: *Hub) bool {
        return hub.posted.load(.seq_cst);
    }
};

test "Poll is recognized" {
    try std.testing.expect(isPoll(Poll(?u8)));
    try std.testing.expect(isPoll(Poll(void)));
    try std.testing.expect(!isPoll(union(enum) { ready: u8, pending }));
    try std.testing.expect(!isPoll(?u8));
}
