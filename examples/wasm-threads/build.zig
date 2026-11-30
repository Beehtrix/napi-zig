const std = @import("std");
const napi = @import("napi");

pub fn build(b: *std.Build) void {
    // Threads need the `atomics` and `bulk_memory` wasm features; with them
    // `addAddon` links a shared-memory module that uses wasi-threads.
    const target = b.standardTargetOptions(.{ .default_target = .{
        .cpu_arch = .wasm32,
        .os_tag = .wasi,
        .cpu_features_add = std.Target.wasm.featureSet(&.{ .atomics, .bulk_memory }),
    } });
    const addon = napi.addAddon(b, .{
        .name = "wasm-threads",
        .root_source_file = b.path("src/lib.zig"),
        .target = target,
        .optimize = b.standardOptimizeOption(.{}),
        .napi = b.dependency("napi", .{}),
    });
    addon.install(b); // zig-out/wasm-threads.wasm
}
