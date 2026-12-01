//! `ReadableStream(Iter)`: a Zig iterator handed to JS as a WHATWG
//! `ReadableStream`, pulled by the stream.
//!
//!     pub fn lines(path: []const u8) !napi.ReadableStream(Lines) {
//!         return .{ .state = .{ .file = try open(path) }, .high_water_mark = 4 };
//!     }
//!
//!     for await (const line of addon.lines('big.log')) { ... }
//!     await addon.lines('big.log').pipeTo(destination)
//!
//! `Iter` is exactly an `napi.AsyncIterator`'s: `next(self, [allocator,]
//! [waker]) ?Item` (or `!?Item`, or `napi.Poll(?Item)` with a waker) runs on
//! the thread pool, one step at a time; `null` closes the stream, an error
//! errors it (the reader's `read()` rejects with it), and the optional
//! `deinit` runs on the JS thread. Under the hood it is that very iterator,
//! read by the underlying source of a stream made with the host's own
//! `ReadableStream` constructor (`new ReadableStream({ pull, cancel },
//! { highWaterMark })`), so it works wherever napi-zig does - Node.js 20
//! included, which has no `ReadableStream.from`.
//!
//! ## Backpressure
//!
//! The stream decides when to pull: one step whenever its queue holds fewer
//! than `high_water_mark` chunks (default 1: one chunk ready ahead of the
//! reader), so a slow reader holds the producer back with no thread held.
//! `high_water_mark = 0` produces only while a `read()` waits.
//!
//! ## Cancel and lifetime
//!
//! `stream.cancel(reason)` (or `reader.cancel`, or `break` in a
//! `for await`) ends the iteration as `return()` does: a step that has not
//! started yet does not run, a parked one (`napi.Poll`) is not run again,
//! and what a step in flight still produces is dropped. Once the stream has
//! closed, errored or been cancelled the iteration is over: `deinit` runs
//! at once, or when the step in flight finishes (from 1.15; before, once
//! the iterator was collected), and the stream lets go of the iterator.
//! A stream dropped before then runs it once collected. While a pull
//! waits for a step - running or parked - the stream is held by it (whoever
//! waits on the stream may be reachable only through it), so cancel a
//! stream whose producer may wait for long rather than drop it.
//!
//! `class` constructs another `ReadableStream` implementation (a polyfill,
//! a subclass) instead of `globalThis.ReadableStream`.

const std = @import("std");
const c = @import("napi-sys");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;
const AsyncIterator = @import("async_iterator.zig").AsyncIterator;

pub fn ReadableStream(comptime Iter: type) type {
    const Iterator = AsyncIterator(Iter);
    return struct {
        state: Iter,
        /// The chunks the stream queues ahead of its reader (its
        /// `highWaterMark`); 0: a step runs only while a `read()` waits.
        high_water_mark: u32 = 1,
        /// The `ReadableStream` class to construct; null: the global one.
        class: ?Value = null,

        const Self = @This();
        pub const Item = Iterator.Item;
        pub const napi_ts = .{ .readable_stream = Item };

        /// Runs `Iter.deinit` for a value that never reached JS (an aborted
        /// `Async` result, 1.13).
        pub fn napiAbandon(self: Self, _: Env) void {
            if (@hasDecl(Iter, "deinit")) {
                var state = self.state;
                state.deinit();
            }
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            const iterator: Iterator = .{ .state = self.state };
            return wrap(env, try iterator.toNapi(env), self.high_water_mark, self.class);
        }
    };
}

/// The property of the underlying source that holds the iterator, until
/// the stream ends.
const iterator_key = "__napiZigIterator";

/// `new Class({ pull, cancel, [iterator_key]: iterator }, { highWaterMark })`:
/// the part that does not depend on the item type.
fn wrap(env: Env, iterator: c.napi_value, hwm: u32, class: ?Value) Error!c.napi_value {
    const source = try env.createObject();
    inline for (.{ .{ "pull", pullCallback }, .{ "cancel", cancelCallback } }) |method| {
        var function: c.napi_value = null;
        try env.check(c.napi_create_function(env.raw, method[0], method[0].len, method[1], null, &function));
        try env.check(c.napi_set_named_property(env.raw, source, method[0], function));
    }
    try env.check(c.napi_set_named_property(env.raw, source, iterator_key, iterator));

    const ctor = if (class) |given| given else blk: {
        const global: Value = .{ .env = env, .raw = try env.getGlobal() };
        break :blk try global.get("ReadableStream");
    };
    if (try ctor.typeOf() != .function) {
        return if (class == null)
            env.throw(.@"error", "this host has no global ReadableStream (napi.ReadableStream needs the WHATWG streams)", .{})
        else
            env.throw(.type_error, "the ReadableStream class is not a constructor", .{});
    }
    const strategy = try env.createObject();
    try (Value{ .env = env, .raw = strategy }).set("highWaterMark", hwm);
    var stream: c.napi_value = null;
    try env.check(c.napi_new_instance(env.raw, ctor.raw, 2, &[_]c.napi_value{ source, strategy }, &stream));
    return stream;
}

fn callback(comptime body: fn (Env, c.napi_callback_info) Error!c.napi_value) c.napi_callback {
    return &struct {
        fn cb(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return body(env, info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }
    }.cb;
}

/// `this` and up to `N` arguments (missing ones `undefined`).
fn args(env: Env, info: c.napi_callback_info, comptime N: usize) Error!struct { this: Value, argv: [N]c.napi_value } {
    var argv: [N]c.napi_value = undefined;
    var argc: usize = N;
    var this: c.napi_value = null;
    try env.check(c.napi_get_cb_info(env.raw, info, &argc, &argv, &this, null));
    for (argv[@min(argc, N)..]) |*arg| arg.* = try env.getUndefined();
    return .{ .this = .{ .env = env, .raw = this }, .argv = argv };
}

/// The source's iterator, or null once the stream has let go of it.
fn iteratorOf(source: Value) Error!?Value {
    if (try source.typeOf() != .object) return source.env.throw(.type_error, "called on an incompatible receiver", .{});
    const iterator = try source.get(iterator_key);
    return if (try iterator.typeOf() == .object) iterator else null;
}

/// The stream is over: the iterator can be collected (and `deinit` run)
/// even while the stream object is still referenced.
fn letGo(source: Value) void {
    var deleted = false;
    _ = c.napi_delete_property(source.env.raw, source.raw, (source.env.createString(iterator_key) catch return), &deleted);
}

/// `pull(controller)`, called by the stream with the source as `this`
/// whenever it wants a chunk and no pull is pending:
/// `iterator.next().then(onItem.bind(source, controller), onError.bind(source))`.
/// The stream waits for the promise returned, so pulls never overlap.
const pullCallback = callback(struct {
    fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
        const call = try args(env, info, 1);
        const iterator = try iteratorOf(call.this) orelse return env.getUndefined();
        const promise = try (try iterator.get("next")).call(iterator, .{});
        const on_item = try bound(env, "onItem", onItemCallback, &.{ call.this.raw, call.argv[0] });
        const on_error = try bound(env, "onError", onErrorCallback, &.{call.this.raw});
        return (try (try promise.get("then")).call(promise, .{ on_item, on_error })).raw;
    }
}.f);

/// `function.bind(...with)`: what holds the source and the controller
/// while a step runs is the promise reaction, so whoever waits on the
/// stream stays reachable from the step's pending promise.
fn bound(env: Env, comptime name: [:0]const u8, function: c.napi_callback, with: []const c.napi_value) Error!Value {
    var raw: c.napi_value = null;
    try env.check(c.napi_create_function(env.raw, name.ptr, name.len, function, null, &raw));
    const target: Value = .{ .env = env, .raw = raw };
    const bind = try target.get("bind");
    var result: c.napi_value = null;
    try env.check(c.napi_call_function(env.raw, raw, bind.raw, with.len, with.ptr, &result));
    return .{ .env = env, .raw = result };
}

/// `{ value, done }` from the iterator: enqueue the value, or close.
/// (After a cancel the controller refuses both; the item is dropped.)
const onItemCallback = callback(struct {
    fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
        const call = try args(env, info, 2);
        const controller: Value = .{ .env = env, .raw = call.argv[0] };
        const step: Value = .{ .env = env, .raw = call.argv[1] };
        var done = false;
        try env.check(c.napi_get_value_bool(env.raw, (try step.get("done")).raw, &done));
        if (done) letGo(call.this);
        const method = try controller.get(if (done) "close" else "enqueue");
        var ignored: c.napi_value = null;
        const value = if (done) &[_]c.napi_value{} else &[_]c.napi_value{(try step.get("value")).raw};
        if (c.napi_call_function(env.raw, controller.raw, method.raw, value.len, value.ptr, &ignored) != .ok) {
            _ = env.takeException();
        }
        return env.getUndefined();
    }
}.f);

/// The step failed: the pull rejects with its error, which errors the
/// stream (a reader's `read()` rejects with it).
const onErrorCallback = callback(struct {
    fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
        const call = try args(env, info, 1);
        letGo(call.this);
        return env.throwValue(call.argv[0]);
    }
}.f);

/// `cancel(reason)`: ends the iteration (`return()`) and lets go of it.
const cancelCallback = callback(struct {
    fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
        const call = try args(env, info, 1);
        const iterator = try iteratorOf(call.this) orelse return env.getUndefined();
        letGo(call.this);
        return (try (try iterator.get("return")).call(iterator, .{})).raw;
    }
}.f);
