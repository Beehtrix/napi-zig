//! An addon for hosts that are not called `node`: built with dynamic host
//! binding (see build.zig), it finds the Node-API functions in whatever
//! process loads it - Electron, a renamed Node.js, an embedder. The
//! repository also builds it with import binding (delay-loaded on
//! Windows), which works in those hosts as well since 1.4.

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

/// How the addon reaches Node-API: "import" (bound by the loader),
/// "delay_load" (import binding on Windows: each function resolved on
/// first use from the executable or node.dll) or "dynamic".
pub fn binding() []const u8 {
    return @tagName(sys.binding);
}

/// Where the addon found Node-API: "executable", "node_dll", "libnode_dll"
/// or "module_scan" on Windows, "global_scope" elsewhere.
pub fn hostSource() []const u8 {
    return @tagName(sys.hostSource());
}

/// True when the addon was built to skip the well-known locations and
/// scan the loaded modules (`.host_lookup = .scan`, a testing aid).
pub fn scansModules() bool {
    return napi.config.dynamic_host_scan;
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
