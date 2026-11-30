//! Structs as JS classes.
//!
//! A struct is exported as a class when it has fields (or an `init`) and at
//! least one pub fn. Override the choice with
//! `pub const napi_kind = .object;` or `.class`.
//!
//!   - `pub fn init(...) T` / `!T`          -> `constructor(...)`
//!   - pub fns taking `T`, `*T`, `*const T` -> methods
//!   - other pub fns                        -> static methods
//!   - fields                               -> accessor properties
//!   - `pub const napi_accessors = .{ .area = .{ .get = getArea, .set = setArea } };`
//!                                          -> computed properties
//!   - `pub const napi_extends = Base;`     -> `class T extends Base` (see below)
//!   - `pub fn deinit(self: *T) void`       -> called when the object is collected
//!     (it may also take a `napi.Env`)
//!
//! ## Inheritance by composition
//!
//! Zig has no inheritance, so a derived class *embeds* its base:
//!
//!     pub const Dog = struct {
//!         pub const napi_extends = Animal;
//!         animal: Animal,      // exactly one field of the base type
//!         ...
//!     };
//!
//! In JS `Dog.prototype` inherits from `Animal.prototype`, `dog instanceof
//! Animal` holds, and base methods called on a `Dog` receive a pointer to
//! the embedded `Animal`. A `Dog` is accepted wherever an `*Animal` is
//! expected. The derived `init` builds the whole struct, base included.

const std = @import("std");
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const function = @import("function.zig");
const naming = @import("../core/naming.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

pub const Kind = enum { object, class };

/// Decl names that have a meaning to napi-zig and are never exported as methods.
pub const reserved_decls = [_][]const u8{ "init", "deinit", "fromNapi", "toNapi" };

pub fn isReserved(comptime name: []const u8) bool {
    for (reserved_decls) |r| if (std.mem.eql(u8, r, name)) return true;
    return std.mem.startsWith(u8, name, "napi_");
}

pub fn isClass(comptime T: type) bool {
    const s = switch (@typeInfo(T)) {
        .@"struct" => |s| s,
        else => return false,
    };
    if (s.is_tuple) return false;
    if (@hasDecl(T, "fromNapi") or @hasDecl(T, "toNapi")) return false;
    if (@hasDecl(T, "napi_kind")) return @as(Kind, T.napi_kind) == .class;
    if (s.field_names.len == 0 and !@hasDecl(T, "init")) return false;
    for (s.decl_names) |name| {
        if (@typeInfo(@TypeOf(@field(T, name))) == .@"fn") return true;
    }
    return false;
}

pub const MemberKind = enum { method, static_method, skip };

pub fn memberKind(comptime T: type, comptime name: []const u8) MemberKind {
    if (isReserved(name)) return .skip;
    const D = @TypeOf(@field(T, name));
    const info = switch (@typeInfo(D)) {
        .@"fn" => |f| f,
        else => return .skip,
    };
    if (info.is_generic) return .skip;
    if (info.param_types.len > 0 and function.isSelfType(info.param_types[0].?, T)) return .method;
    return .static_method;
}

pub const FieldAccess = enum { none, read_only, read_write };

pub fn fieldAccess(comptime T: type, comptime name: []const u8, comptime F: type) FieldAccess {
    if (name.len > 0 and name[0] == '_') return .none;
    if (baseOf(T)) |B| {
        // The embedded base is reached through inheritance, not as a property.
        if (F == B) return .none;
    }
    if (hasAccessor(T, naming.jsName(name))) return .none;
    if (!convert.isSupported(F)) return .none;
    return if (convert.isPlainData(F)) .read_write else .read_only;
}

/// The name of the first pub declaration of `Root` that is `T`, if any.
pub fn exportName(comptime Root: type, comptime T: type) ?[:0]const u8 {
    for (@typeInfo(Root).@"struct".decl_names) |name| {
        if (@TypeOf(@field(Root, name)) != type) continue;
        if (@field(Root, name) == T) return name;
    }
    return null;
}

/// The declared base class of `T`, if any.
pub fn baseOf(comptime T: type) ?type {
    if (!@hasDecl(T, "napi_extends")) return null;
    const B: type = T.napi_extends;
    if (!isClass(B)) @compileError("napi: " ++ @typeName(T) ++ ".napi_extends must name a class struct");
    _ = baseFieldName(T, B);
    return B;
}

fn baseFieldName(comptime T: type, comptime B: type) []const u8 {
    const s = @typeInfo(T).@"struct";
    var found: ?[]const u8 = null;
    for (s.field_names, s.field_types) |name, F| {
        if (F != B) continue;
        if (found != null) @compileError("napi: " ++ @typeName(T) ++ " extends " ++ @typeName(B) ++ " but has several fields of that type");
        found = name;
    }
    return found orelse @compileError("napi: " ++ @typeName(T) ++ " extends " ++ @typeName(B) ++
        ", so it must embed it: add a field of type " ++ @typeName(B));
}

/// Names of the computed properties declared in `napi_accessors`.
pub fn accessorNames(comptime T: type) []const [:0]const u8 {
    if (!@hasDecl(T, "napi_accessors")) return &.{};
    return @typeInfo(@TypeOf(T.napi_accessors)).@"struct".field_names;
}

pub fn hasAccessor(comptime T: type, comptime js_name: []const u8) bool {
    for (accessorNames(T)) |name| {
        if (std.mem.eql(u8, naming.jsName(name), js_name)) return true;
    }
    return false;
}

/// Names of the static properties declared in `napi_static_accessors`.
pub fn staticAccessorNames(comptime T: type) []const [:0]const u8 {
    if (!@hasDecl(T, "napi_static_accessors")) return &.{};
    return @typeInfo(@TypeOf(T.napi_static_accessors)).@"struct".field_names;
}

/// A static property: `get` takes no JS argument (it may take a
/// `napi.Env`), `set` takes the new value.
pub fn StaticAccessor(comptime T: type, comptime name: []const u8) type {
    return AccessorOf(T, name, @field(T.napi_static_accessors, name));
}

pub fn Accessor(comptime T: type, comptime name: []const u8) type {
    return AccessorOf(T, name, @field(T.napi_accessors, name));
}

fn AccessorOf(comptime T: type, comptime name: []const u8, comptime spec: anytype) type {
    const Spec = @TypeOf(spec);
    if (!@hasField(Spec, "get")) @compileError("napi: accessor '" ++ name ++ "' of " ++ @typeName(T) ++ " needs a .get function");
    return struct {
        pub const get = spec.get;
        pub const has_set = @hasField(Spec, "set");
        pub const set = if (has_set) spec.set else {};
        /// The property type: what the getter returns.
        pub const Type = function.Payload(@TypeOf(spec.get));
    };
}

/// Static description of a class, shared by every instance box. The chain
/// of `parent` links is what lets a derived instance be used as its base.
pub const ClassInfo = struct {
    name: []const u8,
    parent: ?*const ClassInfo,
    /// Offset of the embedded base inside this class's struct.
    parent_offset: usize,
    /// Where the struct sits relative to the box header. (Zig is free to
    /// order the two fields either way, so this may be negative.)
    value_delta: isize,
};

/// Whether the receiver of a method or accessor has to be type-checked by
/// napi-zig. V8 under Node.js and Electron checks it before the callback
/// runs; Bun, Deno and emnapi call the callback with any `this`, which may
/// even be an object wrapped by another addon. Starts out safe; module
/// registration clears it on hosts known to check. (A process-wide flag:
/// every env of a process runs on the same host.)
pub var check_receivers: std.atomic.Value(bool) = .init(true);

/// What `napi_wrap` actually stores: a header followed by the struct.
const Header = struct {
    info: *const ClassInfo,
};

/// One tag for every object wrapped by this build of napi-zig; the class is
/// then identified through the header. (A foreign object never has the tag.)
const box_tag: c.napi_type_tag = .{
    .lower = 0x6e6170692d7a6967, // "napi-zig"
    .upper = std.hash.Wyhash.hash(1, @typeName(Header) ++ @typeName(ClassInfo)),
};

pub fn Class(comptime T: type) type {
    if (!isClass(T)) @compileError("napi: '" ++ @typeName(T) ++ "' is not a class (it needs fields and at least one pub fn)");

    return struct {
        pub const js_name = convert.shortName(T);
        pub const Base: ?type = baseOf(T);

        const Box = struct {
            header: Header,
            value: T,
        };

        pub const info: ClassInfo = .{
            .name = js_name,
            .parent = if (Base) |B| &Class(B).info else null,
            .parent_offset = if (Base) |B| @offsetOf(T, baseFieldName(T, B)) else 0,
            .value_delta = @as(isize, @offsetOf(Box, "value")) - @as(isize, @offsetOf(Box, "header")),
        };

        /// Identifies this class in the per-env constructor table.
        const id: *const anyopaque = &info;

        const properties = blk: {
            @setEvalBranchQuota(1_000_000);
            var list: [propertyCount(T)]c.napi_property_descriptor = undefined;
            var n: usize = 0;
            // Own members first: they shadow inherited ones of the same name.
            var Owner: ?type = T;
            while (Owner) |O| : (Owner = baseOf(O)) {
                for (ownProperties(O)) |prop| {
                    if (prop.attributes & c.napi_static != 0 and O != T) continue;
                    var shadowed = false;
                    for (list[0..n]) |earlier| {
                        if (std.mem.orderZ(u8, earlier.utf8name.?, prop.utf8name.?) == .eq) shadowed = true;
                    }
                    if (shadowed) continue;
                    list[n] = prop;
                    n += 1;
                }
            }
            const final = list[0..n].*;
            break :blk final;
        };

        fn propertyCount(comptime O: type) usize {
            const s = @typeInfo(O).@"struct";
            const own = s.field_names.len + s.decl_names.len + accessorNames(O).len + staticAccessorNames(O).len;
            return own + if (baseOf(O)) |B| propertyCount(B) else 0;
        }

        /// Properties declared by `O` itself. Callbacks unwrap `this` as `O`,
        /// so they also work on instances of classes derived from `O`.
        fn ownProperties(comptime O: type) []const c.napi_property_descriptor {
            const s = @typeInfo(O).@"struct";
            var list: [s.field_names.len + s.decl_names.len + accessorNames(O).len + staticAccessorNames(O).len]c.napi_property_descriptor = undefined;
            var n: usize = 0;
            for (s.field_names, s.field_types) |name, F| {
                const access = fieldAccess(O, name, F);
                if (access == .none) continue;
                list[n] = .{
                    .utf8name = naming.jsName(name).ptr,
                    .getter = &FieldAccessor(O, name).get,
                    .setter = if (access == .read_write) &FieldAccessor(O, name).set else null,
                    .attributes = c.napi_enumerable | c.napi_configurable,
                };
                n += 1;
            }
            for (accessorNames(O)) |name| {
                const A = Accessor(O, name);
                list[n] = .{
                    .utf8name = naming.jsName(name).ptr,
                    .getter = function.callback(A.get, O),
                    .setter = if (A.has_set) function.callback(A.set, O) else null,
                    .attributes = c.napi_enumerable | c.napi_configurable,
                };
                n += 1;
            }
            for (staticAccessorNames(O)) |name| {
                const A = StaticAccessor(O, name);
                list[n] = .{
                    .utf8name = naming.jsName(name).ptr,
                    .getter = function.callback(A.get, null),
                    .setter = if (A.has_set) function.callback(A.set, null) else null,
                    .attributes = c.napi_enumerable | c.napi_configurable | c.napi_static,
                };
                n += 1;
            }
            for (s.decl_names) |name| {
                const kind = memberKind(O, name);
                if (kind == .skip) continue;
                list[n] = .{
                    .utf8name = naming.jsName(name).ptr,
                    .method = function.callback(@field(O, name), O),
                    .attributes = if (kind == .static_method)
                        c.napi_default_method | c.napi_static
                    else
                        c.napi_default_method,
                };
                n += 1;
            }
            const final = list[0..n].*;
            return &final;
        }

        /// Defines the class in `env` and returns its constructor.
        pub fn define(env: Env) Error!c.napi_value {
            return defineAs(env, js_name, null);
        }

        /// `define`, with the class (and its bases) named after the
        /// declarations of `Root` that export them. That is what names
        /// instances of generic types: `pub const IntStack = Stack(i32);`
        /// is the class `IntStack`.
        pub fn defineIn(env: Env, comptime Root: type) Error!c.napi_value {
            return defineAs(env, comptime exportName(Root, T) orelse js_name, Root);
        }

        /// The class's name in JS, for messages.
        fn displayName(env: Env) []const u8 {
            const data = env.instanceData() catch return js_name;
            return data.constructorName(id) orelse js_name;
        }

        fn defineAs(env: Env, comptime name: [:0]const u8, comptime Root: ?type) Error!c.napi_value {
            const data = try env.instanceData();
            if (data.findConstructor(id)) |known| {
                var ctor: c.napi_value = null;
                try env.check(c.napi_get_reference_value(env.raw, known, &ctor));
                return ctor;
            }
            var ctor: c.napi_value = null;
            try env.check(c.napi_define_class(
                env.raw,
                name.ptr,
                name.len,
                &construct,
                null,
                properties.len,
                &properties,
                &ctor,
            ));
            if (Base) |B| try inherit(env, ctor, try if (Root) |R| Class(B).defineIn(env, R) else Class(B).define(env));

            var ref: c.napi_ref = null;
            try env.check(c.napi_create_reference(env.raw, ctor, 1, &ref));
            errdefer _ = c.napi_delete_reference(env.raw, ref);
            try data.constructors.append(config.allocator, .{ .id = id, .ref = ref, .name = name });
            return ctor;
        }

        /// Links the prototype chains: instance members (for `instanceof`
        /// and overriding in JS subclasses) and static members.
        fn inherit(env: Env, ctor: c.napi_value, base_ctor: c.napi_value) Error!void {
            var object_ctor: c.napi_value = null;
            var set_prototype_of: c.napi_value = null;
            try env.check(c.napi_get_named_property(env.raw, try env.getGlobal(), "Object", &object_ctor));
            try env.check(c.napi_get_named_property(env.raw, object_ctor, "setPrototypeOf", &set_prototype_of));
            var proto: c.napi_value = null;
            var base_proto: c.napi_value = null;
            try env.check(c.napi_get_named_property(env.raw, ctor, "prototype", &proto));
            try env.check(c.napi_get_named_property(env.raw, base_ctor, "prototype", &base_proto));
            try env.check(c.napi_call_function(env.raw, object_ctor, set_prototype_of, 2, &[_]c.napi_value{ proto, base_proto }, null));
            try env.check(c.napi_call_function(env.raw, object_ctor, set_prototype_of, 2, &[_]c.napi_value{ ctor, base_ctor }, null));
        }

        /// Returns the native instance behind a JS object, or throws a
        /// `TypeError` if the object is not an instance of this class (or of
        /// a class derived from it).
        pub fn unwrap(env: Env, value: c.napi_value) Error!*T {
            // A non-object makes the check fail, which also means "not ours".
            var tagged = false;
            if (c.napi_check_object_type_tag(env.raw, value, &box_tag, &tagged) == .ok and tagged) {
                var raw: ?*anyopaque = null;
                try env.check(c.napi_unwrap(env.raw, value, &raw));
                const header: *Header = @ptrCast(@alignCast(raw.?));
                var current: ?*const ClassInfo = header.info;
                var address = @intFromPtr(header) +% @as(usize, @bitCast(header.info.value_delta));
                while (current) |class_info| : (current = class_info.parent) {
                    if (class_info == &info) return @ptrFromInt(address);
                    address += class_info.parent_offset;
                }
            }
            return env.throw(.type_error, "expected an instance of {s}", .{displayName(env)});
        }

        /// `unwrap` for the receiver of a method or accessor defined by
        /// `napi_define_class`. Under Node.js, V8 only lets those run on
        /// objects created by the class's own constructor (anything else is
        /// an "Illegal invocation" before native code is reached), so the
        /// type tag does not need to be checked again. Other hosts (Bun,
        /// Deno, emnapi) make no such promise; see `check_receivers`.
        pub fn unwrapThis(env: Env, this: c.napi_value) Error!*T {
            if (check_receivers.load(.monotonic)) return unwrap(env, this);
            var raw: ?*anyopaque = null;
            if (c.napi_unwrap(env.raw, this, &raw) == .ok) {
                if (raw) |pointer| {
                    const header: *Header = @ptrCast(@alignCast(pointer));
                    var current: ?*const ClassInfo = header.info;
                    var address = @intFromPtr(header) +% @as(usize, @bitCast(header.info.value_delta));
                    while (current) |class_info| : (current = class_info.parent) {
                        if (class_info == &info) return @ptrFromInt(address);
                        address += class_info.parent_offset;
                    }
                }
            }
            return env.throw(.type_error, "expected an instance of {s}", .{displayName(env)});
        }

        /// Moves a native value into a new JS instance of the class.
        pub fn wrapNew(env: Env, value: T) Error!c.napi_value {
            const data = try env.instanceData();
            const ref = data.findConstructor(id) orelse
                return env.throw(.@"error", "class {s} is not exported by this module", .{displayName(env)});
            var ctor: c.napi_value = null;
            try env.check(c.napi_get_reference_value(env.raw, ref, &ctor));

            const box = try config.allocator.create(Box);
            box.* = .{ .header = .{ .info = &info }, .value = value };
            data.pending_native = box;
            var instance: c.napi_value = null;
            const status = c.napi_new_instance(env.raw, ctor, 0, null, &instance);
            if (data.pending_native != null) {
                // The constructor never adopted the value.
                data.pending_native = null;
                destroy(env, box);
            }
            try env.check(status);
            return instance;
        }

        /// The JS object that wraps `ptr`, for returning an existing
        /// instance (e.g. `return self;` for chaining).
        pub fn existing(env: Env, ptr: *const T) Error!c.napi_value {
            const data = try env.instanceData();
            if (data.instances.get(@intFromPtr(ptr))) |ref| {
                var result: c.napi_value = null;
                try env.check(c.napi_get_reference_value(env.raw, ref, &result));
                if (result != null) return result;
            }
            return env.throw(.@"error", "the returned *{s} is not a live JS instance; return the struct by value to create one", .{displayName(env)});
        }

        /// Every address under which this box can be looked up: the value
        /// itself and each embedded base.
        fn forEachAddress(box: *Box, context: anytype, comptime visit: fn (@TypeOf(context), usize) void) void {
            var current: ?*const ClassInfo = &info;
            var address = @intFromPtr(&box.value);
            while (current) |class_info| : (current = class_info.parent) {
                visit(context, address);
                address += class_info.parent_offset;
            }
        }

        fn destroy(env: Env, box: *Box) void {
            deinitValue(T, env, &box.value);
            config.allocator.destroy(box);
        }

        /// Runs the most derived `deinit` there is: a class without one
        /// falls back to its base's.
        fn deinitValue(comptime O: type, env: Env, ptr: *O) void {
            if (@hasDecl(O, "deinit")) {
                if (@typeInfo(@TypeOf(O.deinit)).@"fn".param_types.len == 2) ptr.deinit(env) else ptr.deinit();
            } else if (baseOf(O)) |B| {
                deinitValue(B, env, &@field(ptr, baseFieldName(O, B)));
            }
        }

        fn finalize(raw_env: c.napi_env, raw: ?*anyopaque, hint: ?*anyopaque) callconv(.c) void {
            const env: Env = .{ .raw = raw_env };
            const header: *Header = @ptrCast(@alignCast(raw.?));
            const box: *Box = @alignCast(@fieldParentPtr("header", header));
            const data: *@import("../core/env.zig").InstanceData = @ptrCast(@alignCast(hint.?));
            const self_ref = data.instances.get(@intFromPtr(&box.value));
            forEachAddress(box, data, struct {
                fn remove(d: *@import("../core/env.zig").InstanceData, address: usize) void {
                    _ = d.instances.remove(address);
                }
            }.remove);
            if (self_ref) |ref| _ = c.napi_delete_reference(raw_env, ref);
            destroy(env, box);
        }

        fn construct(raw_env: c.napi_env, cb_info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return constructInner(env, cb_info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn constructInner(env: Env, cb_info: c.napi_callback_info) anyerror!c.napi_value {
            var new_target: c.napi_value = null;
            try env.check(c.napi_get_new_target(env.raw, cb_info, &new_target));
            // (Deno reports `undefined` rather than no value for a plain call.)
            if (new_target == null or try env.typeOf(new_target) == .undefined) {
                return env.throw(.type_error, "Class constructor {s} cannot be invoked without 'new'", .{displayName(env)});
            }

            const data = try env.instanceData();
            const box: *Box = if (data.pending_native) |pending| blk: {
                data.pending_native = null;
                break :blk @ptrCast(@alignCast(pending));
            } else blk: {
                var arena: ArenaAllocator = .init(config.allocator);
                defer arena.deinit();
                const value: T = try initValue(env, cb_info, arena.allocator());
                const box = try config.allocator.create(Box);
                box.* = .{ .header = .{ .info = &info }, .value = value };
                break :blk box;
            };
            var adopted = false;
            errdefer if (!adopted) destroy(env, box);

            var this: c.napi_value = null;
            try env.check(c.napi_get_cb_info(env.raw, cb_info, null, null, &this, null));

            // Reserve the lookup entries first so that nothing can fail
            // after the JS object owns the box.
            var count: u32 = 0;
            forEachAddress(box, &count, struct {
                fn add(n: *u32, _: usize) void {
                    n.* += 1;
                }
            }.add);
            try data.instances.ensureUnusedCapacity(config.allocator, count);
            var self_ref: c.napi_ref = null;
            try env.check(c.napi_create_reference(env.raw, this, 0, &self_ref));
            errdefer if (!adopted) {
                _ = c.napi_delete_reference(env.raw, self_ref);
            };
            try env.check(c.napi_type_tag_object(env.raw, this, &box_tag));
            try env.check(c.napi_wrap(env.raw, this, &box.header, &finalize, data, null));
            adopted = true;

            const Registrar = struct { data: *@import("../core/env.zig").InstanceData, ref: c.napi_ref };
            forEachAddress(box, Registrar{ .data = data, .ref = self_ref }, struct {
                fn add(r: Registrar, address: usize) void {
                    r.data.instances.putAssumeCapacity(address, r.ref);
                }
            }.add);
            return this;
        }

        fn initValue(env: Env, cb_info: c.napi_callback_info, arena: std.mem.Allocator) anyerror!T {
            if (@hasDecl(T, "init")) {
                if (function.Payload(@TypeOf(T.init)) != T) {
                    @compileError("napi: " ++ @typeName(T) ++ ".init must return " ++ @typeName(T) ++ " or !" ++ @typeName(T));
                }
                return function.invoke(T.init, null, env, cb_info, arena);
            }
            // No `init`: `new T({ field: value, ... })`.
            var argv: [1]c.napi_value = undefined;
            var argc: usize = 1;
            try env.check(c.napi_get_cb_info(env.raw, cb_info, &argc, &argv, null, null));
            const source = if (try env.typeOf(argv[0]) == .undefined) try env.createObject() else argv[0];
            return convert.objectFromJs(T, env, source, arena);
        }
    };
}

fn FieldAccessor(comptime O: type, comptime field: []const u8) type {
    return struct {
        fn get(raw_env: c.napi_env, cb_info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            var this: c.napi_value = null;
            if (c.napi_get_cb_info(raw_env, cb_info, null, null, &this, null) != .ok) return null;
            const self = Class(O).unwrapThis(env, this) catch return null;
            return convert.toJs(env, @field(self, field)) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn set(raw_env: c.napi_env, cb_info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            var this: c.napi_value = null;
            var argv: [1]c.napi_value = undefined;
            var argc: usize = 1;
            if (c.napi_get_cb_info(raw_env, cb_info, &argc, &argv, &this, null) != .ok) return null;
            const self = Class(O).unwrapThis(env, this) catch return null;
            // Only pointer-free field types get a setter, so no
            // allocation can happen here.
            @field(self, field) = convert.fromJs(@FieldType(O, field), env, argv[0], config.allocator) catch return null;
            return null;
        }
    };
}

/// A strong reference to a class instance: keeps the JS object (and so the
/// native struct) alive while Zig holds on to it, e.g. in a field of another
/// class. Release it with `deinit(env)` - a class `deinit` may take a
/// `napi.Env` for exactly this purpose.
pub fn Reference(comptime T: type) type {
    return struct {
        ptr: *T,
        ref: c.napi_ref,

        const Self = @This();
        pub const napi_ts = .{ .type = T };

        pub fn fromNapi(env: Env, raw: c.napi_value, _: std.mem.Allocator) Error!Self {
            const ptr = try Class(T).unwrap(env, raw);
            var ref: c.napi_ref = null;
            try env.check(c.napi_create_reference(env.raw, raw, 1, &ref));
            return .{ .ptr = ptr, .ref = ref };
        }

        /// The JS object.
        pub fn toNapi(self: Self, env: Env) Error!c.napi_value {
            var result: c.napi_value = null;
            try env.check(c.napi_get_reference_value(env.raw, self.ref, &result));
            return result;
        }

        pub fn deinit(self: Self, env: Env) void {
            _ = c.napi_delete_reference(env.raw, self.ref);
        }

        pub fn napiAbandon(self: Self, env: Env) void {
            self.deinit(env);
        }
    };
}
