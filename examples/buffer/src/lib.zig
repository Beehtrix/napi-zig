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

/// Negates a typed array in place.
pub fn negateInPlace(values: napi.TypedArray(f64)) void {
    for (values.data) |*v| v.* = -v.*;
}

/// Fills an `ArrayBuffer` in place, or only the first `count` bytes.
pub fn fillArrayBuffer(buffer: napi.ArrayBuffer, value: u8, count: ?u32) void {
    const n = @min(buffer.data.len, count orelse buffer.data.len);
    @memset(buffer.data[0..n], value);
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

/// Sums the bytes of a buffer with explicit SIMD.
///
/// Zig does not auto-vectorize scalar loops the way C compilers do, so a
/// hot loop over a large buffer is worth writing with `@Vector`: this one
/// is several times faster than `for (data) |b| total += b`.
pub fn sumBytes(input: napi.Buffer) u32 {
    const lanes = comptime std.simd.suggestVectorLength(u8) orelse 16;
    const Bytes = @Vector(lanes, u8);
    const Sums = @Vector(lanes, u32);

    const data = input.data;
    var sums: Sums = @splat(0);
    var i: usize = 0;
    while (i + lanes <= data.len) : (i += lanes) {
        const block: Bytes = data[i..][0..lanes].*;
        sums +%= @as(Sums, block);
    }
    var total: u32 = @reduce(.Add, sums);
    for (data[i..]) |byte| total +%= byte; // the tail, shorter than one vector
    return total;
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
