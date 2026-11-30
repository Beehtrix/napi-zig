const std = @import("std");
const napi = @import("napi");

pub fn build(b: *std.Build) void {
    // zig build -Dtarget=wasm32-wasi   -> zig-out/wasm.wasm
    const addon = napi.addAddon(b, .{
        .name = "wasm",
        .root_source_file = b.path("src/lib.zig"),
        .target = b.standardTargetOptions(.{ .default_target = .{ .cpu_arch = .wasm32, .os_tag = .wasi } }),
        .optimize = b.standardOptimizeOption(.{}),
        .napi = b.dependency("napi", .{}),
    });
    addon.install(b);
}
