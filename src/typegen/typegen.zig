//! TypeScript declaration generation.
//!
//! `describe(Root)` runs at comptime over the same reflection data the
//! runtime binding uses and yields a plain data model; `render` prints it as
//! a `.d.ts`. Parameter names and doc comments are not available through
//! `@typeInfo`, so `render` optionally takes a `SourceInfo` recovered from
//! the addon's source file.

const std = @import("std");
const Allocator = std.mem.Allocator;
const naming = @import("../core/naming.zig");
const convert = @import("../convert/convert.zig");
const class = @import("../binding/class.zig");
const function = @import("../binding/function.zig");
const module = @import("../binding/module.zig");

pub const SourceInfo = @import("source.zig").SourceInfo;

pub const Param = struct {
    /// Index of the parameter in the Zig function (injected parameters such
    /// as `Env` or `Allocator` are skipped, so indices may have gaps).
    index: usize,
    ts: []const u8,
    optional: bool,
};

pub const Func = struct {
    zig_name: []const u8,
    js_name: []const u8,
    params: []const Param,
    ret: []const u8,
    static: bool = false,
};

pub const Field = struct {
    zig_name: []const u8,
    js_name: []const u8,
    ts: []const u8,
    optional: bool = false,
    readonly: bool = false,
};

pub const ClassDecl = struct {
    name: []const u8,
    /// Where the members are declared in the source: the struct's own
    /// name, or that of the type function that made it (`Stack` for
    /// `pub const IntStack = Stack(i32);`).
    source_name: []const u8 = "",
    /// Name of the base class, for `extends`.
    extends: ?[]const u8 = null,
    /// Parameters of `init`, or null when the class is constructed from an
    /// object of its fields.
    init: ?[]const Param,
    /// All fields (the shape accepted by the field-wise constructor).
    shape: []const Field,
    /// Fields exposed as properties.
    fields: []const Field,
    /// Static properties (`napi_static_accessors`).
    statics: []const Field = &.{},
    methods: []const Func,
};

pub const Decl = union(enum) {
    function: Func,
    class: ClassDecl,
    interface: struct { name: []const u8, fields: []const Field },
    alias: struct { name: []const u8, ts: []const u8 },
    /// A second export of a class already declared under `target`.
    class_alias: struct { name: []const u8, target: []const u8 },
    constant: struct { name: []const u8, ts: []const u8 },
};

/// Describes everything `napi.module(Root)` exports.
pub fn describe(comptime Root: type) []const Decl {
    comptime {
        @setEvalBranchQuota(200_000);
        const names = @typeInfo(Root).@"struct".decl_names;
        var list: [names.len]Decl = undefined;
        var n: usize = 0;
        for (names) |name| {
            switch (module.declKind(Root, name)) {
                .skip => continue,
                .function => list[n] = .{ .function = describeFn(Root, name, @field(Root, name), null) },
                .class => {
                    const T = @field(Root, name);
                    const first = class.exportName(Root, T).?;
                    list[n] = if (std.mem.eql(u8, first, name))
                        .{ .class = describeClass(Root, T) }
                    else
                        .{ .class_alias = .{ .name = name, .target = first } };
                },
                .type_only => {
                    const T = @field(Root, name);
                    list[n] = switch (@typeInfo(T)) {
                        .@"struct" => if (@hasDecl(T, "napi_typed"))
                            .{ .alias = .{ .name = name, .ts = T.napi_ts.literal } }
                        else
                            .{ .interface = .{ .name = name, .fields = objectFields(Root, T) } },
                        else => .{ .alias = .{ .name = name, .ts = structuralType(Root, T) } },
                    };
                },
                .constant => list[n] = .{ .constant = .{ .name = name, .ts = tsType(Root, @TypeOf(@field(Root, name))) } },
            }
            n += 1;
        }
        const final = list[0..n].*;
        return &final;
    }
}

fn describeFn(comptime Root: type, comptime name: []const u8, comptime func: anytype, comptime Self: ?type) Func {
    const F = @TypeOf(func);
    return .{
        .zig_name = name,
        .js_name = naming.jsName(name),
        .params = params(Root, F, Self),
        .ret = tsType(Root, function.Payload(F)),
    };
}

fn params(comptime Root: type, comptime F: type, comptime Self: ?type) []const Param {
    const info = @typeInfo(F).@"fn";
    var list: [info.param_types.len]Param = undefined;
    var n: usize = 0;
    for (info.param_types, 0..) |maybe, i| {
        const P = maybe.?;
        if (function.paramKind(P, i, Self) != .js) continue;
        list[n] = .{ .index = i, .ts = tsType(Root, P), .optional = false };
        n += 1;
    }
    // Trailing nullable parameters may be omitted by the caller.
    var i = n;
    while (i > 0) : (i -= 1) {
        const P = info.param_types[list[i - 1].index].?;
        if (@typeInfo(P) != .optional) break;
        list[i - 1].optional = true;
    }
    const final = list[0..n].*;
    return &final;
}

fn describeClass(comptime Root: type, comptime T: type) ClassDecl {
    const s = @typeInfo(T).@"struct";

    var fields: [s.field_names.len + class.accessorNames(T).len]Field = undefined;
    var field_count: usize = 0;
    for (s.field_names, s.field_types) |name, F| {
        const access = class.fieldAccess(T, name, F);
        if (access == .none) continue;
        fields[field_count] = .{
            .zig_name = name,
            .js_name = naming.jsName(name),
            .ts = tsType(Root, F),
            .readonly = access == .read_only,
        };
        field_count += 1;
    }

    for (class.accessorNames(T)) |name| {
        const A = class.Accessor(T, name);
        fields[field_count] = .{
            .zig_name = name,
            .js_name = naming.jsName(name),
            .ts = tsType(Root, A.Type),
            .readonly = !A.has_set,
        };
        field_count += 1;
    }

    var statics: [class.staticAccessorNames(T).len]Field = undefined;
    for (class.staticAccessorNames(T), &statics) |name, *slot| {
        const A = class.StaticAccessor(T, name);
        slot.* = .{
            .zig_name = name,
            .js_name = naming.jsName(name),
            .ts = tsType(Root, A.Type),
            .readonly = !A.has_set,
        };
    }
    const final_statics = statics;

    var methods: [s.decl_names.len]Func = undefined;
    var method_count: usize = 0;
    for (s.decl_names) |name| {
        const kind = class.memberKind(T, name);
        if (kind == .skip) continue;
        methods[method_count] = describeFn(Root, name, @field(T, name), T);
        methods[method_count].static = kind == .static_method;
        method_count += 1;
    }

    const final_fields = fields[0..field_count].*;
    const final_methods = methods[0..method_count].*;
    const has_init = @hasDecl(T, "init");
    return .{
        .name = exportedName(Root, T) orelse convert.shortName(T),
        .source_name = sourceName(T),
        .statics = &final_statics,
        .extends = if (class.baseOf(T)) |B| (exportedName(Root, B) orelse convert.shortName(B)) else null,
        .init = if (has_init) params(Root, @TypeOf(T.init), null) else null,
        .shape = if (has_init) &.{} else objectFields(Root, T),
        .fields = &final_fields,
        .methods = &final_methods,
    };
}

/// `Stack` for `lib.Stack(i32)`, `Counter` for `lib.Counter`.
fn sourceName(comptime T: type) []const u8 {
    const short = convert.shortName(T);
    return short[0 .. std.mem.indexOfScalar(u8, short, '(') orelse short.len];
}

fn objectFields(comptime Root: type, comptime T: type) []const Field {
    const s = @typeInfo(T).@"struct";
    var list: [s.field_names.len]Field = undefined;
    var n: usize = 0;
    for (s.field_names, s.field_types, s.field_attrs) |name, F, attrs| {
        if (attrs.@"comptime") continue;
        list[n] = .{
            .zig_name = name,
            .js_name = naming.jsName(name),
            .ts = tsType(Root, F),
            .optional = attrs.default_value_ptr != null or @typeInfo(F) == .optional,
        };
        n += 1;
    }
    const final = list[0..n].*;
    return &final;
}

/// The name under which `T` is exported from `Root`, if it is.
fn exportedName(comptime Root: type, comptime T: type) ?[]const u8 {
    for (@typeInfo(Root).@"struct".decl_names) |name| {
        if (@TypeOf(@field(Root, name)) != type) continue;
        if (@field(Root, name) != T) continue;
        return switch (module.declKind(Root, name)) {
            .class, .type_only => name,
            else => null,
        };
    }
    return null;
}

fn arrayOf(comptime element: []const u8) []const u8 {
    for (element) |ch| {
        if (ch == ' ' or ch == '|') return "Array<" ++ element ++ ">";
    }
    return element ++ "[]";
}

/// `[N]T` is a tuple type while that stays readable, `T[]` beyond.
fn fixedArray(comptime element: []const u8, comptime len: usize) []const u8 {
    if (len == 0 or len > 8) return arrayOf(element);
    var out: []const u8 = "[";
    for (0..len) |i| out = out ++ (if (i == 0) "" else ", ") ++ element;
    return out ++ "]";
}

/// The TypeScript spelling of a Zig type as seen from JS.
pub fn tsType(comptime Root: type, comptime T: type) []const u8 {
    if (convert.hasHook(T, "napi_typed")) {
        if (exportedName(Root, T)) |name| return name;
    }
    if (convert.hasHook(T, "napi_ts")) {
        const d = T.napi_ts;
        const D = @TypeOf(d);
        if (@hasField(D, "literal")) return d.literal;
        if (@hasField(D, "type")) return tsType(Root, d.type);
        if (@hasField(D, "record")) return "Record<string, " ++ tsType(Root, d.record) ++ ">";
        if (@hasField(D, "map")) return "Map<" ++ tsType(Root, d.map[0]) ++ ", " ++ tsType(Root, d.map[1]) ++ ">";
        if (@hasField(D, "writable_stream")) return "WritableStream<" ++ tsType(Root, d.writable_stream) ++ ">";
        if (@hasField(D, "duplex")) return "{ readable: ReadableStream<" ++ tsType(Root, d.duplex[1]) ++ ">; writable: WritableStream<" ++ tsType(Root, d.duplex[0]) ++ "> }";
        if (@hasField(D, "async_iterator")) return "AsyncIterableIterator<" ++ tsType(Root, d.async_iterator) ++ ">";
        if (@hasField(D, "iterator")) return "IterableIterator<" ++ tsType(Root, d.iterator) ++ ">";
        if (@hasField(D, "promise")) return "Promise<" ++ tsType(Root, d.promise) ++ ">";
        if (@hasField(D, "function")) return functionType(Root, d.function, @hasField(D, "returns_void"));
        @compileError("napi: unknown napi_ts descriptor on '" ++ @typeName(T) ++ "'");
    }
    if (convert.hasHook(T, "fromNapi") or convert.hasHook(T, "toNapi")) return "unknown";

    return switch (@typeInfo(T)) {
        .void => "void",
        .null => "null",
        .bool => "boolean",
        .int => |i| if (i.bits > 64) "bigint" else "number",
        .float, .comptime_int, .comptime_float => "number",
        .optional => |o| tsType(Root, o.child) ++ " | null",
        .error_union => |eu| tsType(Root, eu.payload),
        .array => |a| fixedArray(tsType(Root, a.child), a.len),
        .pointer => |p| switch (p.size) {
            .slice => if (p.child == u8) "string" else arrayOf(tsType(Root, p.child)),
            .one => switch (@typeInfo(p.child)) {
                .array => |a| if (a.child == u8) "string" else fixedArray(tsType(Root, a.child), a.len),
                .@"struct" => tsType(Root, p.child),
                else => "unknown",
            },
            else => "unknown",
        },
        .@"enum", .@"union" => exportedName(Root, T) orelse structuralType(Root, T),
        .@"struct" => |s| blk: {
            if (s.is_tuple) {
                var out: []const u8 = "[";
                for (s.field_types, 0..) |F, i| out = out ++ (if (i == 0) "" else ", ") ++ tsType(Root, F);
                break :blk out ++ "]";
            }
            if (exportedName(Root, T)) |name| break :blk name;
            if (class.isClass(T)) break :blk convert.shortName(T);
            break :blk structuralType(Root, T);
        },
        else => "unknown",
    };
}

/// The inline (unnamed) TypeScript shape of an enum, union or plain struct.
fn structuralType(comptime Root: type, comptime T: type) []const u8 {
    switch (@typeInfo(T)) {
        .@"enum" => |e| {
            var out: []const u8 = "";
            for (e.field_names, 0..) |name, i| out = out ++ (if (i == 0) "" else " | ") ++ "'" ++ name ++ "'";
            return if (out.len == 0) "never" else out;
        },
        .@"union" => |u| {
            var out: []const u8 = "";
            for (u.field_names, u.field_types, 0..) |name, F, i| {
                out = out ++ (if (i == 0) "" else " | ") ++ "{ type: '" ++ name ++ "'";
                if (F != void) out = out ++ "; value: " ++ tsType(Root, F);
                out = out ++ " }";
            }
            return if (out.len == 0) "never" else out;
        },
        .@"struct" => {
            var out: []const u8 = "{ ";
            for (objectFields(Root, T), 0..) |f, i| {
                out = out ++ (if (i == 0) "" else "; ") ++ f.js_name ++ (if (f.optional) "?: " else ": ") ++ f.ts;
            }
            return out ++ " }";
        },
        else => unreachable,
    }
}

fn functionType(comptime Root: type, comptime Signature: type, comptime returns_void: bool) []const u8 {
    const info = @typeInfo(Signature).@"fn";
    var out: []const u8 = "(";
    for (info.param_types, 0..) |P, i| {
        out = out ++ (if (i == 0) "" else ", ") ++ std.fmt.comptimePrint("arg{d}: ", .{i}) ++ tsType(Root, P.?);
    }
    return out ++ ") => " ++ (if (returns_void) "void" else tsType(Root, info.return_type.?));
}

// ---------------------------------------------------------------------------
// Rendering (runtime)
// ---------------------------------------------------------------------------

pub const header =
    \\// This file is generated by napi-zig. Do not edit.
    \\/* eslint-disable */
    \\
    \\
;

/// Prints `decls` as a TypeScript declaration file.
pub fn render(w: *std.Io.Writer, decls: []const Decl, source: ?*const SourceInfo) std.Io.Writer.Error!void {
    try w.writeAll(header);
    for (decls) |decl| switch (decl) {
        .function => |f| {
            try renderDoc(w, source, null, f.zig_name, "");
            try w.print("export declare function {s}(", .{f.js_name});
            try renderParams(w, source, null, f.zig_name, f.params);
            try w.print("): {s}\n", .{f.ret});
        },
        .class => |cls| {
            try renderDoc(w, source, null, cls.name, "");
            // (Members are documented where they are declared.)
            const members = if (cls.source_name.len != 0) cls.source_name else cls.name;
            try w.print("export declare class {s}", .{cls.name});
            if (cls.extends) |base| try w.print(" extends {s}", .{base});
            try w.writeAll(" {\n");
            if (cls.init) |init_params| {
                try renderDoc(w, source, members, "init", "  ");
                try w.writeAll("  constructor(");
                try renderParams(w, source, members, "init", init_params);
                try w.writeAll(")\n");
            } else {
                try w.writeAll("  constructor(fields");
                var all_optional = true;
                for (cls.shape) |f| {
                    if (!f.optional) all_optional = false;
                }
                try w.writeAll(if (all_optional) "?: { " else ": { ");
                for (cls.shape, 0..) |f, i| {
                    try w.print("{s}{s}{s}{s}", .{ if (i == 0) "" else "; ", f.js_name, if (f.optional) "?: " else ": ", f.ts });
                }
                try w.writeAll(" })\n");
            }
            for (cls.statics) |f| {
                try renderDoc(w, source, members, f.zig_name, "  ");
                try w.print("  static {s}{s}: {s}\n", .{ if (f.readonly) "readonly " else "", f.js_name, f.ts });
            }
            for (cls.fields) |f| {
                try renderDoc(w, source, members, f.zig_name, "  ");
                try w.print("  {s}{s}: {s}\n", .{ if (f.readonly) "readonly " else "", f.js_name, f.ts });
            }
            for (cls.methods) |m| {
                try renderDoc(w, source, members, m.zig_name, "  ");
                try w.print("  {s}{s}(", .{ if (m.static) "static " else "", m.js_name });
                try renderParams(w, source, members, m.zig_name, m.params);
                try w.print("): {s}\n", .{m.ret});
            }
            try w.writeAll("}\n");
        },
        .interface => |iface| {
            try renderDoc(w, source, null, iface.name, "");
            try w.print("export interface {s} {{\n", .{iface.name});
            for (iface.fields) |f| {
                try renderDoc(w, source, iface.name, f.zig_name, "  ");
                try w.print("  {s}{s}: {s}\n", .{ f.js_name, if (f.optional) "?" else "", f.ts });
            }
            try w.writeAll("}\n");
        },
        .class_alias => |alias| {
            try renderDoc(w, source, null, alias.name, "");
            try w.print("export declare const {s}: typeof {s}\nexport type {s} = {s}\n", .{ alias.name, alias.target, alias.name, alias.target });
        },
        .alias => |alias| {
            try renderDoc(w, source, null, alias.name, "");
            try w.print("export type {s} = {s}\n", .{ alias.name, alias.ts });
        },
        .constant => |constant| {
            try renderDoc(w, source, null, constant.name, "");
            try w.print("export declare const {s}: {s}\n", .{ constant.name, constant.ts });
        },
    };
}

fn renderParams(
    w: *std.Io.Writer,
    source: ?*const SourceInfo,
    container: ?[]const u8,
    func: []const u8,
    list: []const Param,
) std.Io.Writer.Error!void {
    const names: []const []const u8 = if (source) |s| s.paramNames(container, func) else &.{};
    for (list, 0..) |p, i| {
        if (i != 0) try w.writeAll(", ");
        if (p.index < names.len and names[p.index].len != 0 and !std.mem.eql(u8, names[p.index], "_")) {
            try w.writeAll(names[p.index]);
        } else {
            try w.print("arg{d}", .{i});
        }
        try w.print("{s}{s}", .{ if (p.optional) "?: " else ": ", p.ts });
    }
}

fn renderDoc(
    w: *std.Io.Writer,
    source: ?*const SourceInfo,
    container: ?[]const u8,
    name: []const u8,
    indent: []const u8,
) std.Io.Writer.Error!void {
    const doc = (if (source) |s| s.doc(container, name) else null) orelse return;
    var lines = std.mem.splitScalar(u8, doc, '\n');
    if (std.mem.indexOfScalar(u8, doc, '\n') == null) {
        try w.print("{s}/** {s} */\n", .{ indent, doc });
        return;
    }
    try w.print("{s}/**\n", .{indent});
    while (lines.next()) |line| {
        try w.print("{s} *{s}{s}\n", .{ indent, if (line.len == 0) "" else " ", line });
    }
    try w.print("{s} */\n", .{indent});
}

// ---------------------------------------------------------------------------
// Crossing from the target to the host
// ---------------------------------------------------------------------------
//
// Reflection has to run for the addon's *target*: signatures may depend on
// it (`usize`, `if (builtin.os.tag == .windows) A else B`, platform types),
// and a root file written for one OS need not even compile for another. But
// the target's code cannot run on the build machine. So the model is
// produced at comptime inside an object file compiled for the target
// (`embed.zig`), as JSON between two markers, and a host tool (`main.zig`)
// finds it in the object's bytes - no linking, no execution.

pub const marker_begin = "\x00napi-zig:typegen:begin\x01";
pub const marker_end = "\x01napi-zig:typegen:end\x00";

/// The model of `Root` as JSON, at comptime.
pub fn encode(comptime Root: type) []const u8 {
    comptime {
        @setEvalBranchQuota(10_000_000);
        return jsonOf(describe(Root));
    }
}

/// Parses what `encode` produced. Everything is allocated in `arena`.
pub fn decode(arena: Allocator, json: []const u8) ![]const Decl {
    return std.json.parseFromSliceLeaky([]const Decl, arena, json, .{});
}

/// Finds the encoded model inside the bytes of an object file.
pub fn findEmbedded(bytes: []const u8) ?[]const u8 {
    // The marker strings may also be emitted on their own, so look for them
    // around the JSON array they enclose.
    const opening = marker_begin ++ "[";
    const closing = "]" ++ marker_end;
    const start = (std.mem.indexOf(u8, bytes, opening) orelse return null) + marker_begin.len;
    const end = (std.mem.indexOfPos(u8, bytes, start, closing) orelse return null) + 1;
    return bytes[start..end];
}

/// A minimal comptime JSON encoder for the model's types: structs, tagged
/// unions (`{"tag": payload}`, as `std.json` reads them), slices, optionals,
/// strings, booleans and integers.
fn jsonOf(comptime value: anytype) []const u8 {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .bool => return if (value) "true" else "false",
        .int, .comptime_int => return std.fmt.comptimePrint("{d}", .{value}),
        .optional => return if (value) |v| jsonOf(v) else "null",
        .pointer => |p| {
            if (p.size == .slice and p.child == u8) return jsonString(value);
            if (p.size == .one and @typeInfo(p.child) == .array) return jsonOf(@as([]const @typeInfo(p.child).array.child, value));
            if (p.size != .slice) @compileError("typegen: cannot encode " ++ @typeName(T));
            var out: []const u8 = "[";
            for (value, 0..) |item, i| out = out ++ (if (i == 0) "" else ",") ++ jsonOf(item);
            return out ++ "]";
        },
        .@"struct" => |info| {
            var out: []const u8 = "{";
            for (info.field_names, 0..) |name, i| {
                out = out ++ (if (i == 0) "" else ",") ++ jsonString(name) ++ ":" ++ jsonOf(@field(value, name));
            }
            return out ++ "}";
        },
        .@"union" => switch (value) {
            inline else => |payload, tag| return "{" ++ jsonString(@tagName(tag)) ++ ":" ++ jsonOf(payload) ++ "}",
        },
        else => @compileError("typegen: cannot encode " ++ @typeName(T)),
    }
}

fn jsonString(comptime text: []const u8) []const u8 {
    var out: []const u8 = "\"";
    for (text) |ch| {
        out = out ++ switch (ch) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            else => if (ch < 0x20) std.fmt.comptimePrint("\\u{x:0>4}", .{ch}) else &[_]u8{ch},
        };
    }
    return out ++ "\"";
}

test "the model survives the trip through an object file" {
    const Fixture = struct {
        pub const Color = enum { red, green };
        pub const Point = struct { x: f64, label: ?[]const u8 = null };
        pub const Counter = struct {
            value: i64,
            pub fn init(start: i64) Counter {
                return .{ .value = start };
            }
            pub fn inc(self: *Counter, by: ?i64) i64 {
                self.value += by orelse 1;
                return self.value;
            }
        };
        pub const VERSION = "1.0 \"quoted\" \\ ok";
        pub fn nearest(points: []const Point, color: Color) ?Point {
            _ = color;
            return if (points.len == 0) null else points[0];
        }
    };

    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    // As the host tool sees it: the JSON somewhere inside other bytes.
    const object_file = "\x7fELF..." ++ marker_begin ++ comptime encode(Fixture) ++ marker_end ++ "...\x00";
    const decls = try decode(arena.allocator(), findEmbedded(object_file).?);

    var direct: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer direct.deinit();
    try render(&direct.writer, comptime describe(Fixture), null);
    var decoded: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer decoded.deinit();
    try render(&decoded.writer, decls, null);
    try std.testing.expectEqualStrings(direct.written(), decoded.written());
    try std.testing.expect(std.mem.indexOf(u8, decoded.written(), "export declare class Counter") != null);
    try std.testing.expect(findEmbedded("no markers here") == null);
}

/// Renders the declarations of `Root` into an allocated string.
pub fn declarations(gpa: Allocator, comptime Root: type, source: ?*const SourceInfo) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    render(&out.writer, comptime describe(Root), source) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

test "declarations" {
    const napi = @import("../napi.zig");
    const Fixture = struct {
        pub const VERSION = "1.0.0";
        pub const Color = enum { red, green };
        pub const Point = struct { x: f64, y: f64 = 0, label: ?[]const u8 };
        pub const Shape = union(enum) { circle: f64, none };
        pub const Counter = struct {
            value: i64,
            name: []const u8,
            _hidden: u8 = 0,
            pub fn init(start: i64, name: ?[]const u8) Counter {
                return .{ .value = start, .name = name orelse "" };
            }
            pub fn inc(self: *Counter, by: ?i64) i64 {
                self.value += by orelse 1;
                return self.value;
            }
            pub fn zero() Counter {
                return .{ .value = 0, .name = "" };
            }
        };
        pub const Options = struct {
            max_size: u32 = 1,
            pub fn describe_it(self: @This()) u32 {
                return self.max_size;
            }
        };
        pub fn sum(a: i32, b: i32) i32 {
            return a + b;
        }
        pub fn greet(alloc: Allocator, name: []const u8, color: ?Color) ![]u8 {
            _ = color;
            return alloc.dupe(u8, name);
        }
        pub fn distance(env: napi.Env, a: Point, b: Point) f64 {
            _ = env;
            return a.x - b.x;
        }
        pub fn heavy(n: u64) napi.Async(u64) {
            _ = n;
            return .{ .task = null };
        }
        pub fn each(items: []const i32, f: napi.Function(fn (i32, []const u8) bool)) void {
            _ = .{ items, f };
        }
        pub fn cross(a: [3]f64, b: [3]f64) [3]f64 {
            return .{ a[0] * b[0], a[1] * b[1], a[2] * b[2] };
        }
        pub fn pair(buf: napi.Buffer, big: u128) struct { u32, ?[]const u8 } {
            _ = .{ buf, big };
            return .{ 0, null };
        }
        pub fn shape(s: Shape) Shape {
            return s;
        }
        pub fn snake_case_name(v: napi.Value) void {
            _ = v;
        }
        fn private() void {}
    };

    const text = try declarations(std.testing.allocator, Fixture, null);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(header ++
        \\export declare const VERSION: string
        \\export type Color = 'red' | 'green'
        \\export interface Point {
        \\  x: number
        \\  y?: number
        \\  label?: string | null
        \\}
        \\export type Shape = { type: 'circle'; value: number } | { type: 'none' }
        \\export declare class Counter {
        \\  constructor(arg0: number, arg1?: string | null)
        \\  value: number
        \\  readonly name: string
        \\  inc(arg0?: number | null): number
        \\  static zero(): Counter
        \\}
        \\export declare class Options {
        \\  constructor(fields?: { maxSize?: number })
        \\  maxSize: number
        \\  describeIt(): number
        \\}
        \\export declare function sum(arg0: number, arg1: number): number
        \\export declare function greet(arg0: string, arg1?: Color | null): string
        \\export declare function distance(arg0: Point, arg1: Point): number
        \\export declare function heavy(arg0: number): Promise<number>
        \\export declare function each(arg0: number[], arg1: (arg0: number, arg1: string) => boolean): void
        \\export declare function cross(arg0: [number, number, number], arg1: [number, number, number]): [number, number, number]
        \\export declare function pair(arg0: Buffer, arg1: bigint): [number, string | null]
        \\export declare function shape(arg0: Shape): Shape
        \\export declare function snakeCaseName(arg0: unknown): void
        \\
    , text);
}
