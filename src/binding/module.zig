//! Module registration: exports `napi_register_module_v1` and registers
//! every pub declaration of the addon's root file.

const std = @import("std");
const c = @import("napi-sys");
const config = @import("../core/config.zig");
const convert = @import("../convert/convert.zig");
const function = @import("function.zig");
const class = @import("class.zig");
const naming = @import("../core/naming.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;

/// Decl names with a meaning to napi-zig; never exported to JS.
pub fn isReservedDecl(comptime name: []const u8) bool {
    return std.mem.startsWith(u8, name, "napi_") or
        std.mem.eql(u8, name, "std_options") or
        std.mem.eql(u8, name, "panic") or
        std.mem.eql(u8, name, "main");
}

pub const DeclKind = enum { function, class, constant, type_only, skip };

/// How a pub decl of the root is exported. Shared with the `.d.ts` generator.
pub fn declKind(comptime Root: type, comptime name: []const u8) DeclKind {
    if (isReservedDecl(name)) return .skip;
    const D = @TypeOf(@field(Root, name));
    switch (@typeInfo(D)) {
        .@"fn" => |f| return if (f.is_generic) .skip else .function,
        .type => {
            const T = @field(Root, name);
            return switch (@typeInfo(T)) {
                .@"struct" => |s| if (class.isClass(T))
                    .class
                else if (s.field_names.len > 0 and !s.is_tuple and convert.structKind(T) == .object)
                    .type_only
                else
                    .skip,
                .@"enum" => if (convert.hasHook(T, "fromNapi") or convert.hasHook(T, "toNapi")) .skip else .type_only,
                .@"union" => |u| if (u.tag_type != null and !convert.hasHook(T, "fromNapi") and !convert.hasHook(T, "toNapi")) .type_only else .skip,
                else => .skip,
            };
        },
        else => return if (convert.isSupported(D)) .constant else .skip,
    }
}

/// Checks every exported member of a class, so that an unsupported type is
/// reported with the name of the method that uses it.
fn validateClass(comptime Root: type, comptime T: type) void {
    const type_name = convert.shortName(T);
    if (@hasDecl(T, "init")) function.validate("constructor '" ++ type_name ++ ".init'", @TypeOf(T.init), null, Root);
    for (@typeInfo(T).@"struct".decl_names) |name| {
        if (class.memberKind(T, name) == .skip) continue;
        function.validate("method '" ++ type_name ++ "." ++ name ++ "'", @TypeOf(@field(T, name)), T, Root);
    }
}

/// `malloc`/`free` over napi-zig's allocator, with the size kept in front of
/// each block.
const WasmHeap = struct {
    const header = 16;

    fn malloc(size: usize) callconv(.c) ?[*]u8 {
        const block = config.allocator.alignedAlloc(u8, .@"16", size + header) catch return null;
        @as(*usize, @ptrCast(block.ptr)).* = block.len;
        return block.ptr + header;
    }

    fn free(ptr: ?[*]u8) callconv(.c) void {
        const user = ptr orelse return;
        const base: [*]align(16) u8 = @alignCast(user - header);
        config.allocator.free(base[0..@as(*usize, @ptrCast(base)).*]);
    }
};

/// Registers every pub decl of `Root` as a Node.js addon. Call it once from
/// the addon's root file:
///
///     comptime { napi.module(@This()); }
pub fn module(comptime Root: type) void {
    if (config.typegen) return;

    const Registration = struct {
        fn register(raw_env: c.napi_env, exports: c.napi_value) callconv(.c) c.napi_value {
            c.bindHost();
            const env: Env = .{ .raw = raw_env };
            populate(env, exports) catch |err| {
                env.throwZigError(err);
                return null;
            };
            return exports;
        }

        fn apiVersion() callconv(.c) i32 {
            return config.napi_version;
        }

        fn populate(env: Env, exports: c.napi_value) Error!void {
            @setEvalBranchQuota(1_000_000);
            inline for (@typeInfo(Root).@"struct".decl_names) |name| {
                const value: c.napi_value = switch (comptime declKind(Root, name)) {
                    .skip, .type_only => continue,
                    .function => blk: {
                        comptime function.validate("function '" ++ name ++ "'", @TypeOf(@field(Root, name)), null, Root);
                        const js_name = comptime naming.jsName(name);
                        var result: c.napi_value = null;
                        try env.check(c.napi_create_function(env.raw, js_name.ptr, js_name.len, function.callback(@field(Root, name), null), null, &result));
                        break :blk result;
                    },
                    .class => blk: {
                        comptime validateClass(Root, @field(Root, name));
                        break :blk try class.Class(@field(Root, name)).define(env);
                    },
                    .constant => try convert.toJs(env, @field(Root, name)),
                };
                const export_name = comptime if (declKind(Root, name) == .function) naming.jsName(name) else name ++ "";
                try env.check(c.napi_set_named_property(env.raw, exports, export_name.ptr, value));
            }
        }
    };

    // emnapi (Node-API for WebAssembly) looks for its own entry point name.
    const is_wasm = @import("builtin").cpu.arch.isWasm();
    @export(&Registration.register, .{ .name = if (is_wasm) "napi_register_wasm_v1" else "napi_register_module_v1" });
    if (config.wasm_threads) {
        // The threaded build has no libc; emnapi still needs an allocator.
        @export(&WasmHeap.malloc, .{ .name = "malloc" });
        @export(&WasmHeap.free, .{ .name = "free" });
    }
    @export(&Registration.apiVersion, .{ .name = "node_api_module_get_api_version_v1" });
}
