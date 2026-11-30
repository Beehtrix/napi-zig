//! A root file that only makes sense for one platform, and whose public
//! signatures depend on the target. `zig build test-unit` generates its
//! declarations for two Windows targets from whatever machine runs the
//! build, and checks that each `.d.ts` describes its own target.

const std = @import("std");
const builtin = @import("builtin");
const napi = @import("napi");

comptime {
    // Compiling this file for the build machine (unless that is Windows)
    // would stop right here.
    if (builtin.os.tag != .windows) @compileError("this addon is Windows-only");
}

const windows = std.os.windows;

/// A window handle: 32 bits fit a JS number, 64 bits need a bigint.
pub const Handle = if (@sizeOf(usize) == 4) u32 else napi.BigInt(u64);

pub const Architecture = switch (builtin.cpu.arch) {
    .x86 => enum { x86 },
    .x86_64 => enum { x64 },
    .aarch64 => enum { arm64 },
    else => @compileError("unsupported architecture"),
};

pub fn architecture() Architecture {
    return @fromBackingInt(@intCast(0));
}

/// The handle of the calling process.
pub fn currentProcess() Handle {
    const raw = @intFromPtr(windows.GetCurrentProcess());
    return if (Handle == u32) @truncate(raw) else .{ .value = raw };
}

pub fn closeHandle(handle: Handle) bool {
    const raw: usize = if (Handle == u32) handle else @intCast(handle.value);
    return kernel32.CloseHandle(@ptrFromInt(raw)) != 0;
}

const kernel32 = struct {
    extern "kernel32" fn CloseHandle(handle: ?*anyopaque) callconv(.winapi) c_int;
};

comptime {
    napi.module(@This());
}
