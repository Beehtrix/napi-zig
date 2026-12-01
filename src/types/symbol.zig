//! `Symbol`: a JS symbol.
//!
//!     pub fn tag(env: napi.Env, object: napi.Value) !void {
//!         const key = try napi.Symbol.create(env, "napi-zig.tag");
//!         try object.setProperty(key, true);
//!     }
//!
//! Symbols are also how JS protocols are named: `Symbol.wellKnown(env,
//! .iterator)` is `Symbol.iterator`, usable as a property key with
//! `Value.getProperty` / `Value.setProperty`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;

pub const Symbol = struct {
    env: Env,
    raw: c.napi_value,

    pub const napi_ts = .{ .literal = "symbol" };

    /// The symbols the language itself defines as static properties of `Symbol`.
    pub const WellKnown = enum {
        iterator,
        async_iterator,
        has_instance,
        to_primitive,
        to_string_tag,
        species,
        is_concat_spreadable,
        match,
        match_all,
        replace,
        search,
        split,
        unscopables,
        /// `Symbol.dispose` / `Symbol.asyncDispose` (explicit resource
        /// management; not in every runtime). (1.8)
        dispose,
        async_dispose,

        pub fn propertyName(self: WellKnown) [:0]const u8 {
            return switch (self) {
                .iterator => "iterator",
                .async_iterator => "asyncIterator",
                .has_instance => "hasInstance",
                .to_primitive => "toPrimitive",
                .to_string_tag => "toStringTag",
                .species => "species",
                .is_concat_spreadable => "isConcatSpreadable",
                .match => "match",
                .match_all => "matchAll",
                .replace => "replace",
                .search => "search",
                .split => "split",
                .unscopables => "unscopables",
                .dispose => "dispose",
                .async_dispose => "asyncDispose",
            };
        }
    };

    /// Converting from JS never allocates (see `napi.Function.call`).
    pub const napi_no_arena = true;

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) Error!Symbol {
        if (try env.typeOf(raw) != .symbol) return env.throw(.type_error, "expected a symbol", .{});
        return .{ .env = env, .raw = raw };
    }

    pub fn toNapi(self: Symbol, _: Env) Error!c.napi_value {
        return self.raw;
    }

    /// `Symbol(description)`: a new, unique symbol.
    pub fn create(env: Env, text: ?[]const u8) Error!Symbol {
        const js_text: c.napi_value = if (text) |t| try env.createString(t) else null;
        var result: c.napi_value = null;
        try env.check(c.napi_create_symbol(env.raw, js_text, &result));
        return .{ .env = env, .raw = result };
    }

    /// `Symbol.for(key)`: the symbol registered under `key`, shared by the
    /// whole runtime (created on first use).
    pub fn forKey(env: Env, key: []const u8) Error!Symbol {
        const ctor = try constructor(env);
        const result = try (try ctor.get("for")).call(ctor, .{key});
        return .{ .env = env, .raw = result.raw };
    }

    /// `Symbol.iterator`, `Symbol.asyncIterator`, ...
    pub fn wellKnown(env: Env, which: WellKnown) Error!Symbol {
        const result = try (try constructor(env)).get(which.propertyName());
        return .{ .env = env, .raw = result.raw };
    }

    /// `symbol.description`, or null for a symbol created without one.
    pub fn description(self: Symbol, arena: Allocator) Error!?[]const u8 {
        return (try self.value().get("description")).as(?[]const u8, arena);
    }

    pub fn value(self: Symbol) Value {
        return .{ .env = self.env, .raw = self.raw };
    }

    fn constructor(env: Env) Error!Value {
        const global: Value = .{ .env = env, .raw = try env.getGlobal() };
        return global.get("Symbol");
    }
};
