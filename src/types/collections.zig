//! `Record(T)` and `Map(K, V)`: dictionaries as entry slices.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("napi-sys");
const convert = @import("../convert/convert.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;

/// A plain JS object used as a string-keyed dictionary: `Record<string, T>`.
/// Only own enumerable string keys are read.
pub fn Record(comptime T: type) type {
    return struct {
        entries: []const Entry,

        const Self = @This();
        pub const Entry = struct { key: []const u8, value: T };
        pub const napi_ts = .{ .record = T };

        pub fn fromNapi(env: Env, raw: c.napi_value, arena: Allocator) Error!Self {
            if (try env.typeOf(raw) != .object) return env.throw(.type_error, "expected an object", .{});
            // Own enumerable string keys, as `Object.keys` lists them
            // (napi_get_property_names would add inherited ones).
            var keys: c.napi_value = null;
            try env.check(c.napi_get_all_property_names(
                env.raw,
                raw,
                .own_only,
                c.napi_key_enumerable | c.napi_key_skip_symbols,
                .numbers_to_strings,
                &keys,
            ));
            var len: u32 = 0;
            try env.check(c.napi_get_array_length(env.raw, keys, &len));
            const entries = try arena.alloc(Entry, len);
            for (entries, 0..) |*entry, i| {
                var key: c.napi_value = null;
                try env.check(c.napi_get_element(env.raw, keys, @intCast(i), &key));
                // (Index-like keys should already be strings; not every
                // runtime converts them.)
                try env.check(c.napi_coerce_to_string(env.raw, key, &key));
                var value: c.napi_value = null;
                try env.check(c.napi_get_property(env.raw, raw, key, &value));
                const name = try convert.fromJs([]const u8, env, key, arena);
                entry.* = .{
                    .key = name,
                    .value = convert.fromJs(T, env, value, arena) catch |err| return convert.atPath(env, err, .{ .field = name }),
                };
            }
            return .{ .entries = entries };
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            const result = try env.createObject();
            for (self.entries) |entry| {
                const key = try env.createString(entry.key);
                const value = try convert.toJs(env, entry.value);
                try env.check(c.napi_set_property(env.raw, result, key, value));
            }
            return result;
        }

        pub fn get(self: Self, key: []const u8) ?T {
            for (self.entries) |entry| {
                if (std.mem.eql(u8, entry.key, key)) return entry.value;
            }
            return null;
        }
    };
}

/// A JS `Map<K, V>`, as a slice of entries in insertion order.
pub fn Map(comptime K: type, comptime V: type) type {
    return struct {
        entries: []const Entry,

        const Self = @This();
        pub const Entry = struct { key: K, value: V };
        pub const napi_ts = .{ .map = .{ K, V } };

        pub fn fromNapi(env: Env, raw: c.napi_value, arena: Allocator) Error!Self {
            const global: Value = .{ .env = env, .raw = try env.getGlobal() };
            const map_ctor = try global.get("Map");
            var is_map = false;
            if (try env.typeOf(raw) == .object) try env.check(c.napi_instanceof(env.raw, raw, map_ctor.raw, &is_map));
            if (!is_map) return env.throw(.type_error, "expected a Map", .{});
            // Array.from(map) -> [[key, value], ...]
            const array_ctor = try global.get("Array");
            const pairs = try (try array_ctor.get("from")).call(array_ctor, .{Value{ .env = env, .raw = raw }});
            const entries = try arena.alloc(Entry, try pairs.len());
            for (entries, 0..) |*entry, i| {
                const pair = try pairs.at(@intCast(i));
                const key = try pair.at(0);
                entry.* = .{
                    .key = key.as(K, arena) catch |err| return convert.atPath(env, err, .{ .map_key = i }),
                    .value = (try pair.at(1)).as(V, arena) catch |err| return convert.atPath(env, err, .{ .map_value = .{ .key = key.raw, .entry = i } }),
                };
            }
            return .{ .entries = entries };
        }

        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            const global: Value = .{ .env = env, .raw = try env.getGlobal() };
            const map_ctor = try global.get("Map");
            var result: c.napi_value = null;
            try env.check(c.napi_new_instance(env.raw, map_ctor.raw, 0, null, &result));
            const map: Value = .{ .env = env, .raw = result };
            const set = try map.get("set");
            for (self.entries) |entry| _ = try set.call(map, .{ entry.key, entry.value });
            return result;
        }
    };
}
