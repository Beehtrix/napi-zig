//! `Iterator(Iter)`: expose a Zig iterator as a JS iterable.
//!
//!     const Countdown = struct {
//!         left: u32,
//!         pub fn next(self: *Countdown) ?u32 {
//!             if (self.left == 0) return null;
//!             self.left -= 1;
//!             return self.left;
//!         }
//!     };
//!
//!     pub fn countdown(from: u32) napi.Iterator(Countdown) {
//!         return .{ .state = .{ .left = from } };
//!     }
//!
//! JS gets an `IterableIterator`: `for (const n of addon.countdown(3))`,
//! spread, `Array.from`, and manual `.next()` all work. Items are pulled
//! lazily, one `next` call at a time.
//!
//! `next` may return `?Item` or `!?Item` and may take a `std.mem.Allocator`
//! (a per-item arena) after `self`. An optional `deinit(self: *Iter)` runs
//! when the JS iterator is garbage collected.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

pub fn Iterator(comptime Iter: type) type {
    const next_info = @typeInfo(@TypeOf(Iter.next)).@"fn";
    const wants_allocator = next_info.param_types.len == 2 and next_info.param_types[1] == Allocator;
    if (next_info.param_types.len == 0 or next_info.param_types[0] != *Iter or (next_info.param_types.len > 1 and !wants_allocator)) {
        @compileError("napi.Iterator: " ++ @typeName(Iter) ++ ".next must be fn (*Self) ?Item or fn (*Self, Allocator) ?Item");
    }
    const Returned = switch (@typeInfo(next_info.return_type.?)) {
        .error_union => |eu| eu.payload,
        else => next_info.return_type.?,
    };
    const ItemType = switch (@typeInfo(Returned)) {
        .optional => |o| o.child,
        else => @compileError("napi.Iterator: " ++ @typeName(Iter) ++ ".next must return an optional (null ends the iteration)"),
    };

    return struct {
        state: Iter,

        const Self = @This();
        pub const Item = ItemType;
        pub const napi_ts = .{ .iterator = ItemType };

        const Box = struct {
            state: Iter,
            done: bool = false,
        };

        const type_tag: c.napi_type_tag = .{
            .lower = 0x6e6170692d697465, // "napi-ite"
            .upper = std.hash.Wyhash.hash(2, @typeName(Iter)),
        };

        /// What JS calls the function. emnapi (WebAssembly) only accepts
        /// identifiers as function names, so it stays anonymous there.
        const self_fn_name: [:0]const u8 = if (@import("builtin").cpu.arch.isWasm()) "" else "[Symbol.iterator]";

        /// Runs `Iter.deinit` for a value that never reached JS (an aborted
        /// `Async` result, 1.13).
        pub fn napiAbandon(self: Self, _: Env) void {
            if (@hasDecl(Iter, "deinit")) {
                var state = self.state;
                state.deinit();
            }
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            const box = try config.allocator.create(Box);
            box.* = .{ .state = self.state };
            var owned = false;
            errdefer if (!owned) destroy(box);

            const object = try env.createObject();
            var next_fn: c.napi_value = null;
            var self_fn: c.napi_value = null;
            try env.check(c.napi_create_function(env.raw, "next", 4, &next, null, &next_fn));
            try env.check(c.napi_create_function(env.raw, self_fn_name.ptr, self_fn_name.len, &returnThis, null, &self_fn));
            try env.check(c.napi_set_named_property(env.raw, object, "next", next_fn));

            var symbol_ctor: c.napi_value = null;
            var iterator_symbol: c.napi_value = null;
            try env.check(c.napi_get_named_property(env.raw, try env.getGlobal(), "Symbol", &symbol_ctor));
            try env.check(c.napi_get_named_property(env.raw, symbol_ctor, "iterator", &iterator_symbol));
            try env.check(c.napi_set_property(env.raw, object, iterator_symbol, self_fn));

            try env.check(c.napi_type_tag_object(env.raw, object, &type_tag));
            try env.check(c.napi_wrap(env.raw, object, box, &finalize, null, null));
            owned = true;
            return object;
        }

        fn destroy(box: *Box) void {
            if (@hasDecl(Iter, "deinit")) box.state.deinit();
            config.allocator.destroy(box);
        }

        fn finalize(_: c.napi_env, raw: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            destroy(@ptrCast(@alignCast(raw.?)));
        }

        fn returnThis(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            var this: c.napi_value = null;
            _ = c.napi_get_cb_info(raw_env, info, null, null, &this, null);
            return this;
        }

        fn next(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return step(env, info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn step(env: Env, info: c.napi_callback_info) anyerror!c.napi_value {
            // The state hangs off `this`, so a detached `next` cannot
            // outlive it.
            var this: c.napi_value = null;
            try env.check(c.napi_get_cb_info(env.raw, info, null, null, &this, null));
            var tagged = false;
            if (try env.typeOf(this) == .object) try env.check(c.napi_check_object_type_tag(env.raw, this, &type_tag, &tagged));
            if (!tagged) return env.throw(.type_error, "next() called on an incompatible receiver", .{});
            var raw: ?*anyopaque = null;
            try env.check(c.napi_unwrap(env.raw, this, &raw));
            const box: *Box = @ptrCast(@alignCast(raw.?));

            var arena: std.heap.ArenaAllocator = .init(config.allocator);
            defer arena.deinit();

            const result = try env.createObject();
            var value: c.napi_value = try env.getUndefined();
            if (!box.done) {
                const produced = if (wants_allocator) box.state.next(arena.allocator()) else box.state.next();
                const maybe_item: ?ItemType = if (@typeInfo(@TypeOf(produced)) == .error_union) produced catch |err| {
                    box.done = true;
                    return err;
                } else produced;
                if (maybe_item) |item| value = try convert.toJs(env, item) else box.done = true;
            }
            var done: c.napi_value = null;
            try env.check(c.napi_get_boolean(env.raw, box.done, &done));
            try env.check(c.napi_set_named_property(env.raw, result, "value", value));
            try env.check(c.napi_set_named_property(env.raw, result, "done", done));
            return result;
        }
    };
}
