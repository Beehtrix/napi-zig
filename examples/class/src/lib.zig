//! Structs as JS classes: constructors, methods, properties, computed and
//! static accessors, generic classes, inheritance by composition and
//! strong references.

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

var temperature_precision = std.atomic.Value(u8).init(1);

/// Computed properties and returning an existing instance.
pub const Temperature = struct {
    celsius: f64,

    pub const napi_accessors = .{
        .fahrenheit = .{ .get = getFahrenheit, .set = setFahrenheit },
        .is_freezing = .{ .get = isFreezing },
    };

    /// Properties of the class itself: `Temperature.precision`.
    pub const napi_static_accessors = .{
        .precision = .{ .get = getPrecision, .set = setPrecision },
        .absolute_zero = .{ .get = absoluteZero },
    };

    /// Decimal places `format` prints.
    fn getPrecision() u8 {
        return temperature_precision.load(.monotonic);
    }

    fn setPrecision(digits: u8) !void {
        if (digits > 6) return error.TooPrecise;
        temperature_precision.store(digits, .monotonic);
    }

    /// In degrees Celsius.
    fn absoluteZero() f64 {
        return -273.15;
    }

    pub fn format(self: *const Temperature, alloc: std.mem.Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "{d:.[1]} °C", .{ self.celsius, temperature_precision.load(.monotonic) });
    }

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

// --- generic classes ---------------------------------------------------------

/// A stack of `T`. Each instantiation the root file exports is a class
/// of its own, named after the declaration that exports it; this
/// interface is what they all implement.
fn Stack(comptime T: type) type {
    return struct {
        items: std.ArrayList(T) = .empty,

        const Self = @This();

        pub fn init() Self {
            return .{};
        }

        pub fn deinit(self: *Self) void {
            if (T == []const u8) {
                for (self.items.items) |item| napi.allocator.free(item);
            }
            self.items.deinit(napi.allocator);
        }

        pub fn push(self: *Self, item: T) !void {
            const owned = if (T == []const u8) try napi.allocator.dupe(u8, item) else item;
            try self.items.append(napi.allocator, owned);
        }

        /// The last item, removed; null when empty.
        pub fn pop(self: *Self, alloc: std.mem.Allocator) !?T {
            const item = self.items.pop() orelse return null;
            if (T != []const u8) return item;
            defer napi.allocator.free(item);
            return try alloc.dupe(u8, item);
        }

        pub fn size(self: *const Self) usize {
            return self.items.items.len;
        }

        /// Moves every item of `other` (of the same class) onto this stack.
        pub fn takeAll(self: *Self, other: *Self) !void {
            try self.items.appendSlice(napi.allocator, other.items.items);
            other.items.clearRetainingCapacity();
        }
    };
}

pub const NumberStack = Stack(f64);
pub const StringStack = Stack([]const u8);
/// A second name for the same class.
pub const FloatStack = NumberStack;

/// Generic classes in signatures are named after their export, too.
pub fn sumStack(stack: *const NumberStack) f64 {
    var total: f64 = 0;
    for (stack.items.items) |item| total += item;
    return total;
}

pub fn sumCounters(a: *const Counter, b: *const Counter) i64 {
    return a.value + b.value;
}

/// A ticket: members keyed by symbols, and per-member attributes (1.8).
pub const Ticket = struct {
    id: u32,
    uses: u32 = 0,
    closed: bool = false,

    pub const napi_members = .{
        // `ticket.id = 2` throws in strict code: no setter.
        .id = .{ .writable = false },
        // Left out of `for...in` and the like.
        .uses = .{ .enumerable = false },
        // Object.prototype.toString.call(ticket) == '[object Ticket]'
        .tag = .{ .symbol = .to_string_tag },
        // +ticket, `${ticket}`
        .toPrimitive = .{ .symbol = .to_primitive },
        // `for (const n of ticket)`, `[...ticket]`
        .punches = .{ .symbol = .iterator },
        // Shared between addons and JS through the symbol registry.
        .owner = .{ .symbol_for = "napi-zig.example.owner" },
        // A method that cannot be reassigned, listed by `for...in`.
        .describe = .{ .writable = false, .enumerable = true },
        // Named differently in JS.
        .useOnce = .{ .name = "punch" },
        // `value instanceof Ticket`, decided here.
        .isTicket = .{ .symbol = .has_instance },
    };
    pub const napi_accessors = .{
        .tag = .{ .get = getTag },
        .owner = .{ .get = getOwner, .set = setOwner },
    };

    var owners: [16]u32 = @splat(0);

    pub fn init(id: u32) Ticket {
        return .{ .id = id };
    }

    fn getTag(_: *const Ticket) []const u8 {
        return "Ticket";
    }

    fn getOwner(self: *const Ticket) u32 {
        return owners[self.id % owners.len];
    }

    fn setOwner(self: *Ticket, owner: u32) void {
        owners[self.id % owners.len] = owner;
    }

    pub fn toPrimitive(self: *const Ticket, hint: []const u8) napi.Typed(Primitive, "number | string") {
        if (std.mem.eql(u8, hint, "string")) return .{ .value = .{ .text = "ticket #" } };
        return .{ .value = .{ .number = self.id } };
    }

    pub fn close(self: *Ticket) void {
        self.closed = true;
    }

    /// 1, 2, ... up to the number of uses.
    pub fn punches(self: *const Ticket) napi.Iterator(PunchCount) {
        return .{ .state = .{ .last = self.uses } };
    }

    const PunchCount = struct {
        at: u32 = 0,
        last: u32,

        pub fn next(self: *PunchCount) ?u32 {
            if (self.at == self.last) return null;
            self.at += 1;
            return self.at;
        }
    };
    pub fn describe(self: *const Ticket, alloc: std.mem.Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "ticket {d}, used {d} times", .{ self.id, self.uses });
    }

    pub fn useOnce(self: *Ticket) !u32 {
        if (self.closed) return error.Closed;
        self.uses += 1;
        return self.uses;
    }

    /// Instances count as tickets, and so does any object with an own
    /// numeric `id`.
    pub fn isTicket(env: napi.Env, this: napi.This, value: napi.Value) !bool {
        if (try value.typeOf() != .object) return false;
        // The ordinary check: is `Ticket.prototype` on the prototype chain?
        const prototype = try this.value.get("prototype");
        var current = value.raw;
        while (true) {
            var next: napi.c.napi_value = null;
            try env.check(napi.c.napi_get_prototype(env.raw, current, &next));
            if (try env.typeOf(next) != .object) break;
            var same = false;
            try env.check(napi.c.napi_strict_equals(env.raw, next, prototype.raw, &same));
            if (same) return true;
            current = next;
        }
        var own = false;
        try env.check(napi.c.napi_has_own_property(env.raw, value.raw, try env.createString("id"), &own));
        return own and try (try value.get("id")).typeOf() == .number;
    }
};

/// What `toPrimitive` returns: a number or a string.
const Primitive = union(enum) {
    number: u32,
    text: []const u8,

    pub fn toNapi(self: Primitive, env: napi.Env) napi.Error!napi.c.napi_value {
        return switch (self) {
            .number => |n| napi.toJs(env, n),
            .text => |t| napi.toJs(env, t),
        };
    }
};

comptime {
    napi.module(@This());
}

/// A class JS cannot construct (`napi_constructor = false`, 1.9): its
/// instances come from `Voucher.issue`, which numbers them.
pub const Voucher = struct {
    number: u32,

    pub const napi_constructor = false;

    var issued: u32 = 0;

    pub fn issue() Voucher {
        issued += 1;
        return .{ .number = issued };
    }

    pub fn next(self: *const Voucher) Voucher {
        _ = self;
        return issue();
    }
};

// --- classes defined at run time (1.10) ----------------------------------------

/// What the accessors of a run-time unit class are bound to (`napi.bind`):
/// the env owns it and releases it at teardown.
const Scale = struct {
    factor: f64,

    pub fn deinit(self: *Scale) void {
        _ = self;
        _ = scales_released.fetchAdd(1, .monotonic);
    }
};

var scales_released: std.atomic.Value(u32) = .init(0);

fn constructUnit(this: napi.This, symbol: []const u8, ratio: f64) !void {
    try this.value.set("symbol", symbol);
    try this.value.set("ratio", ratio);
}

fn ratioOf(this: napi.This) !f64 {
    return (try this.value.get("ratio")).as(f64, undefined);
}

fn toBase(this: napi.This, amount: f64) !f64 {
    return amount * try ratioOf(this);
}

fn scaledRatio(scale: *const Scale, this: napi.This) !f64 {
    return scale.factor * try ratioOf(this);
}

fn setFactor(scale: *Scale, factor: f64) !void {
    if (!(factor > 0)) return error.FactorMustBePositive;
    scale.factor = factor;
}

fn baseUnit(scale: *const Scale, alloc: std.mem.Allocator) ![]const u8 {
    return std.fmt.allocPrint(alloc, "base x{d}", .{scale.factor});
}

/// A class made at run time (napi.defineClass), named `name`: instances
/// get `symbol` and `ratio` from the constructor, `toBase(amount)` is a
/// method, and `scaled` an accessor bound to a scale shared by the class
/// (setting it changes the factor for every instance); `Class.base()` is
/// static.
pub fn defineUnitClass(env: napi.Env, name: []const u8, factor: f64) !napi.Typed(napi.Value, "UnitClass") {
    const scale = try napi.bind(env, Scale{ .factor = factor });
    return .{
        .value = try napi.defineClass(env, name, constructUnit, &[_]napi.Property{
            .method("toBase", toBase, null),
            .accessor("scaled", scaledRatio, setFactor, scale),
            // (A call on a decl literal needs the type spelled out.)
            napi.Property.method("base", baseUnit, scale).with(.{ .static = true }),
            .value("system", try env.createString("metric")),
            napi.Property.value("version", try napi.toJs(env, @as(u32, 1))).with(.{ .static = true, .writable = false }),
        }),
    };
}

/// The constructor `defineUnitClass` returns.
pub const UnitClass = napi.Typed(napi.Value, "{ new (symbol: string, ratio: number): Unit; base(): string; readonly version: number }");

/// An instance of a class `defineUnitClass` made.
pub const Unit = napi.Typed(napi.Value, "{ symbol: string; ratio: number; scaled: number; system: string; toBase(amount: number): number }");

/// How many scales bound by `defineUnitClass` were released: each env
/// releases its own when it is torn down.
pub fn releasedScales() u32 {
    return scales_released.load(.monotonic);
}

fn labelOf(label: *const Label) []const u8 {
    return label.text;
}

/// Owns its text: freed with the env, like any data bound with napi.bind.
const Label = struct {
    text: []const u8,

    pub fn deinit(self: *Label) void {
        napi.allocator.free(self.text);
    }
};

fn tagged(this: napi.This) !bool {
    return try (try this.value.get("tag")).typeOf() != .undefined;
}

/// Adds properties to `object` at run time (napi.defineProperties): a
/// `label` getter bound to a copy of `text`, a symbol-keyed getter, and a
/// hidden method.
pub fn decorate(env: napi.Env, object: napi.Value, text: []const u8) !void {
    const copy = try napi.allocator.dupe(u8, text);
    const label = napi.bind(env, Label{ .text = copy }) catch |err| {
        napi.allocator.free(copy);
        return err;
    };
    try napi.defineProperties(object, &[_]napi.Property{
        .accessor("label", labelOf, null, label),
        napi.Property.accessor(try napi.Symbol.forKey(env, "class.example.label"), labelOf, null, label).with(.{ .enumerable = false }),
        napi.Property.method("isTagged", tagged, null).with(.{ .writable = false }),
    });
}

/// What another addon's wrapped object looks like to this one: an object
/// `napi_wrap`ped with a pointer that is not a napi-zig instance. Methods,
/// field accessors and `napi_accessors` must refuse it as a receiver.
pub fn foreignWrapped(env: napi.Env) !napi.Value {
    const object = try env.createObject();
    try env.check(napi.sys.napi_wrap(env.raw, object, &foreign_payload, null, null, null));
    return .{ .env = env, .raw = object };
}

var foreign_payload: [4]usize = .{ 0x4141414141414141 & std.math.maxInt(usize), 0x4242424242424242 & std.math.maxInt(usize), 0, 0 };

// --- generator classes (1.12) -----------------------------------------------

var live_fibs = std.atomic.Value(i32).init(0);

/// Fibonacci numbers. `napi_iterator = .sync` makes instances iterators:
/// `next`, `ret` and `throw` are the generator's hooks, not methods.
pub const Fib = struct {
    current: u64 = 0,
    following: u64 = 1,
    /// Ends the sequence after this many numbers (0: never).
    limit: u32 = 0,
    produced: u32 = 0,
    /// What `return()` and `throw()` did, for the tests.
    log: std.ArrayList(u8) = .empty,

    pub const napi_iterator = .sync;

    pub fn init(limit: ?u32) Fib {
        _ = live_fibs.fetchAdd(1, .monotonic);
        return .{ .limit = limit orelse 0 };
    }

    pub fn deinit(self: *Fib) void {
        self.log.deinit(napi.allocator);
        _ = live_fibs.fetchSub(1, .monotonic);
    }

    /// The next number; `next(n)` first skips `n` numbers.
    pub fn next(self: *Fib, skip: ?u32) !?u64 {
        for (0..skip orelse 0) |_| _ = try self.advance() orelse return null;
        return self.advance();
    }

    fn advance(self: *Fib) !?u64 {
        if (self.limit != 0 and self.produced == self.limit) return null;
        if (self.current > 1 << 50) return error.TooBig;
        self.produced += 1;
        const value = self.following;
        self.following += self.current;
        self.current = value;
        return value;
    }

    /// `return(reason)`: the final value is the reason, upper-cased.
    pub fn ret(self: *Fib, alloc: std.mem.Allocator, reason: ?[]const u8) !?[]const u8 {
        try self.log.appendSlice(napi.allocator, "return;");
        const text = reason orelse return null;
        return try std.ascii.allocUpperString(alloc, text);
    }

    /// `throw(error)`: a string restarts the sequence, anything else is
    /// thrown back (and closes the generator).
    pub fn throw(self: *Fib, env: napi.Env, thrown: napi.Captured) !napi.Outcome(?u64) {
        try self.log.appendSlice(napi.allocator, "throw;");
        if (try (try thrown.value(env)).typeOf() != .string) return .{ .threw = thrown };
        thrown.deinitOnJsThread(env);
        self.* = .{ .limit = self.limit, .log = self.log };
        return .{ .returned = try self.advance() };
    }

    pub fn history(self: *const Fib) []const u8 {
        return self.log.items;
    }

    pub fn toJSON(self: *const Fib) [2]u64 {
        return .{ self.current, self.following };
    }
};

pub fn liveFibs() i32 {
    return live_fibs.load(.monotonic);
}

/// A generator without `ret` / `throw` hooks: the defaults close it.
pub const Letters = struct {
    text: []u8,
    at: usize = 0,

    pub const napi_iterator = .sync;

    pub fn init(text: []const u8) !Letters {
        return .{ .text = try napi.allocator.dupe(u8, text) };
    }

    pub fn deinit(self: *Letters) void {
        napi.allocator.free(self.text);
    }

    pub fn next(self: *Letters, alloc: std.mem.Allocator) !?[]const u8 {
        if (self.at == self.text.len) return null;
        self.at += 1;
        return try alloc.dupe(u8, self.text[self.at - 1 .. self.at]);
    }
};

// --- generator classes and napi_extends (1.15) ------------------------------

var live_tapes = std.atomic.Value(i32).init(0);

/// A plain class that generator classes extend.
pub const Tape = struct {
    _label: []u8,
    /// Items read through this tape, by any class derived from it.
    reads: u32 = 0,

    pub fn init(title: []const u8) !Tape {
        const copy = try napi.allocator.dupe(u8, title);
        _ = live_tapes.fetchAdd(1, .monotonic);
        return .{ ._label = copy };
    }

    pub fn deinit(self: *Tape) void {
        napi.allocator.free(self._label);
        _ = live_tapes.fetchSub(1, .monotonic);
    }

    pub fn label(self: *const Tape) []const u8 {
        return self._label;
    }

    pub fn liveCount() i32 {
        return live_tapes.load(.monotonic);
    }
};

/// A generator class that extends a plain class: `Countdown extends Tape`,
/// and its instances are iterators. Its prototype inherits `Tape`'s, so
/// it has `next`, `return`, `throw` and `[Symbol.iterator]` of its own but
/// not the iterator helpers of `Iterator.prototype`.
pub const Countdown = struct {
    pub const napi_extends = Tape;
    pub const napi_iterator = .sync;

    tape: Tape,
    left: u32,

    pub fn init(title: []const u8, from: u32) !Countdown {
        return .{ .tape = try Tape.init(title), .left = from };
    }

    pub fn deinit(self: *Countdown) void {
        self.tape.deinit();
    }

    pub fn next(self: *Countdown) ?u32 {
        if (self.left == 0) return null;
        self.tape.reads += 1;
        defer self.left -= 1;
        return self.left;
    }

    /// `return()`: the final value is what was left.
    pub fn ret(self: *Countdown) ?u32 {
        return self.left;
    }
};

/// A plain class that extends a generator class: it inherits the protocol
/// (`Fib`'s hooks run on its embedded `Fib`) and adds a method. Without a
/// `deinit` of its own, `Fib`'s runs.
pub const ScaledFib = struct {
    pub const napi_extends = Fib;

    fib: Fib,
    factor: u32,

    pub fn init(factor: u32, limit: ?u32) ScaledFib {
        return .{ .fib = Fib.init(limit), .factor = factor };
    }

    /// The last number, scaled.
    pub fn scaled(self: *const ScaledFib) u64 {
        return self.fib.current * self.factor;
    }
};

/// A generator class that extends another: its hooks replace `Fib`'s (the
/// item type stays the same), and it has an iteration state of its own,
/// apart from `Fib`'s (which `Fib.prototype.next.call(even)` uses).
pub const EvenFib = struct {
    pub const napi_extends = Fib;
    pub const napi_iterator = .sync;

    fib: Fib,
    skipped: u32 = 0,

    pub fn init(limit: ?u32) EvenFib {
        return .{ .fib = Fib.init(limit) };
    }

    pub fn next(self: *EvenFib) !?u64 {
        while (try self.fib.next(null)) |n| {
            if (n % 2 == 0) return n;
            self.skipped += 1;
        }
        return null;
    }

    /// `throw(error)`: ends the iteration, the error is thrown back.
    pub fn throw(self: *EvenFib, thrown: napi.Captured) napi.Outcome(?u64) {
        self.skipped = 0;
        return .{ .threw = thrown };
    }
};

/// Three levels: a plain class that extends `ScaledFib` (plain), which
/// extends `Fib` (a generator class), whose state is found two bases down.
pub const TaggedFib = struct {
    pub const napi_extends = ScaledFib;

    tag: u32,
    scaled_fib: ScaledFib,

    pub fn init(tag: u32) TaggedFib {
        return .{ .tag = tag, .scaled_fib = ScaledFib.init(10, null) };
    }
};

/// An async generator class that extends a plain class: its hooks run on
/// the thread pool.
pub const Ticker = struct {
    pub const napi_extends = Tape;
    pub const napi_iterator = .async;

    tape: Tape,
    _left: u32,
    /// Steps that ran (they run off the JS thread).
    _steps: std.atomic.Value(u32) = .init(0),

    pub fn init(title: []const u8, count: u32) !Ticker {
        return .{ .tape = try Tape.init(title), ._left = count };
    }

    pub fn deinit(self: *Ticker) void {
        self.tape.deinit();
    }

    /// The next number; `next(n)` first skips `n` numbers.
    pub fn next(self: *Ticker, skip: ?u32) ?u32 {
        _ = self._steps.fetchAdd(1, .monotonic);
        self._left -|= skip orelse 0;
        if (self._left == 0) return null;
        defer self._left -= 1;
        return self._left;
    }

    /// `return()`: the final value is what was left.
    pub fn ret(self: *Ticker) ?u32 {
        _ = self._steps.fetchAdd(1, .monotonic);
        return self._left;
    }

    pub fn steps(self: *const Ticker) u32 {
        return self._steps.load(.monotonic);
    }
};

/// A plain class that extends an async generator class.
pub const NamedTicker = struct {
    pub const napi_extends = Ticker;

    ticker: Ticker,

    pub fn init(title: []const u8, count: u32) !NamedTicker {
        return .{ .ticker = try Ticker.init(title, count) };
    }

    pub fn name(self: *const NamedTicker, alloc: std.mem.Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "ticker {s}", .{self.ticker.tape.label()});
    }
};

/// An async generator class that extends another through a plain class
/// (`NamedTicker`): its hooks replace `Ticker`'s, and its `throw` hook
/// survives the first error.
pub const DoubleTicker = struct {
    pub const napi_extends = NamedTicker;
    pub const napi_iterator = .async;

    named: NamedTicker,
    _survived: bool = false,

    pub fn init(title: []const u8, count: u32) !DoubleTicker {
        return .{ .named = try NamedTicker.init(title, count) };
    }

    pub fn next(self: *DoubleTicker) ?u32 {
        const value = self.named.ticker.next(null) orelse return null;
        return value * 2;
    }

    /// `throw(error)`: the first one is survived (the step yields 0), the
    /// next ends the iteration.
    pub fn throw(self: *DoubleTicker, thrown: napi.Captured) napi.Outcome(?u32) {
        if (self._survived) return .{ .threw = thrown };
        thrown.deinit();
        self._survived = true;
        return .{ .returned = 0 };
    }
};
