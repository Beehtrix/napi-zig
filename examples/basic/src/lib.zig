//! The napi-zig showcase addon: every feature of the framework, exercised by
//! the node:test suite in `../test`.

const std = @import("std");
const napi = @import("napi");

// --- constants ---------------------------------------------------------------

pub const VERSION = "0.1.0";
pub const MAX_ITEMS: u32 = 1024;

// --- plain functions ---------------------------------------------------------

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

// --- strings and allocation --------------------------------------------------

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

// --- optionals ---------------------------------------------------------------

pub fn orDefault(value: ?i32, fallback: ?i32) i32 {
    return value orelse fallback orelse -1;
}

pub fn findIndex(haystack: []const i32, needle: i32) ?u32 {
    for (haystack, 0..) |item, i| {
        if (item == needle) return @intCast(i);
    }
    return null;
}

// --- structs, enums, unions, tuples -------------------------------------------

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

// --- binary data -------------------------------------------------------------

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

// --- errors ------------------------------------------------------------------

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

// --- classes -----------------------------------------------------------------

var live_counters = std.atomic.Value(i32).init(0);

/// A counter with a name. Structs with pub fns become JS classes.
pub const Counter = struct {
    /// Current value; readable and writable from JS.
    value: i64,
    step: i64 = 1,
    name: []u8,
    _allocator: std.mem.Allocator,

    pub fn init(start: i64, name: ?[]const u8) !Counter {
        const allocator = napi.allocator;
        _ = live_counters.fetchAdd(1, .monotonic);
        return .{
            .value = start,
            .name = try allocator.dupe(u8, name orelse "counter"),
            ._allocator = allocator,
        };
    }

    /// Called when the JS object is garbage collected.
    pub fn deinit(self: *Counter) void {
        self._allocator.free(self.name);
        _ = live_counters.fetchSub(1, .monotonic);
    }

    /// Adds `step` and returns the new value.
    pub fn inc(self: *Counter) i64 {
        self.value += self.step;
        return self.value;
    }

    pub fn add(self: *Counter, amount: i64) !i64 {
        self.value = std.math.add(i64, self.value, amount) catch return error.Overflow;
        return self.value;
    }

    pub fn get(self: Counter) i64 {
        return self.value;
    }

    pub fn describe(self: *const Counter, alloc: std.mem.Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "{s}={d}", .{ self.name, self.value });
    }

    pub fn isGreater(self: *const Counter, other: *const Counter) bool {
        return self.value > other.value;
    }

    /// Static factory: returns a new JS instance.
    pub fn withStep(start: i64, step: i64) !Counter {
        var counter = try init(start, null);
        counter.step = step;
        return counter;
    }

    pub fn liveCount() i32 {
        return live_counters.load(.monotonic);
    }
};

/// A class without `init` is constructed from an object of its fields.
pub const Vec2 = struct {
    x: f64 = 0,
    y: f64 = 0,

    pub fn length(self: Vec2) f64 {
        return @sqrt(self.x * self.x + self.y * self.y);
    }

    pub fn scale(self: *Vec2, factor: f64) void {
        self.x *= factor;
        self.y *= factor;
    }

    pub fn plus(self: Vec2, other: Vec2) Vec2 {
        return .{ .x = self.x + other.x, .y = self.y + other.y };
    }
};

/// Computed properties and returning an existing instance.
pub const Temperature = struct {
    celsius: f64,

    pub const napi_accessors = .{
        .fahrenheit = .{ .get = getFahrenheit, .set = setFahrenheit },
        .is_freezing = .{ .get = isFreezing },
    };

    pub fn init(celsius: f64) Temperature {
        return .{ .celsius = celsius };
    }

    fn getFahrenheit(self: *const Temperature) f64 {
        return self.celsius * 9 / 5 + 32;
    }

    fn setFahrenheit(self: *Temperature, value: f64) !void {
        if (value < -459.67) return error.BelowAbsoluteZero;
        self.celsius = (value - 32) * 5 / 9;
    }

    fn isFreezing(self: Temperature) bool {
        return self.celsius <= 0;
    }

    /// Returns `this`, so calls can be chained.
    pub fn warm(self: *Temperature, by: f64) *Temperature {
        self.celsius += by;
        return self;
    }
};

var live_animals = std.atomic.Value(i32).init(0);

pub const Animal = struct {
    name: []u8,
    legs: u32,

    pub fn init(name: []const u8, legs: u32) !Animal {
        _ = live_animals.fetchAdd(1, .monotonic);
        return .{ .name = try napi.allocator.dupe(u8, name), .legs = legs };
    }

    pub fn deinit(self: *Animal) void {
        napi.allocator.free(self.name);
        _ = live_animals.fetchSub(1, .monotonic);
    }

    pub fn describe(self: *const Animal, alloc: std.mem.Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "{s} has {d} legs", .{ self.name, self.legs });
    }

    pub fn rename(self: *Animal, name: []const u8) !void {
        const copy = try napi.allocator.dupe(u8, name);
        napi.allocator.free(self.name);
        self.name = copy;
    }

    pub fn kingdom() []const u8 {
        return "animalia";
    }

    pub fn liveCount() i32 {
        return live_animals.load(.monotonic);
    }
};

/// `class Dog extends Animal`: the base is embedded, not inherited.
pub const Dog = struct {
    pub const napi_extends = Animal;

    tricks: u32 = 0,
    animal: Animal,

    pub fn init(name: []const u8) !Dog {
        return .{ .animal = try Animal.init(name, 4) };
    }

    pub fn learn(self: *Dog) u32 {
        self.tricks += 1;
        return self.tricks;
    }

    /// Overrides `Animal.describe`.
    pub fn describe(self: *const Dog, alloc: std.mem.Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "{s} the dog knows {d} tricks", .{ self.animal.name, self.tricks });
    }
};

/// Accepts an `Animal` or anything derived from it.
pub fn legCount(animal: *const Animal) u32 {
    return animal.legs;
}

/// Keeps another instance alive with a strong reference.
pub const Leash = struct {
    dog: napi.Reference(Dog),
    length: f64,

    pub fn init(dog: napi.Reference(Dog), length: f64) Leash {
        return .{ .dog = dog, .length = length };
    }

    pub fn deinit(self: *Leash, env: napi.Env) void {
        self.dog.deinit(env);
    }

    pub fn teach(self: *Leash) u32 {
        return self.dog.ptr.learn();
    }
};

pub fn sumCounters(a: *const Counter, b: *const Counter) i64 {
    return a.value + b.value;
}

// --- async -------------------------------------------------------------------

fn fibWork(n: u32) u64 {
    return if (n < 2) n else fibWork(n - 1) + fibWork(n - 2);
}

/// Computes a Fibonacci number on a worker thread.
pub fn fibAsync(n: u32) napi.Async(u64) {
    return .spawn(fibWork, .{n});
}

fn shoutWork(alloc: std.mem.Allocator, text: []const u8, times: u32) ![]const u8 {
    if (times == 0) return error.NothingToShout;
    const upper = try std.ascii.allocUpperString(alloc, text);
    var out: std.ArrayList(u8) = .empty;
    for (0..times) |_| try out.appendSlice(alloc, upper);
    return out.items;
}

/// Arguments (here a string) stay valid until the promise settles.
pub fn shoutAsync(text: []const u8, times: u32) napi.Async([]const u8) {
    return .spawn(shoutWork, .{ text, times });
}

fn statsWork(values: []const f64) Point {
    var min = std.math.inf(f64);
    var max = -std.math.inf(f64);
    for (values) |v| {
        min = @min(min, v);
        max = @max(max, v);
    }
    return .{ .x = min, .y = max };
}

pub fn statsAsync(values: []const f64) !napi.Async(Point) {
    if (values.len == 0) return error.EmptyInput;
    return .spawn(statsWork, .{values});
}

fn spinWork(token: napi.CancelToken, iterations: u64) !u64 {
    var i: u64 = 0;
    while (i < iterations) : (i += 1) {
        if (i % 1024 == 0 and token.isCancelled()) return error.Cancelled;
        std.atomic.spinLoopHint();
    }
    return i;
}

/// A long computation that can be cancelled with an `AbortSignal`.
pub fn spin(iterations: u64, signal: ?napi.AbortSignal) napi.Async(u64) {
    return napi.Async(u64).spawn(spinWork, .{iterations}).cancelOn(signal);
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

// --- env cleanup hooks ---------------------------------------------------------

var teardowns = std.atomic.Value(u32).init(0);

fn onTeardown(counter: *std.atomic.Value(u32)) void {
    _ = counter.fetchAdd(1, .monotonic);
}

/// Registers a hook that runs when the calling env (e.g. a worker thread)
/// shuts down.
pub fn trackTeardown(env: napi.Env) !void {
    try env.addCleanupHook(&teardowns, onTeardown);
}

pub fn teardownCount() u32 {
    return teardowns.load(.monotonic);
}

// --- promises ------------------------------------------------------------------

/// A promise settled by hand.
pub fn resolvedWith(env: napi.Env, value: i32) !napi.Promise(i32) {
    const deferred = try napi.Deferred(i32).init(env);
    try deferred.resolve(env, value);
    return deferred.promise();
}

const Doubler = struct {
    deferred: napi.Deferred(i32),

    fn onResolved(self: *Doubler, env: napi.Env, value: i32) !void {
        defer napi.allocator.destroy(self);
        try self.deferred.resolve(env, value * 2);
    }

    fn onRejected(self: *Doubler, env: napi.Env, reason: napi.Value) !void {
        defer napi.allocator.destroy(self);
        try self.deferred.rejectValue(env, reason);
    }
};

/// Awaits a JS promise (or thenable, or plain value) from Zig and returns a
/// new promise for twice its value.
pub fn doubleLater(env: napi.Env, input: napi.Promise(i32)) !napi.Promise(i32) {
    const state = try napi.allocator.create(Doubler);
    errdefer napi.allocator.destroy(state);
    state.* = .{ .deferred = try .init(env) };
    try input.then(state, Doubler.onResolved, Doubler.onRejected);
    return state.deferred.promise();
}

// --- thread-safe functions -----------------------------------------------------

const Progress = napi.ThreadsafeFunction(fn (u32, []const u8) void);

fn countdownThread(from: u32, progress: Progress) void {
    defer progress.release();
    var buf: [32]u8 = undefined;
    var i = from;
    while (i > 0) : (i -= 1) {
        const label = std.fmt.bufPrint(&buf, "tick {d}", .{i}) catch unreachable;
        progress.callBlocking(.{ i, label }) catch return;
    }
    progress.callBlocking(.{ 0, "done" }) catch return;
}

/// Calls `progress` from a background thread, `from` + 1 times.
pub fn countdown(from: u32, progress: Progress) !void {
    errdefer progress.release();
    const thread = try std.Thread.spawn(.{}, countdownThread, .{ from, progress });
    thread.detach();
}

/// Like `countdown`, with the callback first.
pub fn countdownFrom(progress: Progress, from: u32) !void {
    return countdown(from, progress);
}

comptime {
    napi.module(@This());
}
