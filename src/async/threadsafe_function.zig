//! `ThreadsafeFunction`: call a JS function from any thread.
//!
//!     pub fn watch(cb: napi.ThreadsafeFunction(fn (u32, []const u8) void)) !void {
//!         const t = try std.Thread.spawn(.{}, worker, .{cb});
//!         t.detach();
//!     }
//!     fn worker(cb: napi.ThreadsafeFunction(fn (u32, []const u8) void)) void {
//!         defer cb.release();
//!         cb.call(.{ 1, "hello" }) catch {};
//!     }
//!
//! Arguments are deep-copied when `call` is made, so they may point to
//! memory that is freed right afterwards. The function keeps the event loop
//! alive until `release` is called (or use `unref`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

pub const CallError = error{
    /// The function has been released/aborted or the env is shutting down.
    Closing,
    QueueFull,
    OutOfMemory,
    Unexpected,
};

pub fn ThreadsafeFunction(comptime Signature: type) type {
    switch (@typeInfo(Signature)) {
        .@"fn" => {},
        else => @compileError("napi.ThreadsafeFunction expects a function type, e.g. napi.ThreadsafeFunction(fn (u32) void)"),
    }

    return struct {
        raw: c.napi_threadsafe_function,

        const Self = @This();
        pub const Args = std.meta.ArgsTuple(Signature);
        pub const napi_ts = .{ .function = Signature, .returns_void = true };

        const Packet = struct {
            arena: ArenaAllocator,
            args: Args,
        };

        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            if (try env.typeOf(raw) != .function) return env.throw(.type_error, "expected a function", .{});
            const name = try env.createString("napi-zig:tsfn");
            var result: c.napi_threadsafe_function = null;
            try env.check(c.napi_create_threadsafe_function(env.raw, raw, null, name, 0, 1, null, null, null, &callJs, &result));
            return .{ .raw = result };
        }

        /// Called by the binding layer when a later argument fails to
        /// convert, so the exported function never sees this handle.
        pub fn napiAbandon(self: Self, _: Env) void {
            self.release();
        }

        /// Queues a call to the JS function; returns immediately.
        pub fn call(self: Self, args: Args) CallError!void {
            return self.enqueue(args, .nonblocking);
        }

        /// Like `call`, but blocks while the queue is full.
        pub fn callBlocking(self: Self, args: Args) CallError!void {
            return self.enqueue(args, .blocking);
        }

        fn enqueue(self: Self, args: Args, mode: c.napi_threadsafe_function_call_mode) CallError!void {
            const packet = try config.allocator.create(Packet);
            packet.arena = .init(config.allocator);
            errdefer {
                packet.arena.deinit();
                config.allocator.destroy(packet);
            }
            packet.args = try clone(Args, packet.arena.allocator(), args);
            switch (c.napi_call_threadsafe_function(self.raw, packet, mode)) {
                .ok => {},
                .closing => return error.Closing,
                .queue_full => return error.QueueFull,
                else => return error.Unexpected,
            }
        }

        /// Declares that one more thread uses the function.
        pub fn acquire(self: Self) CallError!void {
            if (c.napi_acquire_threadsafe_function(self.raw) != .ok) return error.Closing;
        }

        /// Declares that the calling thread is done with the function. When
        /// every user has released it, the function is destroyed.
        pub fn release(self: Self) void {
            _ = c.napi_release_threadsafe_function(self.raw, .release);
        }

        /// Releases the function and makes further `call`s fail with `Closing`.
        pub fn abort(self: Self) void {
            _ = c.napi_release_threadsafe_function(self.raw, .abort);
        }

        /// Lets the process exit even if the function has not been released. JS thread only.
        pub fn unref(self: Self, env: Env) void {
            _ = c.napi_unref_threadsafe_function(env.raw, self.raw);
        }

        /// Undoes `unref`. JS thread only.
        pub fn ref(self: Self, env: Env) void {
            _ = c.napi_ref_threadsafe_function(env.raw, self.raw);
        }

        fn callJs(raw_env: c.napi_env, js_callback: c.napi_value, _: ?*anyopaque, data: ?*anyopaque) callconv(.c) void {
            const packet: *Packet = @ptrCast(@alignCast(data orelse return));
            defer {
                packet.arena.deinit();
                config.allocator.destroy(packet);
            }
            // Both are null when the env is being torn down.
            if (raw_env == null or js_callback == null) return;
            const env: Env = .{ .raw = raw_env };

            var argv: [packet.args.len]c.napi_value = undefined;
            inline for (0..packet.args.len) |i| {
                argv[i] = convert.toJs(env, packet.args[i]) catch return;
            }
            const recv = env.getUndefined() catch return;
            // A JS exception left pending here is reported by Node.js as an
            // uncaught exception, which is the right outcome for a callback.
            _ = c.napi_call_function(raw_env, recv, js_callback, argv.len, &argv, null);
        }
    };
}

/// Deep-copies `value` into `arena` so it can cross threads.
pub fn clone(comptime T: type, arena: Allocator, value: T) Allocator.Error!T {
    switch (@typeInfo(T)) {
        .pointer => |p| switch (p.size) {
            .slice => {
                const out = if (comptime p.sentinel()) |s|
                    try arena.allocSentinel(p.child, value.len, s)
                else
                    try arena.alloc(p.child, value.len);
                for (out, value) |*dst, src| dst.* = try clone(p.child, arena, src);
                return out;
            },
            else => @compileError("napi: '" ++ @typeName(T) ++ "' cannot be sent to a thread-safe function"),
        },
        .optional => |o| return if (value) |v| try clone(o.child, arena, v) else null,
        .array => |a| {
            var out: T = undefined;
            for (&out, value) |*dst, src| dst.* = try clone(a.child, arena, src);
            return out;
        },
        .@"struct" => |s| {
            if (comptime convert.hasHook(T, "toNapi")) {
                @compileError("napi: '" ++ @typeName(T) ++ "' cannot be sent to a thread-safe function; send plain data instead");
            }
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, F| {
                @field(out, name) = try clone(F, arena, @field(value, name));
            }
            return out;
        },
        .@"union" => |u| {
            if (u.tag_type == null) @compileError("napi: untagged union '" ++ @typeName(T) ++ "' cannot be cloned");
            switch (value) {
                inline else => |payload, tag| return @unionInit(T, @tagName(tag), try clone(@TypeOf(payload), arena, payload)),
            }
        },
        else => return value,
    }
}

test clone {
    const Message = struct {
        id: u32,
        text: []const u8,
        tags: []const []const u8,
        extra: ?[:0]const u8,
        kind: union(enum) { ok, failed: []const u8 },
    };
    var arena: ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    var text = "hello".*;
    const tags = [_][]const u8{ "a", "b" };
    const original: struct { Message, f64 } = .{
        .{ .id = 7, .text = &text, .tags = &tags, .extra = "x", .kind = .{ .failed = &text } },
        1.5,
    };
    const copy = try clone(@TypeOf(original), arena.allocator(), original);
    text[0] = 'J';

    try std.testing.expectEqual(7, copy[0].id);
    try std.testing.expectEqualStrings("hello", copy[0].text);
    try std.testing.expectEqualStrings("b", copy[0].tags[1]);
    try std.testing.expect(copy[0].tags.ptr != original[0].tags.ptr);
    try std.testing.expectEqualStrings("x", copy[0].extra.?);
    try std.testing.expectEqualStrings("hello", copy[0].kind.failed);
    try std.testing.expectEqual(1.5, copy[1]);
}
