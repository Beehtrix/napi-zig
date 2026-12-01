//! `External(T)`: a native value handed to JS as an opaque handle.
//!
//!     const Cursor = struct { pos: usize, pub fn deinit(self: *Cursor) void { ... } };
//!
//!     pub fn open() napi.External(Cursor) {
//!         return .init(.{ .pos = 0 });                 // JS owns it from here
//!     }
//!     pub fn advance(cursor: napi.External(Cursor)) usize {
//!         cursor.ptr.pos += 1;                         // the same memory every call
//!         return cursor.ptr.pos;
//!     }
//!
//! The JS value is a Node-API external: it has no properties or prototype
//! and JS can only pass it back. It is type-tagged with `T` and the addon
//! (its name, 1.13), so an external of another type, one made by another
//! addon (even for a type of the same name) or by `napi_create_external`
//! is refused with a `TypeError` instead of being reinterpreted. When the
//! handle is garbage collected, `T.deinit` runs (if declared; it may take a
//! `napi.Env`) and the memory is freed. TypeScript sees a branded type
//! (`ExternalObject<'Cursor'>`), so externals of different types do not mix
//! there either.
//!
//! `ptr` is valid while JS holds the handle: during the call that received
//! it, or longer if the handle is kept alive (e.g. by a `napi.Ref`). Use a
//! class instead when JS should see methods or properties. (1.8)

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

pub fn External(comptime T: type) type {
    return struct {
        ptr: *T,
        /// The JS handle, when the value came from JS (valid during that
        /// call); null for one made by `init` and not handed over yet.
        raw: c.napi_value = null,

        const Self = @This();
        const name = convert.shortName(T);
        pub const napi_ts = .{ .literal = "ExternalObject<'" ++ name ++ "'>" };
        pub const napi_external = T;

        /// What identifies externals of `T` made by this addon: `T`'s
        /// type name, and from 1.13 the addon's (`config.image_id`), so
        /// that two addons with a type of the same name refuse each
        /// other's handles.
        pub const tag: c.napi_type_tag = config.typeTag(0x6e6170692d657874, @typeName(T)); // "napi-ext"

        /// Moves `value` to the heap, for returning to JS. If it is never
        /// returned, release it with `deinit`.
        pub fn init(value: T) Self {
            const ptr = config.allocator.create(T) catch @panic("napi.External: out of memory");
            ptr.* = value;
            return .{ .ptr = ptr };
        }

        /// `init` that reports running out of memory.
        pub fn create(value: T) Allocator.Error!Self {
            const ptr = try config.allocator.create(T);
            ptr.* = value;
            return .{ .ptr = ptr };
        }

        /// Frees a value made by `init` that was not handed to JS.
        pub fn deinit(self: Self, env: Env) void {
            std.debug.assert(self.raw == null);
            destroy(env, self.ptr);
        }

        /// Converting from JS never allocates (see `napi.Function.call`).
        pub const napi_no_arena = true;

        pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Self {
            if (try env.typeOf(raw) == .external) {
                var ours = false;
                if (c.napi_check_object_type_tag(env.raw, raw, &tag, &ours) == .ok and ours) {
                    var data: ?*anyopaque = null;
                    try env.check(c.napi_get_value_external(env.raw, raw, &data));
                    return .{ .ptr = @ptrCast(@alignCast(data.?)), .raw = raw };
                }
            }
            return env.throw(.type_error, "expected an External({s})", .{name});
        }

        /// A value from JS is returned as the same handle; one made by
        /// `init` becomes a new handle that owns it.
        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            if (self.raw) |raw| return raw;
            var result: c.napi_value = null;
            const status = c.napi_create_external(env.raw, self.ptr, &finalize, null, &result);
            if (status != .ok) {
                destroy(env, self.ptr);
                try env.check(status);
            }
            // (Owned by JS from here: a failure leaves an untagged
            // external, freed by its finalizer.)
            try env.check(c.napi_type_tag_object(env.raw, result, &tag));
            return result;
        }

        /// For the binding layer: a value made by `init` that never reached
        /// JS (a later conversion failed) is freed.
        pub fn napiAbandon(self: Self, env: Env) void {
            if (self.raw == null) destroy(env, self.ptr);
        }

        fn destroy(env: Env, ptr: *T) void {
            if (comptime @typeInfo(T) == .@"struct" or @typeInfo(T) == .@"union" or @typeInfo(T) == .@"enum") {
                if (@hasDecl(T, "deinit")) {
                    if (@typeInfo(@TypeOf(T.deinit)).@"fn".param_types.len == 2) ptr.deinit(env) else ptr.deinit();
                }
            }
            config.allocator.destroy(ptr);
        }

        fn finalize(raw_env: c.napi_env, data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            destroy(.{ .raw = raw_env }, @ptrCast(@alignCast(data.?)));
        }
    };
}
