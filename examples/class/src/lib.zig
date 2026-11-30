//! Structs as JS classes: constructors, methods, properties, computed
//! accessors, inheritance by composition and strong references.

const std = @import("std");
const napi = @import("napi");

// --- classes -------------------------------------------------------------------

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

comptime {
    napi.module(@This());
}
