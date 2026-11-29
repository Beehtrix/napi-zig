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
//!   - `pub fn deinit(self: *T) void`       -> called when the object is collected

const std = @import("std");
const ArenaAllocator = std.heap.ArenaAllocator;
const c = @import("c.zig");
const config = @import("config.zig");
const convert = @import("convert.zig");
const function = @import("function.zig");
const naming = @import("naming.zig");
const Env = @import("env.zig").Env;
const Error = @import("env.zig").Error;

pub const Kind = enum { object, class };

/// Decl names that have a meaning to napi-zig and are never exported as methods.
pub const reserved_decls = [_][]const u8{ "init", "deinit", "fromNapi", "toNapi" };

pub fn isReserved(comptime name: []const u8) bool {
    for (reserved_decls) |r| if (std.mem.eql(u8, r, name)) return true;
    return false;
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

pub fn fieldAccess(comptime name: []const u8, comptime F: type) FieldAccess {
    if (name.len > 0 and name[0] == '_') return .none;
    if (!convert.isSupported(F)) return .none;
    return if (convert.isPlainData(F)) .read_write else .read_only;
}

pub fn Class(comptime T: type) type {
    if (!isClass(T)) @compileError("napi: '" ++ @typeName(T) ++ "' is not a class (it needs fields and at least one pub fn)");

    return struct {
        pub const js_name = convert.shortName(T);

        /// Identifies this class in the per-env constructor table.
        var id_anchor: u8 = 0;
        const id: *const anyopaque = &id_anchor;

        const type_tag: c.napi_type_tag = .{
            .lower = std.hash.Wyhash.hash(0x6e617069, @typeName(T)),
            .upper = std.hash.Wyhash.hash(0x7a6967, @typeName(T)),
        };

        const properties = blk: {
            @setEvalBranchQuota(1_000_000);
            const s = @typeInfo(T).@"struct";
            var list: [s.field_names.len + s.decl_names.len]c.napi_property_descriptor = undefined;
            var n: usize = 0;
            for (s.field_names, s.field_types) |name, F| {
                const access = fieldAccess(name, F);
                if (access == .none) continue;
                list[n] = .{
                    .utf8name = naming.jsName(name).ptr,
                    .getter = &Accessor(name).get,
                    .setter = if (access == .read_write) &Accessor(name).set else null,
                    .attributes = c.napi_enumerable | c.napi_configurable,
                };
                n += 1;
            }
            for (s.decl_names) |name| {
                const kind = memberKind(T, name);
                if (kind == .skip) continue;
                list[n] = .{
                    .utf8name = naming.jsName(name).ptr,
                    .method = function.callback(@field(T, name), T),
                    .attributes = if (kind == .static_method)
                        c.napi_default_method | c.napi_static
                    else
                        c.napi_default_method,
                };
                n += 1;
            }
            const final = list[0..n].*;
            break :blk final;
        };

        /// Defines the class in `env` and returns its constructor.
        pub fn define(env: Env) Error!c.napi_value {
            const data = try env.instanceData();
            if (data.findConstructor(id)) |existing| {
                var ctor: c.napi_value = null;
                try env.check(c.napi_get_reference_value(env.raw, existing, &ctor));
                return ctor;
            }
            var ctor: c.napi_value = null;
            try env.check(c.napi_define_class(
                env.raw,
                js_name.ptr,
                js_name.len,
                &construct,
                null,
                properties.len,
                &properties,
                &ctor,
            ));
            var ref: c.napi_ref = null;
            try env.check(c.napi_create_reference(env.raw, ctor, 1, &ref));
            errdefer _ = c.napi_delete_reference(env.raw, ref);
            try data.constructors.append(config.allocator, .{ .id = id, .ref = ref });
            return ctor;
        }

        /// Returns the native instance behind a JS object, or throws a
        /// `TypeError` if the object is not an instance of this class.
        pub fn unwrap(env: Env, value: c.napi_value) Error!*T {
            var matches = false;
            const t = try env.typeOf(value);
            if (t == .object) try env.check(c.napi_check_object_type_tag(env.raw, value, &type_tag, &matches));
            if (!matches) return env.throw(.type_error, "expected an instance of " ++ js_name, .{});
            var raw: ?*anyopaque = null;
            try env.check(c.napi_unwrap(env.raw, value, &raw));
            return @ptrCast(@alignCast(raw.?));
        }

        /// Moves a native value into a new JS instance of the class.
        pub fn wrapNew(env: Env, value: T) Error!c.napi_value {
            const data = try env.instanceData();
            const ref = data.findConstructor(id) orelse
                return env.throw(.@"error", "class " ++ js_name ++ " is not exported by this module", .{});
            var ctor: c.napi_value = null;
            try env.check(c.napi_get_reference_value(env.raw, ref, &ctor));

            const ptr = try config.allocator.create(T);
            ptr.* = value;
            data.pending_native = ptr;
            var instance: c.napi_value = null;
            const status = c.napi_new_instance(env.raw, ctor, 0, null, &instance);
            if (data.pending_native != null) {
                // The constructor never adopted the value.
                data.pending_native = null;
                destroy(ptr);
            }
            try env.check(status);
            return instance;
        }

        fn destroy(ptr: *T) void {
            if (@hasDecl(T, "deinit")) ptr.deinit();
            config.allocator.destroy(ptr);
        }

        fn finalize(_: c.napi_env, raw: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            destroy(@ptrCast(@alignCast(raw.?)));
        }

        fn construct(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
            const env: Env = .{ .raw = raw_env };
            return constructInner(env, info) catch |err| {
                env.throwZigError(err);
                return null;
            };
        }

        fn constructInner(env: Env, info: c.napi_callback_info) anyerror!c.napi_value {
            var new_target: c.napi_value = null;
            try env.check(c.napi_get_new_target(env.raw, info, &new_target));
            if (new_target == null) {
                return env.throw(.type_error, "Class constructor " ++ js_name ++ " cannot be invoked without 'new'", .{});
            }

            const data = try env.instanceData();
            const ptr: *T = if (data.pending_native) |pending| blk: {
                data.pending_native = null;
                break :blk @ptrCast(@alignCast(pending));
            } else blk: {
                var arena: ArenaAllocator = .init(config.allocator);
                defer arena.deinit();
                const value: T = try initValue(env, info, arena.allocator());
                const ptr = try config.allocator.create(T);
                ptr.* = value;
                break :blk ptr;
            };
            errdefer destroy(ptr);

            var this: c.napi_value = null;
            try env.check(c.napi_get_cb_info(env.raw, info, null, null, &this, null));
            try env.check(c.napi_wrap(env.raw, this, ptr, &finalize, null, null));
            try env.check(c.napi_type_tag_object(env.raw, this, &type_tag));
            return this;
        }

        fn initValue(env: Env, info: c.napi_callback_info, arena: std.mem.Allocator) anyerror!T {
            if (@hasDecl(T, "init")) {
                if (function.Payload(@TypeOf(T.init)) != T) {
                    @compileError("napi: " ++ @typeName(T) ++ ".init must return " ++ @typeName(T) ++ " or !" ++ @typeName(T));
                }
                return function.invoke(T.init, null, env, info, arena);
            }
            // No `init`: `new T({ field: value, ... })`.
            var argv: [1]c.napi_value = undefined;
            var argc: usize = 1;
            try env.check(c.napi_get_cb_info(env.raw, info, &argc, &argv, null, null));
            const source = if (try env.typeOf(argv[0]) == .undefined) try env.createObject() else argv[0];
            return convert.objectFromJs(T, env, source, arena);
        }

        fn Accessor(comptime field: []const u8) type {
            return struct {
                fn get(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                    const env: Env = .{ .raw = raw_env };
                    var this: c.napi_value = null;
                    if (c.napi_get_cb_info(raw_env, info, null, null, &this, null) != .ok) return null;
                    const self = unwrap(env, this) catch return null;
                    return convert.toJs(env, @field(self, field)) catch |err| {
                        env.throwZigError(err);
                        return null;
                    };
                }

                fn set(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                    const env: Env = .{ .raw = raw_env };
                    var this: c.napi_value = null;
                    var argv: [1]c.napi_value = undefined;
                    var argc: usize = 1;
                    if (c.napi_get_cb_info(raw_env, info, &argc, &argv, &this, null) != .ok) return null;
                    const self = unwrap(env, this) catch return null;
                    // Only pointer-free field types get a setter, so no
                    // allocation can happen here.
                    @field(self, field) = convert.fromJs(@FieldType(T, field), env, argv[0], config.allocator) catch return null;
                    return null;
                }
            };
        }
    };
}
