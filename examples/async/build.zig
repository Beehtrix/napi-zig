const std = @import("std");
const napi = @import("napi");

pub fn build(b: *std.Build) void {
    const addon = napi.addAddon(b, .{
        .name = "async",
        .root_source_file = b.path("src/lib.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
        .napi = b.dependency("napi", .{}),
    });
    // zig-out/async.node + zig-out/index.d.ts
    addon.install(b);
}
