//! Generator classes (1.12): a class whose instances are JS iterators.
//!
//!     pub const Fib = struct {
//!         current: u32 = 0,
//!         following: u32 = 1,
//!
//!         pub const napi_iterator = .sync;
//!
//!         pub fn init() Fib {
//!             return .{};
//!         }
//!
//!         /// `next(value)`: an item, or null for the end.
//!         pub fn next(self: *Fib, skip: ?u32) ?u32 { ... }
//!         /// Optional: `return(value)`; what it returns is the final value.
//!         pub fn ret(self: *Fib) void { ... }
//!         /// Optional: `throw(error)`; an item (the generator goes on),
//!         /// null (the end) or an error. Without it `throw` closes the
//!         /// generator and throws the value back.
//!         pub fn throw(self: *Fib, thrown: napi.Captured) ?u32 { ... }
//!     };
//!
//! `next`, `ret` and `throw` are hooks, not methods: the class gets
//! `next(value?)`, `return(value?)`, `throw(error?)` and
//! `[Symbol.iterator]()` (returning `this`) on its prototype, which
//! inherits `Iterator.prototype`, so `for...of`, spreading and the iterator
//! helpers (`map`, `filter`, `take`, ... where the runtime has them) work on
//! instances directly. The other members of the struct are ordinary class
//! members.
//!
//! Each hook is called like a method (`self` first; `napi.Env`, an
//! `Allocator` and `napi.This` may be injected) with at most one JS
//! argument, converted before the hook runs: a value that does not convert
//! throws and changes nothing. `next` returns `?Item` (null: done); `throw`
//! returns `?Item` or `napi.Outcome(?Item)` (`.threw` rethrows); `ret`
//! returns `void` or an optional final value. Every hook may fail with an
//! error. Once done - `next` returned null, `return()` was called, a hook
//! failed or `throw` ended it - `next()` answers `{ done: true }` without
//! calling the hook again, `return(v)` answers `{ value: v, done: true }`
//! and `throw(e)` throws `e`. A yielded value that does not convert throws
//! but leaves the generator open.
//!
//! `pub const napi_iterator = .async;` makes instances async iterators
//! instead: `next`, `return` and `throw` return promises and
//! `[Symbol.asyncIterator]()` returns `this`; the prototype inherits
//! `%AsyncIteratorPrototype%` where the host's `ReadableStream` leads to it
//! (1.13). The hooks run on the thread
//! pool, one at a time and in the order they were requested, exactly like
//! a `napi.AsyncIterator`'s `next`: they take `*Self`, then optionally an
//! `Allocator`, a `napi.Waker` (`next`, which then returns
//! `napi.Poll(?Item)`) and one value converted on the JS thread (not a
//! `napi.Value`; `napi.Captured` holds any JS value). While a step runs,
//! the instance is kept alive, and its other methods may run concurrently
//! on the JS thread: share state between them only through atomics or a
//! lock. Without a `ret` (`throw`) hook, `return()` (`throw()`) ends the
//! iteration at once (the step in flight still answers the request before
//! it).
//!
//! A generator class cannot extend another class or be extended with
//! `napi_extends` (JS subclasses work).

const std = @import("std");
const c = @import("napi-sys");
const convert = @import("../convert/convert.zig");
const function = @import("function.zig");
const class = @import("class.zig");
const Env = @import("../core/env.zig").Env;
const Error = @import("../core/env.zig").Error;
const Value = @import("../core/value.zig").Value;
const async_iterator = @import("../async/async_iterator.zig");

pub const Flavor = enum { sync, async };

/// Whether `T` is a generator class, and which kind.
pub fn flavorOf(comptime T: type) ?Flavor {
    if (@typeInfo(T) != .@"struct" or !@hasDecl(T, "napi_iterator")) return null;
    return @as(Flavor, T.napi_iterator);
}

const hook_names = [_][]const u8{ "next", "ret", "throw" };

/// Declarations of a generator class that are hooks rather than methods.
pub fn isHook(comptime T: type, comptime name: []const u8) bool {
    if (flavorOf(T) == null) return false;
    for (hook_names) |hook| {
        if (std.mem.eql(u8, hook, name)) return true;
    }
    return false;
}

/// The engine of an async generator class.
pub fn AsyncEngine(comptime T: type) type {
    return async_iterator.Engine(T, .borrowed, "napi_iterator: " ++ @typeName(T));
}

/// What each instance carries besides the struct.
pub fn State(comptime T: type) type {
    const flavor = flavorOf(T) orelse return void;
    return switch (flavor) {
        .sync => struct { done: bool = false },
        .async => struct { engine: ?*AsyncEngine(T).Box = null },
    };
}

/// The members a generator class gets: `next`, `return`, `throw` and
/// `[Symbol.iterator]` / `[Symbol.asyncIterator]`.
pub const Member = struct {
    key: union(enum) { name: [:0]const u8, iterator, async_iterator },
    method: c.napi_callback,
};

pub fn memberCount(comptime T: type) usize {
    return if (flavorOf(T) == null) 0 else 4;
}

pub fn members(comptime T: type) [memberCount(T)]Member {
    const flavor = flavorOf(T) orelse return .{};
    return switch (flavor) {
        .sync => .{
            .{ .key = .{ .name = "next" }, .method = &Sync(T).next },
            .{ .key = .{ .name = "return" }, .method = &Sync(T).ret },
            .{ .key = .{ .name = "throw" }, .method = &Sync(T).throw },
            .{ .key = .iterator, .method = &returnThis },
        },
        .async => .{
            .{ .key = .{ .name = "next" }, .method = &Async(T).Method(.next).callback },
            .{ .key = .{ .name = "return" }, .method = &Async(T).Method(.ret).callback },
            .{ .key = .{ .name = "throw" }, .method = &Async(T).Method(.throw).callback },
            .{ .key = .async_iterator, .method = &returnThis },
        },
    };
}

fn returnThis(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
    var this: c.napi_value = null;
    _ = c.napi_get_cb_info(raw_env, info, null, null, &this, null);
    return this;
}

/// The parameter of a hook that receives the JS argument, if any: the one
/// that is not `self` and not injected.
pub fn valueParam(comptime T: type, comptime F: type) ?struct { index: usize, type: type } {
    for (@typeInfo(F).@"fn".param_types, 0..) |maybe, i| {
        const P = maybe.?;
        if (i == 0 or P == std.mem.Allocator or P == @import("../async/waker.zig").Waker) continue;
        if (function.paramKind(P, i, T) != .js) continue;
        return .{ .index = i, .type = P };
    }
    return null;
}

/// What typegen needs to know: the item type, the type of `next`'s value
/// and the final value's type (`ret`'s optional result).
pub fn Signature(comptime T: type) type {
    const flavor = flavorOf(T).?;
    return struct {
        pub const Item = if (flavor == .async) AsyncEngine(T).Item else Optional(stripOutcome(function.Payload(@TypeOf(T.next)))).?;
        pub const Final: ?type = if (!@hasDecl(T, "ret")) null else blk: {
            const P = if (flavor == .async) AsyncEngine(T).RetValue else function.Payload(@TypeOf(T.ret));
            break :blk Optional(P);
        };
    };
}

fn stripOutcome(comptime P: type) type {
    return if (@typeInfo(P) == .@"union" and @hasDecl(P, "napi_outcome")) P.napi_outcome else P;
}

/// The child of an optional, or null for any other type.
fn Optional(comptime P: type) ?type {
    return switch (@typeInfo(P)) {
        .optional => |o| o.child,
        else => null,
    };
}

/// Compile-time checks of a generator class (module registration).
pub fn validate(comptime T: type, comptime Root: ?type) void {
    const flavor = flavorOf(T) orelse return;
    const name = @typeName(T);
    if (@hasDecl(T, "napi_extends")) @compileError("napi: " ++ name ++ " is a generator class (napi_iterator), which cannot extend another class");
    if (!@hasDecl(T, "next")) @compileError("napi: " ++ name ++ " is a generator class (napi_iterator), so it needs pub fn next(self: *" ++ name ++ ", ...) ?Item");
    for (hook_names) |hook| {
        if (!@hasDecl(T, hook)) continue;
        const F = @TypeOf(@field(T, hook));
        const params = @typeInfo(F).@"fn".param_types;
        if (params.len == 0 or params[0] != *T) @compileError("napi: " ++ name ++ "." ++ hook ++ " is a generator hook: its first parameter must be *" ++ name);
    }
    switch (flavor) {
        .async => _ = AsyncEngine(T),
        .sync => {
            for (hook_names) |hook| {
                if (!@hasDecl(T, hook)) continue;
                const F = @TypeOf(@field(T, hook));
                function.validate("generator hook '" ++ name ++ "." ++ hook ++ "'", F, T, Root);
                if (function.jsParamCount(F, T) > 1) @compileError("napi: " ++ name ++ "." ++ hook ++ " is a generator hook: it takes at most one JS argument");
            }
            const Next = function.Payload(@TypeOf(T.next));
            if (Optional(Next) == null) @compileError("napi: " ++ name ++ ".next must return an optional (null ends the iteration)");
            if (@hasDecl(T, "throw")) {
                const Thrown = stripOutcome(function.Payload(@TypeOf(T.throw)));
                if (Thrown != Next) @compileError("napi: " ++ name ++ ".throw must return " ++ @typeName(Next) ++ " (an item, or null: the end) or napi.Outcome(" ++ @typeName(Next) ++ ")");
            }
            if (@hasDecl(T, "ret")) {
                const Final = function.Payload(@TypeOf(T.ret));
                if (Final != void and Optional(Final) == null) @compileError("napi: " ++ name ++ ".ret must return void or an optional (the final value)");
            }
        },
    }
}

/// `{ value, done }`; `value` is left out when null (napi-rs's
/// `{ done: true }`).
fn result(env: Env, value: ?c.napi_value, done: bool) Error!c.napi_value {
    const object = try env.createObject();
    if (value) |v| try env.check(c.napi_set_named_property(env.raw, object, "value", v));
    var flag: c.napi_value = null;
    try env.check(c.napi_get_boolean(env.raw, done, &flag));
    try env.check(c.napi_set_named_property(env.raw, object, "done", flag));
    return object;
}

/// The value, or null if it is `undefined`.
fn defined(env: Env, value: c.napi_value) Error!?c.napi_value {
    return if (try env.typeOf(value) == .undefined) null else value;
}

fn Sync(comptime T: type) type {
    return struct {
        const has_ret = @hasDecl(T, "ret");
        const has_throw = @hasDecl(T, "throw");

        fn state(ptr: *T) *State(T) {
            return class.Class(T).generatorState(ptr);
        }

        fn wrap(comptime body: fn (Env, c.napi_callback_info) anyerror!c.napi_value) fn (c.napi_env, c.napi_callback_info) callconv(.c) c.napi_value {
            return struct {
                fn cb(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                    const env: Env = .{ .raw = raw_env };
                    return body(env, info) catch |err| {
                        env.throwZigError(err);
                        return null;
                    };
                }
            }.cb;
        }

        /// What a hook returned (`?Item` or `napi.Outcome(?Item)`), as an
        /// iterator result; the end closes the generator.
        fn answer(env: Env, st: *State(T), payload: anytype) anyerror!c.napi_value {
            const P = @TypeOf(payload);
            if (comptime @typeInfo(P) == .@"union" and @hasDecl(P, "napi_outcome")) {
                switch (payload) {
                    .returned => |maybe| return answer(env, st, maybe),
                    .threw => |thrown| {
                        st.done = true;
                        return thrown.rethrow(env);
                    },
                }
            } else {
                if (payload) |item| return result(env, try convert.toJs(env, item), false);
                st.done = true;
                return result(env, null, true);
            }
        }

        /// Runs a hook on decoded arguments: an error closes the generator.
        fn call(st: *State(T), comptime hook: anytype, args: anytype) anyerror!function.Payload(@TypeOf(hook)) {
            const produced = @call(.auto, hook, args);
            if (@typeInfo(@TypeOf(produced)) != .error_union) return produced;
            return produced catch |err| {
                st.done = true;
                return err;
            };
        }

        const next = wrap(struct {
            fn f(env: Env, info: c.napi_callback_info) anyerror!c.napi_value {
                var call_allocator: function.CallAllocator = .initIn(env);
                defer call_allocator.deinit();
                const args = try function.decodeArgs(T.next, T, env, info, call_allocator.allocator());
                const st = state(args[0]);
                if (st.done) {
                    function.abandonArgs(env, args);
                    return result(env, null, true);
                }
                return answer(env, st, try call(st, T.next, args));
            }
        }.f);

        const ret = wrap(struct {
            fn f(env: Env, info: c.napi_callback_info) anyerror!c.napi_value {
                const a = try async_iterator.thisAndArgument(env, info);
                if (!has_ret) {
                    state(try class.Class(T).unwrapThis(.method, env, a.this)).done = true;
                    return result(env, try defined(env, a.argument), true);
                } else {
                    var call_allocator: function.CallAllocator = .initIn(env);
                    defer call_allocator.deinit();
                    const args = try function.decodeArgs(T.ret, T, env, info, call_allocator.allocator());
                    const st = state(args[0]);
                    if (st.done) {
                        function.abandonArgs(env, args);
                        return result(env, try defined(env, a.argument), true);
                    }
                    st.done = true;
                    const final = try call(st, T.ret, args);
                    if (@TypeOf(final) != void) {
                        if (final) |value| return result(env, try convert.toJs(env, value), true);
                    }
                    return result(env, null, true);
                }
            }
        }.f);

        const throw = wrap(struct {
            fn f(env: Env, info: c.napi_callback_info) anyerror!c.napi_value {
                const a = try async_iterator.thisAndArgument(env, info);
                if (!has_throw) {
                    state(try class.Class(T).unwrapThis(.method, env, a.this)).done = true;
                    return env.throwValue(a.argument);
                } else {
                    var call_allocator: function.CallAllocator = .initIn(env);
                    defer call_allocator.deinit();
                    const args = try function.decodeArgs(T.throw, T, env, info, call_allocator.allocator());
                    const st = state(args[0]);
                    if (st.done) {
                        function.abandonArgs(env, args);
                        return env.throwValue(a.argument);
                    }
                    return answer(env, st, try call(st, T.throw, args));
                }
            }
        }.f);
    };
}

fn Async(comptime T: type) type {
    const E = AsyncEngine(T);
    return struct {
        fn Method(comptime kind: E.Kind) type {
            return struct {
                fn callback(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
                    const env: Env = .{ .raw = raw_env };
                    return run(env, info) catch |err| {
                        env.throwZigError(err);
                        return null;
                    };
                }

                fn run(env: Env, info: c.napi_callback_info) Error!c.napi_value {
                    const a = try async_iterator.thisAndArgument(env, info);
                    const ptr = try class.Class(T).unwrapThis(.method, env, a.this);
                    const st = class.Class(T).generatorState(ptr);
                    const box = st.engine orelse blk: {
                        const created = try E.createBorrowed(env, ptr, a.this, .{ .context = ptr, .destroy = &destroy });
                        st.engine = created;
                        break :blk created;
                    };
                    return E.request(env, box, kind, a.argument);
                }
            };
        }

        /// The engine is done with the instance, which is gone: release it.
        fn destroy(context: *anyopaque, env: Env) void {
            class.Class(T).destroyValue(env, @ptrCast(@alignCast(context)));
        }
    };
}

/// `%IteratorPrototype%` (`Iterator.prototype` where the global exists):
/// the prototype of the prototype of an array iterator.
fn iteratorPrototype(env: Env) Error!Value {
    const global: Value = .{ .env = env, .raw = try env.getGlobal() };
    const object = try global.get("Object");
    const get_prototype_of = try object.get("getPrototypeOf");
    const array: Value = .{ .env = env, .raw = try env.createArray(0) };
    const array_iterator = try (try array.get("values")).call(array, .{});
    const array_iterator_prototype = try get_prototype_of.call(object, .{array_iterator});
    return get_prototype_of.call(object, .{array_iterator_prototype});
}

/// `%AsyncIteratorPrototype%`, found without running a script (1.13): the
/// WHATWG streams standard makes it the prototype of the prototype of a
/// `ReadableStream`'s async iterator, which Node.js, Bun, Deno, Chromium
/// and Firefox implement. Null where the host lacks that iterator (older
/// WebKit) or what is found does not look like it (not `Object.prototype`,
/// with a `[Symbol.asyncIterator]` method).
fn asyncIteratorPrototype(env: Env) Error!?Value {
    const global: Value = .{ .env = env, .raw = try env.getGlobal() };
    const stream_class = try global.get("ReadableStream");
    if (try stream_class.typeOf() != .function) return null;
    var stream: c.napi_value = null;
    try env.check(c.napi_new_instance(env.raw, stream_class.raw, 0, null, &stream));
    const stream_value: Value = .{ .env = env, .raw = stream };
    const symbol = try global.get("Symbol");
    const async_iterator_symbol = try symbol.get("asyncIterator");
    var method: c.napi_value = null;
    try env.check(c.napi_get_property(env.raw, stream, async_iterator_symbol.raw, &method));
    if (try env.typeOf(method) != .function) return null;
    const iterator = try (Value{ .env = env, .raw = method }).call(stream_value, .{});
    const object = try global.get("Object");
    const get_prototype_of = try object.get("getPrototypeOf");
    const found = try get_prototype_of.call(object, .{try get_prototype_of.call(object, .{iterator})});
    if (try found.typeOf() != .object) return null;
    var is_object_prototype = false;
    try env.check(c.napi_strict_equals(env.raw, found.raw, (try object.get("prototype")).raw, &is_object_prototype));
    if (is_object_prototype) return null;
    var own_method: c.napi_value = null;
    try env.check(c.napi_get_property(env.raw, found.raw, async_iterator_symbol.raw, &own_method));
    if (try env.typeOf(own_method) != .function) return null;
    return found;
}

/// Links a generator class's prototype to `%IteratorPrototype%`, so
/// instances get the iterator helpers - or an async one's to
/// `%AsyncIteratorPrototype%` where it can be found (1.13; best effort:
/// otherwise it inherits nothing, as in 1.12).
pub fn linkPrototype(comptime T: type, env: Env, ctor: c.napi_value) Error!void {
    const flavor = flavorOf(T) orelse return;
    const parent = switch (flavor) {
        .sync => try iteratorPrototype(env),
        .async => (asyncIteratorPrototype(env) catch blk: {
            _ = env.takeException();
            break :blk null;
        }) orelse return,
    };
    const global: Value = .{ .env = env, .raw = try env.getGlobal() };
    const object = try global.get("Object");
    const prototype = try (Value{ .env = env, .raw = ctor }).get("prototype");
    _ = try (try object.get("setPrototypeOf")).call(object, .{ prototype, parent });
}
