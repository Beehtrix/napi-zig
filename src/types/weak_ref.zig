//! `WeakRef`: a reference that does not keep its target alive.
//!
//!     var listener: ?napi.WeakRef = null;
//!
//!     pub fn remember(target: napi.WeakRef) void { listener = target; }
//!
//!     pub fn poke(env: napi.Env) !bool {
//!         const target = try (listener orelse return false).deref(env) orelse return false; // collected
//!         _ = try (try target.get("onPoke")).call(target, .{});
//!         return true;
//!     }
//!
//! Use it to observe or call back into an object without extending its
//! lifetime (caches, observers, parent links). The counterpart that does
//! keep the target alive is `napi.Ref` (any value) or `napi.Reference(T)`
//! (class instances).

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;
const derefWeak = @import("../core/value.zig").derefWeak;

pub const WeakRef = struct {
    raw: c.napi_ref,

    pub const napi_ts = .{ .literal = "object" };

    /// Only objects and functions can be referenced weakly.
    pub fn init(target: Value) Error!WeakRef {
        const env = target.env;
        const t = try env.typeOf(target.raw);
        if (t != .object and t != .function) {
            return env.throw(.type_error, "a weak reference needs an object or a function", .{});
        }
        var result: c.napi_ref = null;
        try env.check(c.napi_create_reference(env.raw, target.raw, 0, &result));
        return .{ .raw = result };
    }

    /// Converting from JS never allocates (see `napi.Function.call`).
    pub const napi_no_arena = true;

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!WeakRef {
        return init(.{ .env = env, .raw = raw });
    }

    /// The target, or null once it has been garbage collected. The returned
    /// value is a normal (strong) handle for the rest of the current call.
    pub fn deref(self: WeakRef, env: Env) Error!?Value {
        const result = derefWeak(env, self.raw) orelse return null;
        return .{ .env = env, .raw = result };
    }

    /// Releases the reference itself (not the target). JS thread only.
    pub fn deinit(self: WeakRef, env: Env) void {
        _ = c.napi_delete_reference(env.raw, self.raw);
    }

    pub fn napiAbandon(self: WeakRef, env: Env) void {
        self.deinit(env);
    }
};
