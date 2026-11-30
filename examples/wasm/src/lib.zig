//! A small addon without threads, used to exercise the WebAssembly target.

const std = @import("std");
const napi = @import("napi");

pub fn sum(a: i32, b: i32) i32 {
    return a + b;
}

pub fn greet(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    if (name.len == 0) return error.EmptyName;
    return std.fmt.allocPrint(alloc, "Hello, {s}!", .{name});
}

pub const Point = struct { x: f64, y: f64 };

pub fn midpoint(a: Point, b: Point) Point {
    return .{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2 };
}

pub fn mapInts(alloc: std.mem.Allocator, items: []const i32, f: napi.Function(fn (i32) i32)) ![]i32 {
    const out = try alloc.alloc(i32, items.len);
    for (items, out) |item, *slot| slot.* = try f.call(.{item});
    return out;
}

pub fn reverse(alloc: std.mem.Allocator, input: napi.Buffer) !napi.Buffer {
    const out = try alloc.dupe(u8, input.data);
    std.mem.reverse(u8, out);
    return .{ .data = out };
}

/// Typed array results also work where there is no `Buffer` (a browser).
pub fn scale(alloc: std.mem.Allocator, values: napi.TypedArray(f64), by: f64) !napi.TypedArray(f64) {
    const out = try alloc.alloc(f64, values.data.len);
    for (values.data, out) |v, *slot| slot.* = v * by;
    return .{ .data = out };
}

pub const Counter = struct {
    value: i64,

    pub fn init(start: ?i64) Counter {
        return .{ .value = start orelse 0 };
    }

    pub fn inc(self: *Counter) i64 {
        self.value += 1;
        return self.value;
    }
};

comptime {
    napi.module(@This());
}
