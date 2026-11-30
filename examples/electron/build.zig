const std = @import("std");
const napi = @import("napi");

pub fn build(b: *std.Build) void {
    const addon = napi.addAddon(b, .{
        .name = "electron",
        .root_source_file = b.path("src/lib.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
        .napi = b.dependency("napi", .{}),
        // Resolve Node-API in the running process instead of importing it
        // from an executable named `node.exe`.
        .host_binding = .dynamic,
    });
    addon.install(b);
}
