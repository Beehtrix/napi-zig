//! Root file of a threaded WebAssembly addon.
//!
//! `addAddon` puts this file in front of the addon's own root (imported
//! here as `addon`) for one reason: the standard library has no page
//! allocator for multi-threaded wasm, and the only way to supply one is a
//! declaration in the root file. Everything the addon's root could declare
//! for the standard library or for napi-zig is forwarded.

const std = @import("std");
const addon = @import("addon");
const wasm_heap = @import("napi").wasm_heap;

pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = wasm_heap.allocator;
    };
};

pub const napi_allocator: std.mem.Allocator = if (@hasDecl(addon, "napi_allocator"))
    addon.napi_allocator
else
    wasm_heap.allocator;

pub const napi_wasm_pool_size: usize = if (@hasDecl(addon, "napi_wasm_pool_size")) addon.napi_wasm_pool_size else 4;

pub const napi_async_stack_traces: bool = if (@hasDecl(addon, "napi_async_stack_traces")) addon.napi_async_stack_traces else false;

pub const std_options: std.Options = if (@hasDecl(addon, "std_options")) addon.std_options else .{};

pub const panic = if (@hasDecl(addon, "panic")) addon.panic else std.debug.FullPanic(std.debug.defaultPanic);

comptime {
    // Analyze the addon, whose `napi.module(@This())` exports the entry points.
    _ = addon;
}
