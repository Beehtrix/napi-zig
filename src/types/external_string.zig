//! `ExternalString(T)`: a string result that JS uses in place, without
//! copying it into the JS heap.
//!
//!     pub fn banner() !napi.ExternalString(u8) {
//!         const text = try napi.allocator.dupe(u8, "...megabytes of Latin-1...");
//!         return .{ .data = text, .allocator = napi.allocator };
//!     }
//!
//! `ExternalString(u8)` holds **Latin-1** (one byte per character, not
//! UTF-8), `ExternalString(u16)` holds UTF-16 - the two layouts JS engines
//! use internally. `data` must come from `allocator` and stay untouched; it
//! is freed when the JS string is garbage collected.
//!
//! This needs Node-API 10 (Node.js 22.14 / 23.6 and later). The function is
//! only used when the addon declares that version (`.napi_version = 10` in
//! `addAddon`) or binds dynamically and finds it in the host; otherwise, and
//! whenever the engine declines (it does for short strings), the string is
//! copied and the memory freed at once. Either way JS sees the same string.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

pub fn ExternalString(comptime T: type) type {
    if (T != u8 and T != u16) @compileError("napi.ExternalString(u8) is Latin-1, napi.ExternalString(u16) is UTF-16");
    const name = if (T == u8) "node_api_create_external_string_latin1" else "node_api_create_external_string_utf16";

    return struct {
        data: []T,
        allocator: Allocator,

        const Self = @This();
        pub const napi_ts = .{ .literal = "string" };

        const Owner = struct {
            data: []T,
            allocator: Allocator,

            fn finalize(_: c.napi_env, _: ?*anyopaque, hint: ?*anyopaque) callconv(.c) void {
                const owner: *Owner = @ptrCast(@alignCast(hint.?));
                const allocator = owner.allocator;
                allocator.free(owner.data);
                allocator.destroy(owner);
            }
        };

        /// Whether the host can take strings without copying.
        pub fn supported() bool {
            if (config.is_wasm) return false; // wasm memory is not addressable by the engine
            if (config.dynamic_host) return c.isAvailable(name);
            // Declared by the addon; on Windows (delay-loaded) also checked
            // against the host, which binds nothing up front.
            return config.napi_version >= 10 and c.isAvailable(name);
        }

        /// Frees `data` when the string never reached JS (an aborted
        /// `Async` result, 1.13).
        pub fn napiAbandon(self: Self, _: Env) void {
            self.allocator.free(self.data);
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            var result: c.napi_value = null;
            if (self.data.len != 0 and supported()) external: {
                const owner = self.allocator.create(Owner) catch break :external;
                owner.* = .{ .data = self.data, .allocator = self.allocator };
                var copied = false;
                const status = if (T == u8)
                    c.node_api_create_external_string_latin1(env.raw, self.data.ptr, self.data.len, &Owner.finalize, owner, &result, &copied)
                else
                    c.node_api_create_external_string_utf16(env.raw, self.data.ptr, self.data.len, &Owner.finalize, owner, &result, &copied);
                // Not adopted (an error, or the engine chose to copy): the
                // memory is still ours to release.
                if (status != .ok or copied) Owner.finalize(null, null, owner);
                try env.check(status);
                return result;
            }
            defer self.allocator.free(self.data);
            const status = if (T == u8)
                c.napi_create_string_latin1(env.raw, self.data.ptr, self.data.len, &result)
            else
                c.napi_create_string_utf16(env.raw, self.data.ptr, self.data.len, &result);
            try env.check(status);
            return result;
        }
    };
}
