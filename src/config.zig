//! Build-time and root-overridable configuration.

const std = @import("std");
const root = @import("root");
const build_options = @import("napi_build_options");

/// True when the `napi` module is compiled into the host-side `.d.ts`
/// generator: nothing is exported and no `napi_*` symbol is referenced.
pub const typegen: bool = build_options.typegen;

/// The Node-API version reported to Node.js.
pub const napi_version: i32 = build_options.napi_version;

/// The allocator napi-zig uses for its own bookkeeping, for per-call arenas
/// and for class instances. Override it by declaring in the addon root file:
///
///     pub const napi_allocator: std.mem.Allocator = my_allocator;
pub const allocator: std.mem.Allocator = if (@hasDecl(root, "napi_allocator"))
    root.napi_allocator
else
    std.heap.smp_allocator;
