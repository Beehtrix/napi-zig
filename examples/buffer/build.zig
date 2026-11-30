const std = @import("std");
const napi = @import("napi");

pub fn build(b: *std.Build) void {
    const addon = napi.addAddon(b, .{
        .name = "buffer",
        .root_source_file = b.path("src/lib.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
        .napi = b.dependency("napi", .{}),
    });
    // zig-out/buffer.node + zig-out/index.d.ts
    addon.install(b);
}
