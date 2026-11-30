//! An addon for hosts that are not called `node`: built with dynamic host
//! binding (see build.zig), it finds the Node-API functions in whatever
//! process loads it - Electron, a renamed Node.js, an embedder.

const std = @import("std");
const napi = @import("napi");
// The raw Node-API declarations, for calls the framework does not wrap.
const sys = @import("napi-sys");

pub fn add(a: i32, b: i32) i32 {
    return a + b;
}

/// "dynamic" when Node-API is resolved at load time, "import" otherwise.
pub fn bindingMode() []const u8 {
    return if (napi.config.dynamic_host) "dynamic" else "import";
}

pub const HostInfo = struct {
    /// The runtime's release name, e.g. "node" (Electron reports "node" too;
    /// check `process.versions.electron` on the JS side).
    release: []const u8,
    major: u32,
    minor: u32,
    patch: u32,
    /// The highest Node-API version the host supports.
    napi_version: u32,
};

/// Describes the host through Node-API itself.
pub fn hostInfo(env: napi.Env) !HostInfo {
    var version: ?*const sys.napi_node_version = null;
    try env.check(sys.napi_get_node_version(env.raw, &version));
    var napi_version: u32 = 0;
    try env.check(sys.napi_get_version(env.raw, &napi_version));
    const v = version.?;
    return .{
        .release = if (v.release) |r| std.mem.span(r) else "unknown",
        .major = v.major,
        .minor = v.minor,
        .patch = v.patch,
        .napi_version = napi_version,
    };
}

comptime {
    napi.module(@This());
}
