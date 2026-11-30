//! Finding Node-API in the running process (dynamic host binding).
//!
//! An addon built with `host_binding = .dynamic` imports nothing from its
//! host. When it is loaded, `locate` works out which module of the process
//! provides Node-API and `Provider.symbol` resolves each function from it.
//!
//! Windows, in order:
//!   1. the executable itself - `node.exe`, `electron.exe`, or whatever an
//!      application calls its bundled runtime;
//!   2. `node.dll` / `libnode.dll` - Node.js built as a shared library;
//!   3. every module loaded in the process - embedders that ship Node.js
//!      under yet another DLL name.
//! A module qualifies if it exports `napi_create_function`.
//!
//! Elsewhere the dynamic linker's global scope (`dlsym(RTLD_DEFAULT)`)
//! already covers all of these cases.

const std = @import("std");
const builtin = @import("builtin");

/// Where Node-API was found.
pub const Source = enum {
    /// Not found: the process does not export Node-API.
    none,
    executable,
    node_dll,
    libnode_dll,
    /// Found by walking the list of loaded modules.
    module_scan,
    /// POSIX: the global symbol scope of the process.
    global_scope,
};

pub const Provider = struct {
    source: Source,
    /// Windows: the module handle to resolve from.
    module: ?*anyopaque = null,

    pub fn symbol(provider: Provider, name: [*:0]const u8) ?*const anyopaque {
        if (provider.source == .none) return null;
        if (builtin.os.tag != .windows) return posixLookup(name);
        return win.GetProcAddress(provider.module, name);
    }
};

/// A function every Node-API host has had since version 1.
const probe = "napi_create_function";

/// `scan_only` skips the well-known locations and goes straight to the
/// module scan: a testing aid that exercises the fallback on an ordinary
/// Node.js, where step 1 would always succeed.
pub fn locate(scan_only: bool) Provider {
    if (builtin.os.tag != .windows) {
        return .{ .source = if (posixLookup(probe) != null) .global_scope else .none };
    }
    if (!scan_only) {
        const well_known = [_]struct { Source, ?[*:0]const u16 }{
            .{ .executable, null },
            .{ .node_dll, std.unicode.utf8ToUtf16LeStringLiteral("node.dll") },
            .{ .libnode_dll, std.unicode.utf8ToUtf16LeStringLiteral("libnode.dll") },
        };
        for (well_known) |entry| {
            const module = win.GetModuleHandleW(entry[1]) orelse continue;
            if (win.GetProcAddress(module, probe) != null) return .{ .source = entry[0], .module = module };
        }
    }
    return scanModules();
}

fn scanModules() Provider {
    const process = win.GetCurrentProcess();
    var stack_buffer: [512]?*anyopaque = undefined;
    var bytes_needed: u32 = 0;
    if (win.K32EnumProcessModules(process, &stack_buffer, @sizeOf(@TypeOf(stack_buffer)), &bytes_needed) == 0) {
        return .{ .source = .none };
    }
    // A process with more modules than fit gets the first 512 checked,
    // which in practice always includes the runtime.
    const count = @min(bytes_needed / @sizeOf(?*anyopaque), stack_buffer.len);
    for (stack_buffer[0..count]) |module| {
        if (module == null) continue;
        if (win.GetProcAddress(module, probe) != null) return .{ .source = .module_scan, .module = module };
    }
    return .{ .source = .none };
}

fn posixLookup(name: [*:0]const u8) ?*const anyopaque {
    // RTLD_DEFAULT is NULL on glibc/musl but ((void *)-2) on Darwin, where
    // a NULL handle finds nothing.
    const rtld_default: ?*anyopaque = if (builtin.os.tag.isDarwin())
        @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))))
    else
        null;
    return std.c.dlsym(rtld_default, name);
}

const win = struct {
    extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: ?*anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
    extern "kernel32" fn GetCurrentProcess() callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn K32EnumProcessModules(process: ?*anyopaque, modules: [*]?*anyopaque, size: u32, needed: *u32) callconv(.winapi) c_int;
};
