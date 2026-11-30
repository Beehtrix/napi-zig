//! Streams: `Sink(S)` (a `WritableStream`) and `Duplex(D)` (a readable
//! and a writable side over one Zig value). For the readable direction on
//! its own, see `AsyncIterator`.
//!
//! Both are built on the WHATWG stream classes, which every host of
//! napi-zig has (Node.js, Electron, Bun, Deno, browsers through emnapi):
//! JS gets a `WritableStream` or a `{ readable, writable }` pair. Node.js
//! streams are one call away, `Writable.fromWeb(sink)` and
//! `Duplex.fromWeb(pair)`, and `stream.pipeline` accepts web streams as
//! they are.
//!
//! ## Sink
//!
//!     const FileSink = struct {
//!         file: std.fs.File,
//!         pub fn write(self: *FileSink, chunk: napi.Bytes) !void { try self.file.writeAll(chunk.data); }
//!         pub fn close(self: *FileSink) !void { try self.file.sync(); }  // optional: end of input
//!         pub fn deinit(self: *FileSink) void { self.file.close(); }      // optional
//!     };
//!
//!     pub fn fileSink(path: []const u8) !napi.Sink(FileSink) {
//!         return .{ .state = .{ .file = try create(path) }, .high_water_mark = 4 };
//!     }
//!
//! `write(self, [allocator,] chunk)` runs on the thread pool, one chunk at
//! a time; the chunk is converted (copied) on the JS thread first, into an
//! arena that lives until the write is over - so `napi.Bytes` is the usual
//! chunk type for binary data, and any convertible type works for object
//! streams. A returned error errors the stream. `high_water_mark` is the
//! number of chunks the stream queues before `writer.ready` (or Node's
//! `write()` return value) asks the producer to wait: that is the
//! backpressure.
//!
//! ## Duplex
//!
//!     pub fn next(self: *D, [allocator]) !?Out   // also required
//!
//! A `Duplex` value has `write` (and optionally `close`) like a sink, plus a
//! `next` like an `AsyncIterator`'s - with one difference: `null` means
//! "nothing more until the next write". After `close` (the writable side
//! has ended), `null` ends the readable side. That is the shape of a
//! transform - a parser, a compressor, a line splitter - and every step
//! runs on the pool, one at a time, so the value needs no locking.
//!
//! The readable side drives the pace: a write only runs once `next` has
//! drained the output of the previous one (and only while the readable has
//! room or a reader waiting), so the output held in Zig never grows beyond
//! what one write produces, and a slow reader holds back the writer.
//! Errors cross over: an error from either side errors both, aborting the
//! writable errors the readable and cancelling the readable errors the
//! writable.
//!
//! Optional on both: `abort(self: *T) void` runs on the pool when the stream
//! is aborted or cancelled early; `deinit(self: *T) void` runs on the JS
//! thread once both JS sides are collected and no step is in flight.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;
const step = @import("step.zig");

/// A Zig value consuming chunks: a `WritableStream<Chunk>` in JS.
/// (1.3, experimental)
pub fn Sink(comptime S: type) type {
    const E = Engine(S, false);
    return struct {
        state: S,
        /// Chunks queued by the stream before it reports backpressure.
        high_water_mark: u32 = 1,

        const Self = @This();
        pub const Chunk = E.In;
        pub const napi_ts = .{ .writable_stream = Chunk };

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            return E.create(env, self.state, self.high_water_mark, 0);
        }
    };
}

/// A Zig value with a writable and a readable side: `{ readable:
/// ReadableStream<Out>, writable: WritableStream<In> }` in JS.
/// (1.3, experimental)
pub fn Duplex(comptime D: type) type {
    const E = Engine(D, true);
    return struct {
        state: D,
        /// Chunks the writable side queues before it reports backpressure.
        writable_high_water_mark: u32 = 1,
        /// Items the readable side reads ahead of its consumer.
        readable_high_water_mark: u32 = 1,

        const Self = @This();
        pub const In = E.In;
        pub const Out = E.Out;
        pub const napi_ts = .{ .duplex = .{ In, Out } };

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            return E.create(env, self.state, self.writable_high_water_mark, self.readable_high_water_mark);
        }
    };
}

/// The parameter shapes of `T.write`, `T.next`, `T.close`.
fn Shape(comptime T: type, comptime name: []const u8, comptime extra: usize) type {
    const info = @typeInfo(@TypeOf(@field(T, name))).@"fn";
    const params = info.param_types;
    const what = "napi: " ++ @typeName(T) ++ "." ++ name;
    if (params.len == 0 or params[0] != *T) @compileError(what ++ " must take *" ++ @typeName(T) ++ " first");
    const with_allocator = params.len > 1 and params[1] == Allocator;
    if (params.len != 1 + @as(usize, @intFromBool(with_allocator)) + extra) {
        @compileError(what ++ " has the wrong parameters (see napi.Sink / napi.Duplex)");
    }
    return struct {
        pub const wants_allocator = with_allocator;
        pub const Last = if (extra == 1) params[params.len - 1].? else void;
        pub const Return = info.return_type.?;
    };
}

fn Engine(comptime T: type, comptime duplex: bool) type {
    if (!@hasDecl(T, "write")) @compileError("napi: " ++ @typeName(T) ++ " needs a write(self, chunk) function");
    if (duplex and !@hasDecl(T, "next")) @compileError("napi.Duplex: " ++ @typeName(T) ++ " needs a next(self) ?Item function");
    const WriteShape = Shape(T, "write", 1);
    const NextShape = if (duplex) Shape(T, "next", 0) else void;
    const has_close = @hasDecl(T, "close");
    const CloseShape = if (has_close) Shape(T, "close", 0) else void;

    const OutType = if (duplex) blk: {
        const R = switch (@typeInfo(NextShape.Return)) {
            .error_union => |eu| eu.payload,
            else => NextShape.Return,
        };
        break :blk switch (@typeInfo(R)) {
            .optional => |o| o.child,
            else => @compileError("napi.Duplex: " ++ @typeName(T) ++ ".next must return an optional (null: nothing until the next write)"),
        };
    } else void;

    return struct {
        pub const In = WriteShape.Last;
        pub const Out = OutType;

        const Box = struct {
            state: T,
            /// One per JS side, one for the step in flight. Like
            /// everything below, only used on the JS thread.
            refs: u32,
            in_flight: bool = false,
            /// Set by a read step that produced an item.
            produced: std.atomic.Value(bool) = .init(false),

            /// Weak: the underlying sink and source objects, which hold the
            /// resolving functions of the promises the streams wait on.
            sink_object: c.napi_ref = null,
            source_object: c.napi_ref = null,
            /// Weak: the stream controllers (a strong reference would make
            /// a cycle through the streams that keeps everything alive).
            writable_controller: c.napi_ref = null,
            readable_controller: c.napi_ref = null,

            /// A write waiting for its turn (its promise is pending in the
            /// `.write` slot, as is that of the write that is running).
            write: ?Write = null,
            pending: std.EnumSet(Slot) = .empty,
            abort: std.ArrayList(c.napi_deferred) = .empty,

            /// The last read found nothing: reads wait for a write or close.
            starved: bool = false,
            input_closed: bool = false,
            /// The readable side is closed, cancelled or errored.
            readable_done: bool = !duplex,
            readable_cancelled: bool = false,
            /// `abort` has run (or is running); nothing else will.
            aborted: bool = false,
            errored: bool = false,

            fn release(box: *Box, env: Env) void {
                box.refs -= 1;
                if (box.refs != 0) return;
                for ([_]c.napi_ref{ box.sink_object, box.source_object, box.writable_controller, box.readable_controller }) |ref| {
                    if (ref != null) _ = c.napi_delete_reference(env.raw, ref);
                }
                if (box.write) |w| w.discard();
                box.abort.deinit(config.allocator);
                if (@hasDecl(T, "deinit")) box.state.deinit();
                config.allocator.destroy(box);
            }
        };

        /// The promises a stream may be waiting on. Their resolving
        /// functions live on the underlying JS object, not in a native
        /// handle: a stream that was dropped while waiting (a reader that
        /// never comes back) must still be collectable, and a pending
        /// `napi_deferred` would keep it alive forever.
        const Slot = enum {
            write,
            close,
            pull,

            fn key(slot: Slot) [:0]const u8 {
                return switch (slot) {
                    .write => "__napiZigWrite",
                    .close => "__napiZigClose",
                    .pull => "__napiZigPull",
                };
            }

            fn owner(slot: Slot, box: *Box) c.napi_ref {
                return if (slot == .pull) box.source_object else box.sink_object;
            }
        };

        /// A write waiting to run: the converted chunk and its arena.
        const Write = struct {
            arena: *ArenaAllocator,
            chunk: In,

            fn discard(w: Write) void {
                w.arena.deinit();
                config.allocator.destroy(w.arena);
            }
        };

        const sink_tag: c.napi_type_tag = .{
            .lower = 0x6e6170692d736e6b, // "napi-snk"
            .upper = std.hash.Wyhash.hash(4, @typeName(T)),
        };
        const source_tag: c.napi_type_tag = .{
            .lower = 0x6e6170692d737263, // "napi-src"
            .upper = std.hash.Wyhash.hash(5, @typeName(T)),
        };

        pub fn create(env: Env, state: T, writable_hwm: u32, readable_hwm: u32) Error!c.napi_value {
            const box = try config.allocator.create(Box);
            box.* = .{ .state = state, .refs = 1 };
            // Until the sink owns it, the box is released here.
            var sink_owned = false;
            errdefer if (!sink_owned) box.release(env);

            const global: Value = .{ .env = env, .raw = try env.getGlobal() };

            const sink = try env.createObject();
            try methods(env, sink, .{
                .{ "start", Callbacks.writableStart },
                .{ "write", Callbacks.write },
                .{ "close", Callbacks.close },
                .{ "abort", Callbacks.abort },
            });
            try env.check(c.napi_type_tag_object(env.raw, sink, &sink_tag));
            try env.check(c.napi_create_reference(env.raw, sink, 0, &box.sink_object));
            try env.check(c.napi_wrap(env.raw, sink, box, &finalize, null, null));
            sink_owned = true;
            const writable = try construct(env, global, "WritableStream", sink, writable_hwm);
            if (!duplex) return writable;

            const source = try env.createObject();
            try methods(env, source, .{
                .{ "start", Callbacks.readableStart },
                .{ "pull", Callbacks.pull },
                .{ "cancel", Callbacks.cancel },
            });
            try env.check(c.napi_type_tag_object(env.raw, source, &source_tag));
            try env.check(c.napi_create_reference(env.raw, source, 0, &box.source_object));
            box.refs += 1;
            env.check(c.napi_wrap(env.raw, source, box, &finalize, null, null)) catch |err| {
                box.refs -= 1;
                return err;
            };
            const readable = try construct(env, global, "ReadableStream", source, readable_hwm);

            const pair = try env.createObject();
            try env.check(c.napi_set_named_property(env.raw, pair, "readable", readable));
            try env.check(c.napi_set_named_property(env.raw, pair, "writable", writable));
            return pair;
        }

        fn methods(env: Env, object: c.napi_value, comptime list: anytype) Error!void {
            inline for (list) |entry| {
                var function: c.napi_value = null;
                try env.check(c.napi_create_function(env.raw, entry[0], entry[0].len, entry[1], null, &function));
                try env.check(c.napi_set_named_property(env.raw, object, entry[0], function));
            }
        }

        /// `new globalThis[class_name](underlying, { highWaterMark })`
        fn construct(env: Env, global: Value, comptime class_name: [:0]const u8, underlying: c.napi_value, hwm: u32) Error!c.napi_value {
            const ctor = try global.get(class_name);
            if (try ctor.typeOf() != .function) {
                return env.throw(.@"error", "this host has no global " ++ class_name ++ " (napi.Sink and napi.Duplex need the WHATWG streams)", .{});
            }
            const strategy = try env.createObject();
            try (Value{ .env = env, .raw = strategy }).set("highWaterMark", hwm);
            var result: c.napi_value = null;
            try env.check(c.napi_new_instance(env.raw, ctor.raw, 2, &[_]c.napi_value{ underlying, strategy }, &result));
            return result;
        }

        fn finalize(raw_env: c.napi_env, raw: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            const box: *Box = @ptrCast(@alignCast(raw.?));
            box.release(.{ .raw = raw_env });
        }

        // --- pool side ------------------------------------------------------

        fn writeWork(alloc: Allocator, box: *Box, chunk: In) anyerror!void {
            const r = if (WriteShape.wants_allocator) box.state.write(alloc, chunk) else box.state.write(chunk);
            if (@typeInfo(@TypeOf(r)) == .error_union) try r;
        }

        fn closeWork(alloc: Allocator, box: *Box) anyerror!void {
            if (!has_close) return;
            const r = if (CloseShape.wants_allocator) box.state.close(alloc) else box.state.close();
            if (@typeInfo(@TypeOf(r)) == .error_union) try r;
        }

        fn abortWork(box: *Box) void {
            if (@hasDecl(T, "abort")) box.state.abort();
        }

        /// What a read step resolves with: the item, or `undefined` when
        /// there was none (`produced` tells the two apart).
        const Read = struct {
            item: if (duplex) ?Out else void,

            pub fn toNapi(r: Read, env: Env) Error!c.napi_value {
                if (duplex) {
                    if (r.item) |item| return convert.toJs(env, item);
                }
                return env.getUndefined();
            }
        };

        fn readWork(alloc: Allocator, box: *Box) anyerror!Read {
            if (!duplex) unreachable;
            const produced = if (NextShape.wants_allocator) box.state.next(alloc) else box.state.next();
            const item: ?Out = if (@typeInfo(@TypeOf(produced)) == .error_union) try produced else produced;
            box.produced.store(item != null, .release);
            return .{ .item = item };
        }

        // --- JS thread: scheduling --------------------------------------------

        /// Starts the next step, if one is due. Only one runs at a time.
        fn schedule(env: Env, box: *Box) void {
            if (box.in_flight) return;
            nextStep(env, box) catch |err| fail(env, box, failure(env, err));
        }

        fn nextStep(env: Env, box: *Box) Error!void {
            if (box.abort.items.len > 0 and !box.aborted) {
                box.aborted = true;
                return begin(env, box, null, void, abortWork, .{box}, abortDone);
            }
            if (box.aborted or box.errored) return;
            if (duplex and box.pending.contains(.pull) and !box.starved and !box.readable_done) {
                return begin(env, box, null, Read, readWork, .{box}, readDone);
            }
            if (box.write) |w| {
                if (box.readable_cancelled) {
                    box.write = null;
                    w.discard();
                    return settle(env, box, .write, .rejected, failure(env, error.ReadableCancelled));
                }
                // Wait until the readable side has drained the output.
                if (duplex and !box.starved and !box.readable_done) return;
                box.write = null;
                // (`begin` owns the arena, also when it fails.)
                return begin(env, box, w.arena, void, writeWork, .{ box, w.chunk }, writeDone);
            }
            if (box.pending.contains(.close)) {
                return begin(env, box, null, void, closeWork, .{box}, closeDone);
            }
        }

        fn begin(
            env: Env,
            box: *Box,
            arena: ?*ArenaAllocator,
            comptime R: type,
            comptime func: anytype,
            args: anytype,
            comptime done: fn (*Box, Env, step.Outcome) void,
        ) Error!void {
            box.in_flight = true;
            box.refs += 1;
            errdefer {
                box.in_flight = false;
                box.refs -= 1;
            }
            if (arena) |a| {
                try step.runIn(env, a, R, func, args, box, done);
            } else {
                try step.run(env, R, func, args, box, done);
            }
        }

        fn stepOver(env: Env, box: *Box) void {
            box.in_flight = false;
            schedule(env, box);
            box.release(env);
        }

        fn readDone(box: *Box, env: Env, outcome: step.Outcome) void {
            defer stepOver(env, box);
            switch (outcome) {
                .rejected => |reason| return fail(env, box, reason),
                .resolved => |item| {
                    if (box.readable_done) return settle(env, box, .pull, .resolved, null);
                    if (box.produced.load(.acquire)) {
                        controllerCall(env, box.readable_controller, "enqueue", item) catch |err| return fail(env, box, failure(env, err));
                        settle(env, box, .pull, .resolved, null);
                    } else if (box.input_closed) {
                        box.readable_done = true;
                        controllerCall(env, box.readable_controller, "close", null) catch {};
                        settle(env, box, .pull, .resolved, null);
                    } else {
                        // Keep the pull pending until there is new input.
                        box.starved = true;
                    }
                },
            }
        }

        fn writeDone(box: *Box, env: Env, outcome: step.Outcome) void {
            defer stepOver(env, box);
            switch (outcome) {
                .resolved => {
                    box.starved = false;
                    settle(env, box, .write, .resolved, null);
                },
                .rejected => |reason| fail(env, box, reason),
            }
        }

        fn closeDone(box: *Box, env: Env, outcome: step.Outcome) void {
            defer stepOver(env, box);
            switch (outcome) {
                .resolved => {
                    box.input_closed = true;
                    box.starved = false;
                    settle(env, box, .close, .resolved, null);
                },
                .rejected => |reason| fail(env, box, reason),
            }
        }

        fn abortDone(box: *Box, env: Env, _: step.Outcome) void {
            defer stepOver(env, box);
            for (box.abort.items) |deferred| _ = c.napi_resolve_deferred(env.raw, deferred, env.getUndefined() catch null);
            box.abort.clearRetainingCapacity();
        }

        /// An error on either side errors both.
        fn fail(env: Env, box: *Box, reason: c.napi_value) void {
            box.errored = true;
            const why = reason orelse (env.createZigError(error.StreamFailed) catch null);
            if (!box.readable_done) {
                box.readable_done = true;
                controllerCall(env, box.readable_controller, "error", why) catch {};
            }
            settle(env, box, .pull, .resolved, null);
            if (box.write) |w| {
                box.write = null;
                w.discard();
            }
            settle(env, box, .write, .rejected, why);
            settle(env, box, .close, .rejected, why);
            controllerCall(env, box.writable_controller, "error", why) catch {};
        }

        fn failure(env: Env, err: anyerror) c.napi_value {
            return env.takeException() orelse (env.createZigError(err) catch null);
        }

        /// A new promise whose resolving functions are kept in `slot` (on
        /// `owner`, the underlying object - `this` of the callback).
        fn wait(env: Env, box: *Box, owner: c.napi_value, slot: Slot) Error!c.napi_value {
            const Capture = struct {
                env: Env,
                owner: c.napi_value,
                key: [:0]const u8,
                status: c.napi_status = .generic_failure,

                fn executor(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                    var argv: [2]c.napi_value = .{ null, null };
                    var argc: usize = 2;
                    var data: ?*anyopaque = null;
                    if (c.napi_get_cb_info(raw_env, info, &argc, &argv, null, &data) != .ok) return null;
                    const capture: *@This() = @ptrCast(@alignCast(data.?));
                    // Stored right away: these handles die with this call.
                    var pair: c.napi_value = null;
                    capture.status = c.napi_create_array_with_length(raw_env, 2, &pair);
                    if (capture.status != .ok) return null;
                    for (argv, 0..) |function, i| {
                        capture.status = c.napi_set_element(raw_env, pair, @intCast(i), function);
                        if (capture.status != .ok) return null;
                    }
                    capture.status = c.napi_set_named_property(raw_env, capture.owner, capture.key.ptr, pair);
                    return null;
                }
            };
            var capture: Capture = .{ .env = env, .owner = owner, .key = slot.key() };
            var executor: c.napi_value = null;
            try env.check(c.napi_create_function(env.raw, "executor", 8, &Capture.executor, &capture, &executor));
            const global: Value = .{ .env = env, .raw = try env.getGlobal() };
            const promise_ctor = try global.get("Promise");
            var promise: c.napi_value = null;
            try env.check(c.napi_new_instance(env.raw, promise_ctor.raw, 1, &[_]c.napi_value{executor}, &promise));
            try env.check(capture.status);
            box.pending.insert(slot);
            return promise;
        }

        /// Settles the promise waiting in `slot`, if any (and if anyone can
        /// still observe it).
        fn settle(env: Env, box: *Box, slot: Slot, how: std.meta.Tag(step.Outcome), value: c.napi_value) void {
            if (!box.pending.contains(slot)) return;
            box.pending.remove(slot);
            var owner: c.napi_value = null;
            if (c.napi_get_reference_value(env.raw, slot.owner(box), &owner) != .ok or owner == null) return;
            var pair: c.napi_value = null;
            if (c.napi_get_named_property(env.raw, owner, slot.key().ptr, &pair) != .ok) return;
            var function: c.napi_value = null;
            if (c.napi_get_element(env.raw, pair, if (how == .resolved) 0 else 1, &function) != .ok) return;
            const undefined_value = env.getUndefined() catch return;
            _ = c.napi_set_named_property(env.raw, owner, slot.key().ptr, undefined_value);
            var ignored: c.napi_value = null;
            const argv = [_]c.napi_value{value orelse undefined_value};
            if (c.napi_call_function(env.raw, undefined_value, function, 1, &argv, &ignored) != .ok) _ = env.takeException();
        }

        /// `controller[method](arg)`; an exception it throws is returned
        /// as an error and cleared.
        fn controllerCall(env: Env, controller: c.napi_ref, comptime method: [:0]const u8, arg: ?c.napi_value) Error!void {
            if (controller == null) return;
            var object: c.napi_value = null;
            try env.check(c.napi_get_reference_value(env.raw, controller, &object));
            if (object == null) return;
            const target: Value = .{ .env = env, .raw = object };
            const function = try target.get(method);
            var ignored: c.napi_value = null;
            const argv = [_]c.napi_value{arg orelse try env.getUndefined()};
            const status = c.napi_call_function(env.raw, object, function.raw, if (arg == null) 0 else 1, &argv, &ignored);
            if (status != .ok) {
                _ = env.takeException();
                return error.PendingException;
            }
        }

        // --- JS thread: the underlying sink and source ------------------------

        const Callbacks = struct {
            const Call = struct { box: *Box, this: c.napi_value };

            fn receiver(env: Env, info: c.napi_callback_info, tag: *const c.napi_type_tag, args: []c.napi_value) Error!Call {
                var this: c.napi_value = null;
                var argc: usize = args.len;
                try env.check(c.napi_get_cb_info(env.raw, info, &argc, args.ptr, &this, null));
                for (args[@min(argc, args.len)..]) |*arg| arg.* = try env.getUndefined();
                var tagged = false;
                if (c.napi_check_object_type_tag(env.raw, this, tag, &tagged) != .ok or !tagged) {
                    return env.throw(.type_error, "called on an incompatible receiver", .{});
                }
                var raw: ?*anyopaque = null;
                try env.check(c.napi_unwrap(env.raw, this, &raw));
                return .{ .box = @ptrCast(@alignCast(raw.?)), .this = this };
            }

            fn wrap(comptime body: fn (Env, c.napi_callback_info) Error!c.napi_value) c.napi_callback {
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

            fn resolved(env: Env) Error!c.napi_value {
                var deferred: c.napi_deferred = null;
                var promise: c.napi_value = null;
                try env.check(c.napi_create_promise(env.raw, &deferred, &promise));
                try env.check(c.napi_resolve_deferred(env.raw, deferred, try env.getUndefined()));
                return promise;
            }

            /// A weak reference: the controller holds the stream, which
            /// holds the underlying object, which must stay collectable.
            fn keep(env: Env, slot: *c.napi_ref, value: c.napi_value) Error!void {
                if (slot.* != null) return;
                try env.check(c.napi_create_reference(env.raw, value, 0, slot));
            }

            const writableStart = wrap(struct {
                fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    var args: [1]c.napi_value = undefined;
                    const call = try receiver(env, info, &sink_tag, &args);
                    try keep(env, &call.box.writable_controller, args[0]);
                    return env.getUndefined();
                }
            }.f);

            const write = wrap(struct {
                fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    var args: [1]c.napi_value = undefined;
                    const call = try receiver(env, info, &sink_tag, &args);
                    const box = call.box;
                    // (The stream itself never overlaps writes.)
                    if (box.pending.contains(.write) or box.pending.contains(.close)) {
                        return env.throw(.@"error", "write() while another write is in progress", .{});
                    }
                    const arena = try config.allocator.create(ArenaAllocator);
                    arena.* = .init(config.allocator);
                    errdefer {
                        arena.deinit();
                        config.allocator.destroy(arena);
                    }
                    const chunk = try convert.fromJs(In, env, args[0], arena.allocator());
                    const promise = try wait(env, box, call.this, .write);
                    box.write = .{ .arena = arena, .chunk = chunk };
                    schedule(env, box);
                    return promise;
                }
            }.f);

            const close = wrap(struct {
                fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    var args: [0]c.napi_value = undefined;
                    const call = try receiver(env, info, &sink_tag, &args);
                    if (call.box.pending.contains(.close)) return env.throw(.@"error", "close() called twice", .{});
                    const promise = try wait(env, call.box, call.this, .close);
                    schedule(env, call.box);
                    return promise;
                }
            }.f);

            /// Writable `abort(reason)`; the readable side errors too.
            const abort = wrap(struct {
                fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    var args: [1]c.napi_value = undefined;
                    const box = (try receiver(env, info, &sink_tag, &args)).box;
                    if (!box.readable_done) {
                        box.readable_done = true;
                        controllerCall(env, box.readable_controller, "error", args[0]) catch {};
                    }
                    settle(env, box, .pull, .resolved, null);
                    return abortWith(env, box);
                }
            }.f);

            const readableStart = wrap(struct {
                fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    var args: [1]c.napi_value = undefined;
                    const call = try receiver(env, info, &source_tag, &args);
                    try keep(env, &call.box.readable_controller, args[0]);
                    return env.getUndefined();
                }
            }.f);

            const pull = wrap(struct {
                fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    var args: [1]c.napi_value = undefined;
                    const call = try receiver(env, info, &source_tag, &args);
                    const box = call.box;
                    if (box.pending.contains(.pull)) return env.throw(.@"error", "pull() while another pull is in progress", .{});
                    if (box.readable_done) return resolved(env);
                    const promise = try wait(env, box, call.this, .pull);
                    schedule(env, box);
                    return promise;
                }
            }.f);

            /// Readable `cancel(reason)`; the writable side errors too.
            const cancel = wrap(struct {
                fn f(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    var args: [1]c.napi_value = undefined;
                    const box = (try receiver(env, info, &source_tag, &args)).box;
                    box.readable_done = true;
                    box.readable_cancelled = true;
                    settle(env, box, .pull, .resolved, null);
                    if (box.write) |w| {
                        box.write = null;
                        w.discard();
                        settle(env, box, .write, .rejected, args[0]);
                    }
                    controllerCall(env, box.writable_controller, "error", args[0]) catch {};
                    return abortWith(env, box);
                }
            }.f);

            /// Runs `T.abort` (once, after any step in flight) and resolves
            /// when it is over; without one, resolves at once.
            fn abortWith(env: Env, box: *Box) Error!c.napi_value {
                if (!@hasDecl(T, "abort") or box.aborted) return resolved(env);
                var deferred: c.napi_deferred = null;
                var promise: c.napi_value = null;
                try env.check(c.napi_create_promise(env.raw, &deferred, &promise));
                try box.abort.append(config.allocator, deferred);
                schedule(env, box);
                return promise;
            }
        };
    };
}
