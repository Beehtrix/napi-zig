//! Functions, strings, optionals, structs, enums, unions, errors, callbacks,
//! dates, dictionaries and iterators: the everyday surface of napi-zig.

const std = @import("std");
const napi = @import("napi");

// --- constants -----------------------------------------------------------------

pub const VERSION = "0.1.0";
pub const MAX_ITEMS: u32 = 1024;

// --- plain functions -----------------------------------------------------------

/// Adds two 32-bit integers.
pub fn sum(a: i32, b: i32) i32 {
    return a + b;
}

pub fn average(values: []const f64) f64 {
    if (values.len == 0) return 0;
    var total: f64 = 0;
    for (values) |v| total += v;
    return total / @as(f64, @floatFromInt(values.len));
}

pub fn negate(value: bool) bool {
    return !value;
}

/// 64-bit integers are JS numbers as long as they are safe integers.
pub fn addU64(a: u64, b: u64) u64 {
    return a + b;
}

pub fn factorial(n: u32) u128 {
    var result: u128 = 1;
    var i: u128 = 2;
    while (i <= n) : (i += 1) result *= i;
    return result;
}

pub fn bigTimesTwo(value: napi.BigInt(i64)) napi.BigInt(i64) {
    return .{ .value = value.value * 2 };
}

// --- strings and allocation ----------------------------------------------------

/// Builds a greeting. The allocator is a per-call arena: the result is
/// copied into a JS string and the memory is released automatically.
pub fn greet(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    if (name.len == 0) return error.EmptyName;
    return std.fmt.allocPrint(alloc, "Hello, {s}!", .{name});
}

pub fn byteLength(text: []const u8) usize {
    return text.len;
}

pub fn splitWords(alloc: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, ' ');
    while (it.next()) |word| try words.append(alloc, word);
    return words.items;
}

// --- optionals -----------------------------------------------------------------

pub fn orDefault(value: ?i32, fallback: ?i32) i32 {
    return value orelse fallback orelse -1;
}

pub fn findIndex(haystack: []const i32, needle: i32) ?u32 {
    for (haystack, 0..) |item, i| {
        if (item == needle) return @intCast(i);
    }
    return null;
}

// --- structs, enums, unions, tuples --------------------------------------------

pub const Color = enum { red, green, blue };

/// A point in the plane. Plain structs cross the boundary as objects.
pub const Point = struct {
    x: f64,
    y: f64,
    /// Optional label; may be omitted.
    label: ?[]const u8 = null,
};

pub const Rect = struct {
    top_left: Point,
    bottom_right: Point,
    fill_color: Color = .red,
};

pub const Shape = union(enum) {
    circle: f64,
    square: f64,
    empty,
};

pub fn midpoint(a: Point, b: Point) Point {
    return .{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2, .label = a.label orelse b.label };
}

pub fn rectArea(rect: Rect) f64 {
    return @abs(rect.bottom_right.x - rect.top_left.x) * @abs(rect.bottom_right.y - rect.top_left.y);
}

pub fn describeRect(rect: Rect) Rect {
    return rect;
}

pub fn nextColor(color: Color) Color {
    return switch (color) {
        .red => .green,
        .green => .blue,
        .blue => .red,
    };
}

pub fn shapeArea(shape: Shape) f64 {
    return switch (shape) {
        .circle => |r| std.math.pi * r * r,
        .square => |side| side * side,
        .empty => 0,
    };
}

pub fn unitSquare() Shape {
    return .{ .square = 1 };
}

pub fn minMax(values: []const i32) struct { i32, i32 } {
    var min: i32 = std.math.maxInt(i32);
    var max: i32 = std.math.minInt(i32);
    for (values) |v| {
        min = @min(min, v);
        max = @max(max, v);
    }
    return .{ min, max };
}

pub fn dot(a: [3]f64, b: [3]f64) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

// --- dates, records, maps ------------------------------------------------------

pub fn addDays(date: napi.Date, days: f64) napi.Date {
    return .{ .ms = date.ms + days * 24 * 60 * 60 * 1000 };
}

pub fn unixSeconds(date: napi.Date) i64 {
    return date.seconds();
}

pub fn sumRecord(scores: napi.Record(f64)) f64 {
    var total: f64 = 0;
    for (scores.entries) |entry| total += entry.value;
    return total;
}

pub fn wordLengths(alloc: std.mem.Allocator, words: []const []const u8) !napi.Record(u32) {
    const entries = try alloc.alloc(napi.Record(u32).Entry, words.len);
    for (entries, words) |*entry, word| entry.* = .{ .key = word, .value = @intCast(word.len) };
    return .{ .entries = entries };
}

pub fn invertMap(alloc: std.mem.Allocator, map: napi.Map([]const u8, i32)) !napi.Map(i32, []const u8) {
    const Inverted = napi.Map(i32, []const u8);
    const entries = try alloc.alloc(Inverted.Entry, map.entries.len);
    for (entries, map.entries) |*out, in| out.* = .{ .key = in.value, .value = in.key };
    return .{ .entries = entries };
}

// --- errors --------------------------------------------------------------------

pub fn divide(a: f64, b: f64) !f64 {
    if (b == 0) return error.DivisionByZero;
    return a / b;
}

pub fn checkedSqrt(env: napi.Env, value: f64) !f64 {
    if (value < 0) return env.throw(.range_error, "cannot take the square root of {d}", .{value});
    return @sqrt(value);
}

// --- raw values, callbacks -----------------------------------------------------

pub fn typeName(value: napi.Value) ![]const u8 {
    return @tagName(try value.typeOf());
}

pub fn makeObject(env: napi.Env, key: [:0]const u8, value: napi.Value) !napi.Value {
    const object: napi.Value = .{ .env = env, .raw = try env.createObject() };
    try object.set(key, value);
    try object.set("answer", @as(i32, 42));
    return object;
}

pub fn mapInts(alloc: std.mem.Allocator, items: []const i32, f: napi.Function(fn (i32, u32) i32)) ![]i32 {
    const out = try alloc.alloc(i32, items.len);
    for (items, 0..) |item, i| out[i] = try f.call(.{ item, @intCast(i) });
    return out;
}

pub fn callWithGreeting(alloc: std.mem.Allocator, f: napi.Function(fn ([]const u8) []const u8)) ![]const u8 {
    return f.callAlloc(alloc, .{"hello from zig"});
}

// --- iterators -----------------------------------------------------------------

const FibIterator = struct {
    a: u64 = 0,
    b: u64 = 1,
    left: u32,

    pub fn next(self: *FibIterator) ?u64 {
        if (self.left == 0) return null;
        self.left -= 1;
        const value = self.a;
        self.a = self.b;
        self.b += value;
        return value;
    }
};

/// A lazy JS iterable backed by a Zig iterator.
pub fn fibonacci(count: u32) napi.Iterator(FibIterator) {
    return .{ .state = .{ .left = count } };
}

var live_word_iterators = std.atomic.Value(i32).init(0);

const WordIterator = struct {
    text: []u8,
    tokens: std.mem.TokenIterator(u8, .scalar),

    pub fn next(self: *WordIterator, alloc: std.mem.Allocator) !?[]const u8 {
        const word = self.tokens.next() orelse return null;
        if (std.mem.eql(u8, word, "boom")) return error.Boom;
        return try std.ascii.allocUpperString(alloc, word);
    }

    pub fn deinit(self: *WordIterator) void {
        napi.allocator.free(self.text);
        _ = live_word_iterators.fetchSub(1, .monotonic);
    }
};

pub fn upperWords(text: []const u8) !napi.Iterator(WordIterator) {
    const copy = try napi.allocator.dupe(u8, text);
    _ = live_word_iterators.fetchAdd(1, .monotonic);
    return .{ .state = .{ .text = copy, .tokens = std.mem.tokenizeScalar(u8, copy, ' ') } };
}

pub fn liveWordIterators() i32 {
    return live_word_iterators.load(.monotonic);
}

comptime {
    napi.module(@This());
}
