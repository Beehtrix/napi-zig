//! Benchmark workloads, napi-zig version. The same functions exist in
//! `../c/addon.c` (hand-written Node-API), `../rs` (napi-rs) and `../run.mjs`
//! (plain JavaScript).

const std = @import("std");
const napi = @import("napi");

pub fn add(a: i32, b: i32) i32 {
    return a +% b;
}

pub fn greet(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "Hello, {s}!", .{name});
}

pub fn sumArray(values: []const f64) f64 {
    var total: f64 = 0;
    for (values) |v| total += v;
    return total;
}

/// Sums bytes with explicit SIMD. Zig 0.17 does not auto-vectorize the
/// obvious scalar loop (`sumBufferScalar` below), so hot loops over large
/// buffers are written with `@Vector`: each step widens a block of bytes
/// into u32 lanes and adds them to a vector accumulator.
pub fn sumBuffer(buffer: napi.Buffer) u32 {
    const lanes = comptime std.simd.suggestVectorLength(u8) orelse 16;
    const Bytes = @Vector(lanes, u8);
    const Sums = @Vector(lanes, u32);

    const data = buffer.data;
    var sums: Sums = @splat(0);
    var i: usize = 0;
    while (i + lanes <= data.len) : (i += lanes) {
        const block: Bytes = data[i..][0..lanes].*;
        sums +%= @as(Sums, block);
    }
    var total: u32 = @reduce(.Add, sums);
    for (data[i..]) |byte| total +%= byte;
    return total;
}

/// The straightforward loop, for comparison.
pub fn sumBufferScalar(buffer: napi.Buffer) u32 {
    var total: u32 = 0;
    for (buffer.data) |byte| total +%= byte;
    return total;
}

pub const Point = struct { x: f64, y: f64 };

pub fn midpoint(a: Point, b: Point) Point {
    return .{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2 };
}

pub fn fib(n: u32) u32 {
    return if (n < 2) n else fib(n - 1) + fib(n - 2);
}

pub const Counter = struct {
    value: i32,

    pub fn init(start: i32) Counter {
        return .{ .value = start };
    }

    pub fn inc(self: *Counter) i32 {
        self.value +%= 1;
        return self.value;
    }
};

comptime {
    napi.module(@This());
}
