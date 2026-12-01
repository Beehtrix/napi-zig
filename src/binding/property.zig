//! Classes and properties defined at run time (1.10).
//!
//! The declarative path (a pub struct is a class) covers classes known at
//! compile time. When the members are only known at run time - a class per
//! schema, accessors over data the addon builds as it runs, getters added
//! to an instance in its constructor - define them from a list of
//! `napi.Property`:
//!
//!     fn construct(this: napi.This, start: i32) !void {
//!         try this.value.set("count", start);
//!     }
//!
//!     fn read(counter: *const Cell, this: napi.This) !i32 { ... }   // bound to a *Cell
//!
//!     pub fn makeClass(env: napi.Env, name: []const u8) !napi.Value {
//!         const cell = try napi.bind(env, Cell{ .scale = 2 });       // owned by the env
//!         return napi.defineClass(env, name, construct, &[_]napi.Property{
//!             .method("describe", describe, null),
//!             .accessor("scaled", read, null, cell),
//!             .value("kind", try env.createString("cell")),
//!         });
//!     }
//!
//! Every function is converted like an export (arguments, injected `Env` /
//! `Allocator` / `napi.This`, errors, `napi.Async` results). A function
//! may be bound to data: with a `*D` (from `napi.bind`) as the property's
//! data, its first parameter is that `*D` / `*const D` - a closure. The
//! data belongs to the env and is released (`D.deinit`, if any) when the
//! env is torn down, never on garbage collection: JS can keep a method or
//! an accessor taken off a prototype after the class is gone. So bind data
//! once and share it, rather than per call in a hot path.

const std = @import("std");
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const function = @import("function.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;
const Symbol = @import("../types/symbol.zig").Symbol;

/// A property defined at run time, for `defineClass` and
/// `defineProperties`: a method, an accessor or a value, keyed by a string
/// or a symbol.
pub const Property = struct {
    key: Key,
    call: c.napi_callback = null,
    get: c.napi_callback = null,
    set: c.napi_callback = null,
    raw_value: c.napi_value = null,
    data: ?*anyopaque = null,
    attributes: c.napi_property_attributes,

    pub const Key = union(enum) {
        name: []const u8,
        /// A symbol, or any JS value used as a key.
        value: c.napi_value,
    };

    /// The attributes a property can be given with `with`; `static` puts
    /// a member of a class on the constructor instead of the prototype.
    pub const Attributes = struct {
        writable: ?bool = null,
        enumerable: ?bool = null,
        configurable: ?bool = null,
        static: ?bool = null,
    };

    /// A method: `func` converted like an exported function (`napi.This`
    /// for the receiver). With `data` (a `*D` from `napi.bind`, or `null`),
    /// `func` takes it first. Writable and configurable, not enumerable.
    pub fn method(key: anytype, comptime func: anytype, data: anytype) Property {
        const Bound = BoundType(@TypeOf(data));
        comptime function.validateBound("method", @TypeOf(func), null, Bound, null);
        return .{
            .key = toKey(key),
            .call = function.boundCallback(func, null, Bound),
            .data = erase(data),
            .attributes = c.napi_default_method,
        };
    }

    /// An accessor: `get` (no JS argument) and `set` (one), either may be
    /// `null`; both are bound to `data` if it is not `null`. Enumerable and
    /// configurable.
    pub fn accessor(key: anytype, comptime get: anytype, comptime set: anytype, data: anytype) Property {
        const Bound = BoundType(@TypeOf(data));
        const has_get = @TypeOf(get) != @TypeOf(null);
        const has_set = @TypeOf(set) != @TypeOf(null);
        if (!has_get and !has_set) @compileError("napi: an accessor needs a getter, a setter or both");
        if (has_get) comptime function.validateBound("getter", @TypeOf(get), null, Bound, null);
        if (has_set) comptime function.validateBound("setter", @TypeOf(set), null, Bound, null);
        return .{
            .key = toKey(key),
            .get = if (has_get) function.boundCallback(get, null, Bound) else null,
            .set = if (has_set) function.boundCallback(set, null, Bound) else null,
            .data = erase(data),
            .attributes = c.napi_enumerable | c.napi_configurable,
        };
    }

    /// A data property holding `v` (a `napi.Value` or a raw `napi_value`):
    /// writable, enumerable and configurable.
    pub fn value(key: anytype, v: anytype) Property {
        const raw: c.napi_value = if (@TypeOf(v) == Value) v.raw else v;
        return .{ .key = toKey(key), .raw_value = raw, .attributes = c.napi_default_jsproperty };
    }

    /// The same property with other attributes.
    pub fn with(self: Property, attributes: Attributes) Property {
        var out = self;
        inline for (.{ .{ "writable", c.napi_writable }, .{ "enumerable", c.napi_enumerable }, .{ "configurable", c.napi_configurable }, .{ "static", c.napi_static } }) |pair| {
            if (@field(attributes, pair[0])) |on| {
                if (on) out.attributes |= pair[1] else out.attributes &= ~@as(c.napi_property_attributes, pair[1]);
            }
        }
        return out;
    }

    fn toKey(key: anytype) Key {
        const K = @TypeOf(key);
        if (K == Symbol or K == Value) return .{ .value = key.raw };
        if (K == c.napi_value) return .{ .value = key };
        const name: []const u8 = key;
        return .{ .name = name };
    }

    fn descriptor(self: Property, env: Env) Error!c.napi_property_descriptor {
        return .{
            .name = switch (self.key) {
                .name => |n| try env.createString(n),
                .value => |v| v,
            },
            .method = self.call,
            .getter = self.get,
            .setter = self.set,
            .value = self.raw_value,
            .attributes = self.attributes,
            .data = self.data,
        };
    }
};

/// `D` for a `*D` / `*const D`, null for `null`.
fn BoundType(comptime Data: type) ?type {
    if (Data == @TypeOf(null)) return null;
    return switch (@typeInfo(Data)) {
        .pointer => |p| if (p.size == .one) p.child else @compileError("napi: the data of a property is a '*T' from napi.bind or null, not '" ++ @typeName(Data) ++ "'"),
        else => @compileError("napi: the data of a property is a '*T' from napi.bind or null, not '" ++ @typeName(Data) ++ "'"),
    };
}

fn erase(data: anytype) ?*anyopaque {
    if (@TypeOf(data) == @TypeOf(null)) return null;
    return @ptrCast(@constCast(data));
}

/// Moves `data` into memory owned by `env`, for the functions of run-time
/// properties to be bound to (a closure's captures). It lives until the
/// env is torn down, then `deinit(self: *D)` (or `deinit(self: *D, env)`)
/// runs if `D` has one, once, however many properties share it.
pub fn bind(env: Env, data: anytype) Error!*@TypeOf(data) {
    const D = @TypeOf(data);
    const Box = BoundBox(D);
    const box = try config.allocator.create(Box);
    box.* = .{ .value = data, .env = env };
    env.addCleanupHook(box, Box.release) catch |err| {
        config.allocator.destroy(box);
        return err;
    };
    return &box.value;
}

fn BoundBox(comptime D: type) type {
    return struct {
        value: D,
        env: Env,

        fn release(box: *@This()) void {
            if (@hasDecl(D, "deinit")) {
                if (@typeInfo(@TypeOf(D.deinit)).@"fn".param_types.len == 2) box.value.deinit(box.env) else box.value.deinit();
            }
            config.allocator.destroy(box);
        }
    };
}

/// A class defined at run time (napi-rs: `Env::define_class`): `name`,
/// a constructor converted like an exported function (it gets the new
/// object as `napi.This`; a returned object replaces it, as in JS) and
/// the members: instance methods and accessors on the prototype, `static`
/// ones on the constructor. Returns the constructor.
pub fn defineClass(env: Env, name: []const u8, comptime constructor: anytype, properties: []const Property) Error!Value {
    comptime function.validate("constructor of a run-time class", @TypeOf(constructor), null, null);
    var stack: [16]c.napi_property_descriptor = undefined;
    const descs = if (properties.len <= stack.len) stack[0..properties.len] else try config.allocator.alloc(c.napi_property_descriptor, properties.len);
    defer if (properties.len > stack.len) config.allocator.free(descs);
    for (properties, descs) |p, *d| d.* = try p.descriptor(env);
    var result: c.napi_value = null;
    try env.check(c.napi_define_class(env.raw, name.ptr, name.len, function.callback(constructor, null), null, descs.len, descs.ptr, &result));
    return .{ .env = env, .raw = result };
}

/// Defines `properties` on `object` (napi-rs: `Object::define_properties`),
/// e.g. accessors added to an instance in its constructor.
pub fn defineProperties(object: Value, properties: []const Property) Error!void {
    const env = object.env;
    var stack: [16]c.napi_property_descriptor = undefined;
    const descs = if (properties.len <= stack.len) stack[0..properties.len] else try config.allocator.alloc(c.napi_property_descriptor, properties.len);
    defer if (properties.len > stack.len) config.allocator.free(descs);
    for (properties, descs) |p, *d| d.* = try p.descriptor(env);
    try env.check(c.napi_define_properties(env.raw, object.raw, descs.len, descs.ptr));
}
