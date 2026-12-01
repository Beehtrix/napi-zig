//! `Typed(T, ts)`: a value converted exactly like `T`, spelled `ts` in the
//! generated TypeScript.
//!
//!     /// Any JSON value, unconverted.
//!     pub fn inspect(v: napi.Typed(napi.Value, "string | number | Uint8Array")) ![]const u8 { ... v.value ... }
//!
//!     /// A string the JS side should only ever pass in a known shape.
//!     pub fn route(path: napi.Typed([]const u8, "`/${string}`")) void { ... path.value ... }
//!
//! The main use is `napi.Value` (otherwise `unknown`) and types with custom
//! conversions, whose JS shape napi-zig cannot know, but any convertible
//! type can be narrowed - or widened - this way. Names of other declarations
//! of the addon (interfaces, classes, aliases) and global TypeScript types
//! may be used in `ts`, and a `Typed` declared as a pub constant of the root
//! file becomes a type alias of its own:
//!
//!     pub const Primitive = napi.Typed(napi.Value, "string | number | boolean");
//!     // index.d.ts: export type Primitive = string | number | boolean
//!
//! napi-zig does not check that the two agree: `ts` is a promise made to
//! TypeScript users. (1.3)

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

pub fn Typed(comptime T: type, comptime ts: []const u8) type {
    return struct {
        value: T,

        const Self = @This();
        pub const napi_ts = .{ .literal = ts };
        /// Exported under a name (`pub const Json = napi.Typed(...)`), it is
        /// a TypeScript type alias, and signatures refer to it by name.
        pub const napi_typed = true;
        /// Converts like `T`, so it allocates when `T` does.
        pub const napi_no_arena = !@import("js_function.zig").needsArena(T);

        pub fn fromNapi(env: Env, raw: c.napi_value, arena: Allocator) Error!Self {
            return .{ .value = try convert.fromJs(T, env, raw, arena) };
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            return convert.toJs(env, self.value);
        }

        /// Releases what `T` holds if the call is abandoned (see
        /// `napiAbandon` on e.g. `ThreadsafeFunction`).
        pub fn napiAbandon(self: Self, env: Env) void {
            if (comptime convert.hasHook(T, "napiAbandon")) self.value.napiAbandon(env);
        }
    };
}
