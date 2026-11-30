//! Binary data: `Buffer`, `ArrayBuffer`, typed arrays, zero-copy results.

const std = @import("std");
const napi = @import("napi");

// --- binary data ---------------------------------------------------------------

pub fn xorBuffer(alloc: std.mem.Allocator, input: napi.Buffer, key: u8) !napi.Buffer {
    const out = try alloc.dupe(u8, input.data);
    for (out) |*byte| byte.* ^= key;
    return .{ .data = out };
}

/// Mutates the caller's buffer in place (zero-copy view).
pub fn fillBuffer(target: napi.Buffer, value: u8) void {
    @memset(target.data, value);
}

pub fn sumFloat64(values: napi.TypedArray(f64)) f64 {
    var total: f64 = 0;
    for (values.data) |v| total += v;
    return total;
}

pub fn range(alloc: std.mem.Allocator, n: u32) !napi.TypedArray(u32) {
    const data = try alloc.alloc(u32, n);
    for (data, 0..) |*slot, i| slot.* = @intCast(i);
    return .{ .data = data };
}

pub fn arrayBufferLength(buffer: napi.ArrayBuffer) usize {
    return buffer.data.len;
}

/// Hands the allocation to JS without copying; it is freed when the Buffer
/// is garbage collected.
pub fn zeroCopyBuffer(len: u32, fill: u8) !napi.OwnedBuffer {
    const data = try napi.allocator.alloc(u8, len);
    @memset(data, fill);
    return .{ .data = data, .allocator = napi.allocator };
}

comptime {
    napi.module(@This());
}
