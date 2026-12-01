//! napi-rs compatibility addon: napi-zig's own implementation of the JS API
//! of napi-rs's example addon (`examples/napi` in napi-rs), so that napi-rs's
//! test files (copied to `__tests__/`) can run against napi-zig. Only the
//! names and the observable behaviour follow napi-rs; see README.md for the
//! results and for what napi-zig cannot express yet.
//!
//! Where napi-rs relies on a Rust feature Zig does not have, the Zig
//! equivalent is used: a Rust `panic!` caught by napi-rs (`catch_unwind`)
//! is an error return here, since a Zig panic is not recoverable.

const std = @import("std");
const napi = @import("napi");
const c = napi.c;
const Allocator = std.mem.Allocator;
const Env = napi.Env;
const Value = napi.Value;

// --- helpers -------------------------------------------------------------------

const io = std.Io.Threaded.global_single_threaded.io();

/// napi-rs's async errors carry the caller's stack; napi-zig's are opt-in.
pub const napi_async_stack_traces = true;

fn sleepMs(ms: i64) void {
    io.sleep(.fromMilliseconds(ms), .awake) catch {};
}

fn newObject(env: Env) !Value {
    return .{ .env = env, .raw = try env.createObject() };
}

fn global(env: Env, name: [:0]const u8) !Value {
    const g: Value = .{ .env = env, .raw = try env.getGlobal() };
    return g.get(name);
}

/// `new <ctor>(...args)`
fn construct(ctor: Value, args: anytype) !Value {
    var argv: [args.len]c.napi_value = undefined;
    inline for (args, 0..) |arg, i| argv[i] = try napi.toJs(ctor.env, arg);
    var result: c.napi_value = null;
    try ctor.env.check(c.napi_new_instance(ctor.env.raw, ctor.raw, argv.len, &argv, &result));
    return .{ .env = ctor.env, .raw = result };
}

/// Throws an `Error` with a `code` of our choosing.
fn throwCode(env: Env, code: [:0]const u8, message: [:0]const u8) error{PendingException} {
    return env.throwMessage(.@"error", code.ptr, message.ptr);
}

fn createError(env: Env, message: []const u8) !Value {
    var result: c.napi_value = null;
    try env.check(c.napi_create_error(env.raw, null, try env.createString(message), &result));
    return .{ .env = env, .raw = result };
}

fn utf16String(env: Env, units: []const u16) !Value {
    var result: c.napi_value = null;
    try env.check(c.napi_create_string_utf16(env.raw, units.ptr, units.len, &result));
    return .{ .env = env, .raw = result };
}

fn ownedLatin1(text: []const u8) !napi.ExternalString(u8) {
    return .{ .data = try napi.allocator.dupe(u8, text), .allocator = napi.allocator };
}

fn ownedUtf16(comptime text: []const u8) !napi.ExternalString(u16) {
    const units = comptime std.unicode.utf8ToUtf16LeStringLiteral(text);
    return .{ .data = try napi.allocator.dupe(u16, units), .allocator = napi.allocator };
}

/// A `Set` of strings, built through the global `Set` constructor.
fn makeStringSet(env: Env, items: []const []const u8) !Value {
    const set = try construct(try global(env, "Set"), .{});
    const add_fn = try set.get("add");
    for (items) |item| _ = try add_fn.call(set, .{item});
    return set;
}

/// The members of a JS `Set` (or any iterable) as strings.
fn iterableToStrings(env: Env, alloc: Allocator, iterable: Value) ![]const []const u8 {
    const array_ctor = try global(env, "Array");
    const array = try (try array_ctor.get("from")).call(array_ctor, .{iterable});
    return array.as([]const []const u8, alloc);
}

// --- constants, numbers ---------------------------------------------------------

pub const DEFAULT_COST: u32 = 12;

pub fn add(a: u32, b: u32) u32 {
    return a + b;
}

pub fn fibonacci(n: u32) u32 {
    return if (n < 2) n else fibonacci(n - 1) + fibonacci(n - 2);
}

/// napi-rs shuts its async runtime down here; napi-zig has none to stop.
pub fn shutdownRuntime() void {}

// --- strings --------------------------------------------------------------------

const suffix = " + Rust 🦀 string!";

pub fn contains(source: []const u8, target: []const u8) bool {
    return std.mem.indexOf(u8, source, target) != null;
}

pub fn concatStr(alloc: Allocator, s: []const u8) ![]u8 {
    return std.mem.concat(alloc, u8, &.{ s, suffix });
}

/// Reads the string as Latin-1 (`napi_get_value_string_latin1`).
pub fn concatLatin1(env: Env, alloc: Allocator, s: Value) ![]u8 {
    var len: usize = 0;
    try env.check(c.napi_get_value_string_latin1(env.raw, s.raw, null, 0, &len));
    const latin1 = try alloc.alloc(u8, len + 1);
    try env.check(c.napi_get_value_string_latin1(env.raw, s.raw, latin1.ptr, latin1.len, &len));
    var out: std.ArrayList(u8) = .empty;
    for (latin1[0..len]) |byte| {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(byte, &buf) catch unreachable;
        try out.appendSlice(alloc, buf[0..n]);
    }
    try out.appendSlice(alloc, suffix);
    return out.items;
}

/// Reads the string as UTF-16 and returns UTF-16.
pub fn concatUtf16(env: Env, alloc: Allocator, s: Value) !Value {
    var len: usize = 0;
    try env.check(c.napi_get_value_string_utf16(env.raw, s.raw, null, 0, &len));
    const tail = comptime std.unicode.utf8ToUtf16LeStringLiteral(suffix);
    const units = try alloc.alloc(u16, len + 1 + tail.len);
    try env.check(c.napi_get_value_string_utf16(env.raw, s.raw, units.ptr, len + 1, &len));
    @memcpy(units[len..][0..tail.len], tail);
    return utf16String(env, units[0 .. len + tail.len]);
}

pub fn roundtripStr(s: []const u8) []const u8 {
    return s;
}

pub fn returnCString() []const u8 {
    return "Hello from C string!";
}

pub fn intoUtf8(s: []const u8) []const u8 {
    return s;
}

pub fn createZeroCopyUtf16String() !napi.ExternalString(u16) {
    return ownedUtf16("abc");
}

pub fn createZeroCopyLatin1String() !napi.ExternalString(u8) {
    return ownedLatin1("Hello");
}

pub fn createExternalUtf16String() !napi.ExternalString(u16) {
    return ownedUtf16("External UTF16");
}

pub fn createExternalLatin1String() !napi.ExternalString(u8) {
    return ownedLatin1("External Latin1");
}

/// napi.ExternalString has no form for static data (napi-rs `from_static`):
/// it frees what it is given, so the text is copied first.
pub fn createStaticLatin1String() !napi.ExternalString(u8) {
    return ownedLatin1("Static Latin1 string");
}

pub fn createStaticUtf16String() !napi.ExternalString(u16) {
    return ownedUtf16("Static UTF16");
}

pub fn createExternalLatin1Empty() !napi.ExternalString(u8) {
    return ownedLatin1("");
}

pub fn createExternalLatin1Short() !napi.ExternalString(u8) {
    return ownedLatin1("Hi");
}

pub fn createExternalLatin1Long() !napi.ExternalString(u8) {
    return ownedLatin1("This is a much longer string that is more likely to be kept as an external string by V8 rather than being copied");
}

pub fn createExternalLatin1WithLatin1Chars() !napi.ExternalString(u8) {
    // "Hello ÀÁÂ ñòó" in Latin-1
    return ownedLatin1("Hello \xc0\xc1\xc2 \xf1\xf2\xf3");
}

pub fn createExternalLatin1CustomFinalize() !napi.ExternalString(u8) {
    return ownedLatin1("Custom finalize test");
}

pub const Utf8MethodsResult = struct {
    as_str: []const u8,
    length: u32,
    is_empty: bool,
    as_slice: []const u32,
    into_owned: []const u8,
    take: []const u32,
};

fn bytesToNumbers(alloc: Allocator, bytes: []const u8) ![]u32 {
    const out = try alloc.alloc(u32, bytes.len);
    for (out, bytes) |*o, b| o.* = b;
    return out;
}

pub fn testUtf8Methods(alloc: Allocator, s: []const u8) !Utf8MethodsResult {
    const numbers = try bytesToNumbers(alloc, s);
    return .{ .as_str = s, .length = @intCast(s.len), .is_empty = s.len == 0, .as_slice = numbers, .into_owned = s, .take = numbers };
}

pub const Latin1MethodsResult = struct {
    length: u32,
    is_empty: bool,
    as_slice: []const u32,
};

pub fn testLatin1Methods(env: Env, alloc: Allocator, input: []const u8) !Latin1MethodsResult {
    if (input.len == 0) return throwCode(env, "InvalidArg", "Cannot create external string from empty data");
    return .{ .length = @intCast(input.len), .is_empty = false, .as_slice = try bytesToNumbers(alloc, input) };
}

pub fn appendToOsString(alloc: Allocator, s: []const u8) ![]u8 {
    return std.mem.concat(alloc, u8, &.{ s, suffix });
}

pub fn joinPath(alloc: Allocator, path: []const u8, segment: []const u8) ![]u8 {
    return std.fs.path.join(alloc, &.{ path, segment });
}

pub fn pathParent(path: []const u8) ?[]const u8 {
    if (std.fs.path.dirname(path)) |parent| return parent;
    // A relative file name has the empty path as its parent; a root has none.
    return if (std.fs.path.isAbsolute(path)) null else "";
}

// --- arrays, maps, sets ------------------------------------------------------------

pub fn getNums() [6]u32 {
    return .{ 1, 1, 2, 3, 5, 8 };
}

pub fn getWords() [2][]const u8 {
    return .{ "foo", "bar" };
}

pub fn getTuple(val: struct { u32, []const u8, u8 }) u32 {
    return val[0] + val[2];
}

pub fn sumNums(nums: []const i32) i32 {
    var total: i32 = 0;
    for (nums) |n| total += n;
    return total;
}

pub fn getNumArr() [2]u32 {
    return .{ 1, 2 };
}

pub fn getNestedNumArr() [2][1][1]u32 {
    return .{ .{.{1}}, .{.{1}} };
}

const Mapping = napi.Record(u32);
const mapping_entries = [_]Mapping.Entry{ .{ .key = "a", .value = 101 }, .{ .key = "b", .value = 102 }, .{ .key = "\x00c", .value = 103 } };

pub fn getMapping() Mapping {
    return .{ .entries = &mapping_entries };
}

pub fn getMappingWithHasher() Mapping {
    return .{ .entries = mapping_entries[0..2] };
}

pub fn getBtreeMapping() Mapping {
    // A BTreeMap iterates in key order: "\0c" < "a" < "b".
    return .{ .entries = &.{ mapping_entries[2], mapping_entries[0], mapping_entries[1] } };
}

pub fn getIndexMapping() Mapping {
    return .{ .entries = &mapping_entries };
}

pub fn getIndexMappingWithHasher() Mapping {
    return .{ .entries = mapping_entries[0..2] };
}

/// `undefined` values are skipped, as napi-rs does for maps.
fn sumOptional(nums: napi.Record(?u32)) u32 {
    var total: u32 = 0;
    for (nums.entries) |entry| total += entry.value orelse 0;
    return total;
}

pub fn sumMapping(nums: napi.Record(?u32)) u32 {
    return sumOptional(nums);
}

pub fn sumBtreeMapping(nums: napi.Record(?u32)) u32 {
    return sumOptional(nums);
}

pub fn sumIndexMapping(nums: napi.Record(?u32)) u32 {
    return sumOptional(nums);
}

pub fn indexmapPassthrough(fixture: Mapping) Mapping {
    return fixture;
}

pub fn passSetToRust(env: Env, alloc: Allocator, set: Value) !void {
    _ = try iterableToStrings(env, alloc, set);
}

pub fn btreeSetToRust(env: Env, alloc: Allocator, set: Value) !void {
    _ = try iterableToStrings(env, alloc, set);
}

pub fn indexSetToRust(env: Env, alloc: Allocator, set: Value) !void {
    _ = try iterableToStrings(env, alloc, set);
}

pub fn passSetToJs(env: Env) !Value {
    return makeStringSet(env, &.{ "a", "b", "c" });
}

pub fn passSetWithHasherToJs(env: Env) !Value {
    return makeStringSet(env, &.{ "a", "b", "c" });
}

pub fn btreeSetToJs(env: Env) !Value {
    return makeStringSet(env, &.{ "a", "b", "c" });
}

pub fn indexSetToJs(env: Env) !Value {
    return makeStringSet(env, &.{ "a", "b", "c", "d" });
}

// --- enums ------------------------------------------------------------------------
// napi-zig maps a Zig enum to a string union; napi-rs's numeric enums are
// plain JS objects, so they are exported as constant objects here.

pub const Kind = .{ .Dog = 0, .Cat = 1, .Duck = 2 };
pub const CustomNumEnum = .{ .One = 1, .Two = 2, .Three = 3, .Four = 4, .Six = 6, .Eight = 8, .Nine = 9, .Ten = 10 };
pub const Status = .{ .Pristine = "Pristine", .Loading = "Loading", .Ready = "Ready" };

pub fn enumToI32(e: i32) i32 {
    return e;
}

// --- structured enums (napi_union, 1.10) -----------------------------------------------
// napi-rs `#[napi(discriminant = "type2")] enum` with struct and tuple
// variants: a flattened tagged union with a custom tag. napi-rs leaves
// `None` fields out of the object (napi-zig sets `null`), and words its
// errors about the tag its own way: both are done by hand here.

pub const StructuredKind = union(enum) {
    pub const napi_union = .{ .tag = "type2", .flatten = true };

    Hello,
    Greeting: struct { name: []const u8 },
    Optional: struct { name: ?[]const u8 = null },
    Birthday: struct { name: []const u8, age: u8 },
    Tuple: struct { field0: u32, field1: u32 },
};

/// `#[napi(discriminant_case = "lowercase")]`: the variants are lowercase
/// in Zig too, tagged by the default `type`.
pub const StructuredKindLowercase = union(enum) {
    pub const napi_union = .{ .flatten = true };

    hello,
    greeting: struct { name: []const u8 },
    optional: struct { name: ?[]const u8 = null },
    birthday: struct { name: []const u8, age: u8 },
    tuple: struct { field0: u32, field1: u32 },
};

pub fn validateStructuredEnum(env: Env, alloc: Allocator, kind: napi.Typed(Value, "StructuredKind")) !Value {
    const tag = try kind.value.get("type2");
    switch (try tag.typeOf()) {
        .string => {},
        .undefined => return throwCode(env, "InvalidArg", "Missing field `type2`"),
        else => {
            const text = try std.fmt.allocPrintSentinel(alloc, "Failed to convert JavaScript value `{s} {s} ` into rust type `String` on StructuredKind.type2", .{
                jsTypeName(try tag.typeOf()), try coerceToString(alloc, tag),
            }, 0);
            return throwCode(env, "StringExpected", text);
        },
    }
    return withoutNulls(try napi.Value.from(env, try kind.value.as(StructuredKind, alloc)));
}

pub fn validateStructuredEnumLowercase(env: Env, alloc: Allocator, kind: StructuredKindLowercase) !Value {
    _ = alloc;
    return withoutNulls(try napi.Value.from(env, kind));
}

fn jsTypeName(t: c.napi_valuetype) []const u8 {
    return switch (t) {
        .number => "Number",
        .boolean => "Boolean",
        .object => "Object",
        .null => "Null",
        .bigint => "BigInt",
        .symbol => "Symbol",
        .function => "Function",
        else => "Unknown",
    };
}

fn coerceToString(alloc: Allocator, value: Value) ![]const u8 {
    var result: c.napi_value = null;
    try value.env.check(c.napi_coerce_to_string(value.env.raw, value.raw, &result));
    return (Value{ .env = value.env, .raw = result }).as([]const u8, alloc);
}

/// Deletes the own properties of `object` that are `null`.
fn withoutNulls(object: Value) !Value {
    const env = object.env;
    var keys: c.napi_value = null;
    try env.check(c.napi_get_property_names(env.raw, object.raw, &keys));
    const names: Value = .{ .env = env, .raw = keys };
    const count = try names.len();
    for (0..count) |i| {
        const key = try names.at(@intCast(i));
        var prop: c.napi_value = null;
        try env.check(c.napi_get_property(env.raw, object.raw, key.raw, &prop));
        if (try env.typeOf(prop) == .null) {
            var deleted = false;
            try env.check(c.napi_delete_property(env.raw, object.raw, key.raw, &deleted));
        }
    }
    return object;
}

// --- objects ----------------------------------------------------------------------

/// napi-rs `#[napi(object, object_to_js)]` with a serde_json value; the
/// test only checks the prototype. `napi_members` renames a field to a key
/// Zig cannot spell.
pub const ObjectOnlyToJs = struct {
    name: u32,
    dependencies: struct {
        pub const napi_members = .{ .cli = .{ .name = "@napi-rs/cli" } };
        cli: []const u8,
        rollup: []const u8,
    },
};

pub fn returnObjectOnlyToJs() ObjectOnlyToJs {
    return .{ .name = 42, .dependencies = .{ .cli = "^3.0.0", .rollup = "^4.0.0" } };
}

/// Fields that are `null` are left out of the object (napi-rs's default
/// for `Option` fields), unlike napi-zig's conversion of `?T` (`null`).
pub fn createNotUseNullableStruct(env: Env) !Value {
    const obj = try newObject(env);
    try obj.set("requiredNumberField", @as(u32, 1));
    try obj.set("requiredStringField", "required");
    return obj;
}

pub const UseNullableStruct = struct {
    required_number_field: u32,
    required_string_field: []const u8,
    nullable_number_field: ?u32,
    nullable_string_field: ?[]const u8,
};

pub fn createUseNullableStruct() UseNullableStruct {
    return .{ .required_number_field = 1, .required_string_field = "required", .nullable_number_field = null, .nullable_string_field = null };
}

pub fn listObjKeys(env: Env, alloc: Allocator, obj: Value) ![]const []const u8 {
    var keys: c.napi_value = null;
    try env.check(c.napi_get_property_names(env.raw, obj.raw, &keys));
    return (Value{ .env = env, .raw = keys }).as([]const []const u8, alloc);
}

pub fn createObj(env: Env) !Value {
    const obj = try newObject(env);
    try obj.set("test", @as(u32, 1));
    return obj;
}

pub fn getGlobal(env: Env) !Value {
    return .{ .env = env, .raw = try env.getGlobal() };
}

pub fn getUndefined() void {}

pub fn getNull(env: Env) !Value {
    return .{ .env = env, .raw = try env.getNull() };
}

pub fn returnNull(env: Env) !Value {
    return .{ .env = env, .raw = try env.getNull() };
}

pub fn returnUndefined() void {}

pub fn setSymbolInObj(env: Env, symbol: napi.Symbol) !Value {
    const obj = try newObject(env);
    try obj.setProperty(symbol, "a symbol");
    return obj;
}

pub fn createSymbol(env: Env) !napi.Symbol {
    return napi.Symbol.create(env, "a symbol");
}

pub fn createSymbolFor(env: Env, desc: []const u8) !napi.Symbol {
    return napi.Symbol.forKey(env, desc);
}

pub fn createSymbolRef(env: Env, desc: []const u8) !napi.Symbol {
    return napi.Symbol.forKey(env, desc);
}

pub fn mapOption(val: ?u32) ?u32 {
    return if (val) |v| v + 1 else null;
}

pub fn getStrFromObject(env: Env, alloc: Allocator) !void {
    const obj = try newObject(env);
    try obj.set("name", "value");
    const name = try (try obj.get("name")).as([]const u8, alloc);
    if (!std.mem.eql(u8, name, "value")) return error.Mismatch;
}

fn getterFromObj(raw_env: c.napi_env, _: c.napi_callback_info) callconv(.c) c.napi_value {
    const env: Env = .{ .raw = raw_env };
    return napi.toJs(env, @as(u32, 42)) catch null;
}

pub fn createObjWithProperty(env: Env) !Value {
    const obj = try newObject(env);
    var zeros: [10]u8 = @splat(0);
    const buffer = try napi.toJs(env, napi.ArrayBuffer{ .data = &zeros });
    const props = [_]c.napi_property_descriptor{
        .{ .utf8name = "value", .value = buffer, .attributes = c.napi_default },
        .{ .utf8name = "getter", .getter = &getterFromObj, .attributes = c.napi_default },
    };
    try env.check(c.napi_define_properties(env.raw, obj.raw, props.len, &props));
    return obj;
}

pub fn setNullByteProperty(obj: Value) !void {
    try obj.setProperty(@as([]const u8, "\x00virtual"), "test");
}

pub fn getNullByteProperty(alloc: Allocator, obj: Value) !?[]const u8 {
    return (try obj.getProperty(@as([]const u8, "\x00virtual"))).as(?[]const u8, alloc);
}

pub fn createObjectRef(env: Env) !Value {
    return createObj(env);
}

// --- functions and callbacks ----------------------------------------------------------

pub fn call0(callback: napi.Function(fn () u32)) !u32 {
    return callback.call(.{});
}

pub fn call1(callback: napi.Function(fn (u32) u32), arg: u32) !u32 {
    return callback.call(.{arg});
}

pub fn call2(callback: napi.Function(fn (u32, u32) u32), arg1: u32, arg2: u32) !u32 {
    return callback.call(.{ arg1, arg2 });
}

pub fn apply0(env: Env, ctx: *Animal, callback: napi.Function(fn () void)) !void {
    _ = try callback.value().call(try Value.from(env, ctx), .{});
}

pub fn apply1(env: Env, ctx: *Animal, callback: napi.Function(fn ([]const u8) void), name: []const u8) !void {
    _ = try callback.value().call(try Value.from(env, ctx), .{name});
}

pub fn callFunction(cb: napi.Function(fn () u32)) !u32 {
    return cb.call(.{});
}

pub fn callFunctionWithArg(cb: napi.Function(fn (u32, u32) u32), arg0: u32, arg1: u32) !u32 {
    return cb.call(.{ arg0, arg1 });
}

pub fn callFunctionWithArgAndCtx(env: Env, ctx: *Animal, cb: napi.Function(fn ([]const u8) void), name: []const u8) !void {
    _ = try cb.value().call(try Value.from(env, ctx), .{name});
}

pub fn referenceAsCallback(callback: napi.Function(fn (u32, u32) u32), arg0: u32, arg1: u32) !u32 {
    // A napi.Ref round trip: what napi-rs's FunctionRef does.
    const ref = try callback.value().ref();
    defer ref.deinit(callback.env);
    const again = try ref.get(callback.env);
    return (try again.call(null, .{ arg0, arg1 })).as(u32, undefined);
}

/// A promise that calls `cb` (kept through a reference) about 100 ms later,
/// on the JS thread, then resolves.
pub fn createReferenceOnFunction(cb: napi.Function(fn () void)) !napi.Async(CallOnSettle) {
    return napi.Async(CallOnSettle).spawn(sleepThenCall, .{CallOnSettle{ .ref = try cb.value().ref() }});
}

fn sleepThenCall(pending: CallOnSettle) CallOnSettle {
    sleepMs(100);
    return pending;
}

/// The result of a task that calls a JS function as the task settles, on
/// the JS thread: its conversion to JS (`toNapi`) runs there.
pub const CallOnSettle = struct {
    ref: napi.Ref,

    pub const napi_ts = .{ .literal = "void" };

    pub fn toNapi(self: CallOnSettle, env: Env) napi.Error!c.napi_value {
        defer self.ref.deinit(env);
        _ = try (try self.ref.get(env)).call(null, .{});
        return env.getUndefined();
    }
};

fn customFunction(input: u32) u32 {
    return input + 200;
}

pub fn createFunction(env: Env) !Value {
    return napi.createFunction(env, "customFunction", customFunction);
}

pub fn optionalCallbackTypes(callback: ?napi.Function(fn ([]const u8) napi.Value)) !void {
    if (callback) |cb| _ = try cb.call(.{"Hello"});
}

pub fn getCwd(alloc: Allocator, callback: napi.Function(fn ([]const u8) void)) !void {
    const cwd = try std.process.currentPathAlloc(io, alloc);
    try callback.call(.{cwd});
}

pub fn readFile(callback: napi.Function(fn (void, []const u8) void)) !void {
    try callback.call(.{ {}, "hello world" });
}

pub fn captureErrorInCallback(env: Env, cb1: napi.Function(fn () void), cb2: napi.Function(fn (napi.Value) void)) !void {
    cb1.call(.{}) catch |err| {
        if (err != error.PendingException) return err;
        const exception = env.takeException() orelse return err;
        return cb2.call(.{Value{ .env = env, .raw = exception }});
    };
}

/// Calls `fnIn`; when it returns a promise, the result is a promise that
/// calls `fnOut(null, value)` once it resolves.
pub fn callbackReturnPromise(env: Env, fn_in: napi.Function(fn () napi.Value), fn_out: napi.Function(fn (napi.Value, []const u8) void)) !Value {
    const ret = try fn_in.call(.{});
    var is_promise = false;
    try env.check(c.napi_is_promise(env.raw, ret.raw, &is_promise));
    if (!is_promise) return ret;
    const deferred = try napi.Deferred(void).init(env);
    const promise = try napi.Promise([]const u8).fromNapi(env, ret.raw, undefined);
    try promise.then(ForwardOut{ .deferred = deferred, .out = try fn_out.value().ref() }, ForwardOut.resolved, ForwardOut.rejected);
    return .{ .env = env, .raw = deferred.promise_raw };
}

const ForwardOut = struct {
    deferred: napi.Deferred(void),
    out: napi.Ref,

    fn resolved(self: ForwardOut, env: Env, value: []const u8) !void {
        defer self.out.deinit(env);
        _ = (try self.out.get(env)).call(null, .{ Value{ .env = env, .raw = try env.getNull() }, value }) catch |err| {
            const reason = env.takeException() orelse return err;
            return self.deferred.rejectValue(env, .{ .env = env, .raw = reason });
        };
        try self.deferred.resolve(env, {});
    }

    fn rejected(self: ForwardOut, env: Env, reason: Value) !void {
        defer self.out.deinit(env);
        try self.deferred.rejectValue(env, reason);
    }
};

pub fn callbackReturnPromiseAndSpawn(env: Env, alloc: Allocator, js_func: napi.Function(fn ([]const u8) napi.Promise([]const u8))) !napi.Promise([]const u8) {
    const promise = try js_func.callAlloc(alloc, .{"Hello"});
    const deferred = try napi.Deferred([]const u8).init(env);
    try promise.then(deferred, AppendCat.resolved, AppendCat.rejected);
    return deferred.promise();
}

const AppendCat = struct {
    fn resolved(deferred: napi.Deferred([]const u8), env: Env, value: []const u8) !void {
        const text = try std.mem.concat(napi.allocator, u8, &.{ value, " 😼" });
        defer napi.allocator.free(text);
        try deferred.resolve(env, text);
    }

    fn rejected(deferred: napi.Deferred([]const u8), env: Env, reason: Value) !void {
        try deferred.rejectValue(env, reason);
    }
};

// --- promises --------------------------------------------------------------------------

const Then = struct {
    deferred: napi.Deferred([]const u8),
    tag: ?[]u8 = null,

    fn done(self: Then) void {
        if (self.tag) |tag| napi.allocator.free(tag);
    }

    fn resolved(self: Then, env: Env, value: u32) !void {
        defer self.done();
        var buf: [64]u8 = undefined;
        const text = if (self.tag) |tag| try std.fmt.bufPrint(&buf, "{s}:{d}", .{ tag, value }) else try std.fmt.bufPrint(&buf, "{d}", .{value});
        try self.deferred.resolve(env, text);
    }

    fn rejected(self: Then, env: Env, reason: Value) !void {
        defer self.done();
        try self.deferred.rejectValue(env, reason);
    }

    fn caught(self: Then, env: Env, reason: Value) !void {
        defer self.done();
        var arena: std.heap.ArenaAllocator = .init(napi.allocator);
        defer arena.deinit();
        const text = try reason.as([]const u8, arena.allocator());
        const out = if (self.tag) |tag| try std.fmt.allocPrint(arena.allocator(), "{s}:{s}", .{ tag, text }) else text;
        try self.deferred.resolve(env, out);
    }

    fn passValue(self: Then, env: Env, value: u32) !void {
        defer self.done();
        var buf: [16]u8 = undefined;
        try self.deferred.resolve(env, try std.fmt.bufPrint(&buf, "{d}", .{value}));
    }
};

pub fn callThenOnPromise(env: Env, input: napi.Promise(u32)) !napi.Promise([]const u8) {
    const deferred = try napi.Deferred([]const u8).init(env);
    try input.then(Then{ .deferred = deferred }, Then.resolved, Then.rejected);
    return deferred.promise();
}

pub fn callThenOnPromiseCapturing(env: Env, input: napi.Promise(u32), tag: []const u8) !napi.Promise([]const u8) {
    const deferred = try napi.Deferred([]const u8).init(env);
    try input.then(Then{ .deferred = deferred, .tag = try napi.allocator.dupe(u8, tag) }, Then.resolved, Then.rejected);
    return deferred.promise();
}

pub fn callCatchOnPromise(env: Env, input: napi.Promise(u32)) !napi.Promise([]const u8) {
    const deferred = try napi.Deferred([]const u8).init(env);
    try input.then(Then{ .deferred = deferred }, Then.passValue, Then.caught);
    return deferred.promise();
}

pub fn callCatchOnPromiseCapturing(env: Env, input: napi.Promise(u32), tag: []const u8) !napi.Promise([]const u8) {
    const deferred = try napi.Deferred([]const u8).init(env);
    try input.then(Then{ .deferred = deferred, .tag = try napi.allocator.dupe(u8, tag) }, Then.passValue, Then.caught);
    return deferred.promise();
}

const Finally = struct {
    deferred: napi.Deferred(u32),
    on_finally: napi.Ref,

    fn run(self: Finally, env: Env) !void {
        defer self.on_finally.deinit(env);
        _ = try (try self.on_finally.get(env)).call(null, .{});
    }

    fn resolved(self: Finally, env: Env, value: u32) !void {
        try self.run(env);
        try self.deferred.resolve(env, value);
    }

    fn rejected(self: Finally, env: Env, reason: Value) !void {
        try self.run(env);
        try self.deferred.rejectValue(env, reason);
    }
};

pub fn callFinallyOnPromise(env: Env, input: napi.Promise(u32), on_finally: napi.Function(fn () void)) !napi.Promise(u32) {
    const deferred = try napi.Deferred(u32).init(env);
    try input.then(Finally{ .deferred = deferred, .on_finally = try on_finally.value().ref() }, Finally.resolved, Finally.rejected);
    return deferred.promise();
}

pub fn createResolvedPromise(env: Env, value: u32) !napi.Promise(u32) {
    const deferred = try napi.Deferred(u32).init(env);
    try deferred.resolve(env, value);
    return deferred.promise();
}

pub fn createRejectedPromise(env: Env, message: []const u8) !napi.Promise(u32) {
    const deferred = try napi.Deferred(u32).init(env);
    try deferred.rejectValue(env, try createError(env, message));
    return deferred.promise();
}

// --- classes ---------------------------------------------------------------------------

/// A string owned by an instance.
fn replace(slot: *[]u8, value: []const u8) !void {
    const copy = try napi.allocator.dupe(u8, value);
    napi.allocator.free(slot.*);
    slot.* = copy;
}

pub const Animal = struct {
    _kind: u32,
    _name: []u8,
    _optional_value: ?i32 = null,

    pub const napi_accessors = .{
        .kind = .{ .get = getKind },
        .name = .{ .get = getName, .set = setName },
        .type = .{ .get = getKind, .set = setKind },
        .optional_value = .{ .get = getOptionalValue, .set = setOptionalValue },
    };

    pub fn init(kind: u32, name: []const u8) !Animal {
        return .{ ._kind = kind, ._name = try napi.allocator.dupe(u8, name) };
    }

    pub fn deinit(self: *Animal) void {
        napi.allocator.free(self._name);
    }

    /// A factory: a static method returning a new instance.
    pub fn withKind(kind: u32) !Animal {
        return init(kind, "Default");
    }

    fn getKind(self: *const Animal) u32 {
        return self._kind;
    }

    fn setKind(self: *Animal, kind: u32) void {
        self._kind = kind;
    }

    fn getName(self: *const Animal) []const u8 {
        return self._name;
    }

    fn setName(self: *Animal, name: []const u8) !void {
        try replace(&self._name, name);
    }

    fn getOptionalValue(self: *const Animal) ?i32 {
        return self._optional_value;
    }

    fn setOptionalValue(self: *Animal, value: ?i32) void {
        self._optional_value = value;
    }

    pub fn whoami(self: *const Animal, alloc: Allocator) ![]u8 {
        const kind = switch (self._kind) {
            0 => "Dog",
            1 => "Cat",
            else => "Duck",
        };
        return std.fmt.allocPrint(alloc, "{s}: {s}", .{ kind, self._name });
    }

    pub fn getDogKind() u32 {
        return 0;
    }

    pub fn returnOtherClass(_: *const Animal) !Dog {
        return Dog.init("Doge");
    }

    pub fn returnOtherClassWithCustomConstructor(_: *const Animal) !Bird {
        return Bird.init("parrot");
    }

    pub fn overrideIndividualArgOnMethod(_: *const Animal, alloc: Allocator, normal_ty: []const u8, overridden_ty: napi.Typed(struct { n: []const u8 }, "{n: string}")) !Bird {
        return Bird.init(try std.fmt.allocPrint(alloc, "{s}-{s}", .{ normal_ty, overridden_ty.value.n }));
    }
};

pub const Dog = struct {
    _name: []u8,

    pub const napi_accessors = .{ .name = .{ .get = getName, .set = setName } };

    pub fn init(name: []const u8) !Dog {
        return .{ ._name = try napi.allocator.dupe(u8, name) };
    }

    pub fn deinit(self: *Dog) void {
        napi.allocator.free(self._name);
    }

    fn getName(self: *const Dog) []const u8 {
        return self._name;
    }

    fn setName(self: *Dog, name: []const u8) !void {
        try replace(&self._name, name);
    }
};

pub const Bird = struct {
    _name: []u8,

    pub const napi_accessors = .{ .name = .{ .get = getName, .set = setName } };

    pub fn init(name: []const u8) !Bird {
        return .{ ._name = try napi.allocator.dupe(u8, name) };
    }

    pub fn deinit(self: *Bird) void {
        napi.allocator.free(self._name);
    }

    fn getName(self: *const Bird) []const u8 {
        return self._name;
    }

    fn setName(self: *Bird, name: []const u8) !void {
        try replace(&self._name, name);
    }

    pub fn getCount(_: *const Bird) u32 {
        return 1234;
    }

    pub fn getNameAsync(self: *const Bird, alloc: Allocator) !napi.Async([]const u8) {
        return napi.Async([]const u8).spawn(delayedName, .{try alloc.dupe(u8, self._name)});
    }

    fn delayedName(name: []const u8) []const u8 {
        sleepMs(100);
        return name;
    }

    pub fn acceptSliceMethod(_: *const Bird, slice: napi.TypedArray(u8)) u32 {
        return @intCast(slice.data.len);
    }
};

pub const Asset = struct {
    _unused: u8 = 0,

    pub const napi_accessors = .{ .file_path = .{ .get = getFilePath } };

    pub fn init() Asset {
        return .{};
    }

    fn getFilePath(_: *const Asset) u32 {
        return 1;
    }
};

pub const Assets = struct {
    _unused: u8 = 0,

    pub fn init() Assets {
        return .{};
    }

    pub fn get(_: *Assets, _: u32) ?Asset {
        return .{};
    }
};

pub const NinjaTurtle = struct {
    _name: []u8,
    _mask_color: []u8,

    pub const napi_accessors = .{ .name = .{ .get = getNameProp } };

    pub fn deinit(self: *NinjaTurtle) void {
        napi.allocator.free(self._name);
        napi.allocator.free(self._mask_color);
    }

    fn getNameProp(self: *const NinjaTurtle) []const u8 {
        return self._name;
    }

    pub fn isInstanceOf(env: Env, value: Value) bool {
        _ = napi.Class(NinjaTurtle).unwrap(env, value.raw) catch {
            _ = env.takeException();
            return false;
        };
        return true;
    }

    pub fn newRaph() !NinjaTurtle {
        return .{ ._name = try napi.allocator.dupe(u8, "Raphael"), ._mask_color = try napi.allocator.dupe(u8, "Red") };
    }

    pub fn getMaskColor(self: *const NinjaTurtle) []const u8 {
        return self._mask_color;
    }

    pub fn getName(self: *const NinjaTurtle) []const u8 {
        return self._name;
    }

    pub fn returnThis(_: *const NinjaTurtle, this: napi.This) Value {
        return this.value;
    }
};

pub const Width = struct {
    value: i32,

    pub fn init(value: i32) Width {
        return .{ .value = value };
    }
};

/// `this` must be a `Width`.
pub fn plusOne(env: Env, this: napi.This) !i32 {
    const width = try napi.Class(Width).unwrap(env, this.value.raw);
    return width.value + 1;
}

pub const CatchOnConstructor = struct {
    _unused: u8 = 0,

    pub fn init() CatchOnConstructor {
        return .{};
    }
};

pub const CatchOnConstructor2 = struct {
    _unused: u8 = 0,

    /// napi-rs panics here and catches the panic; in Zig, an error.
    pub fn init(env: Env) !CatchOnConstructor2 {
        return env.throw(.@"error", "CatchOnConstructor2 panic", .{});
    }
};

/// Assigns an `Animal` to `this.inner` (enumerable) and `this.inner2`
/// (not enumerable) in the constructor.
pub const ClassWithLifetime = struct {
    _inner: napi.Reference(Animal),

    pub fn init(env: Env, this: napi.This) !ClassWithLifetime {
        const inner = try Value.from(env, try Animal.init(1, "alie"));
        try this.value.set("inner", inner);
        const props = [_]c.napi_property_descriptor{.{ .utf8name = "inner2", .value = inner.raw, .attributes = c.napi_default }};
        try env.check(c.napi_define_properties(env.raw, this.value.raw, props.len, &props));
        return .{ ._inner = try napi.Reference(Animal).fromNapi(env, inner.raw, undefined) };
    }

    pub fn deinit(self: *ClassWithLifetime, env: Env) void {
        self._inner.deinit(env);
    }

    pub fn getName(self: *const ClassWithLifetime) []const u8 {
        return self._inner.ptr._name;
    }
};

pub const MyJsNamedClass = struct {
    _value: []u8,

    pub fn init(value: []const u8) !MyJsNamedClass {
        return .{ ._value = try napi.allocator.dupe(u8, value) };
    }

    pub fn deinit(self: *MyJsNamedClass) void {
        napi.allocator.free(self._value);
    }

    pub fn getValue(self: *const MyJsNamedClass) []const u8 {
        return self._value;
    }

    pub fn multiplyValue(self: *const MyJsNamedClass, alloc: Allocator, times: u32) ![]u8 {
        const out = try alloc.alloc(u8, self._value.len * times);
        for (0..times) |i| @memcpy(out[i * self._value.len ..][0..self._value.len], self._value);
        return out;
    }
};

pub const ClassWithFactory = struct {
    _name: []u8,

    pub const napi_accessors = .{ .name = .{ .get = getName, .set = setNameProp } };

    /// `new ClassWithFactory()` throws, as in napi-rs: instances come
    /// from the factories.
    pub const napi_constructor = false;

    pub fn deinit(self: *ClassWithFactory) void {
        napi.allocator.free(self._name);
    }

    fn getName(self: *const ClassWithFactory) []const u8 {
        return self._name;
    }

    fn setNameProp(self: *ClassWithFactory, name: []const u8) !void {
        try replace(&self._name, name);
    }

    pub fn withName(name: []const u8) !ClassWithFactory {
        return .{ ._name = try napi.allocator.dupe(u8, name) };
    }

    pub fn setName(self: *ClassWithFactory, name: []const u8) !*ClassWithFactory {
        try replace(&self._name, name);
        return self;
    }

    pub fn with4Name(name: []const u8) napi.Async(ClassWithFactory) {
        return .spawn(named4, .{name});
    }

    pub fn with4NameResult(name: []const u8) napi.Async(ClassWithFactory) {
        return .spawn(named4, .{name});
    }

    fn named4(name: []const u8) !ClassWithFactory {
        return .{ ._name = try std.fmt.allocPrint(napi.allocator, "{s}-4", .{name}) };
    }
};

pub const Context = struct {
    _data: []u8,
    maybe_need: ?bool = null,
    _buffer: napi.Ref,

    pub const napi_accessors = .{ .buffer = .{ .get = bufferProp } };

    fn make(env: Env, data: []const u8, maybe_need: ?bool, buffer: ?Value) !Context {
        const buf = buffer orelse try Value.from(env, napi.Bytes{ .data = &.{ 0, 1, 2, 3 } });
        return .{ ._data = try napi.allocator.dupe(u8, data), .maybe_need = maybe_need, ._buffer = try buf.ref() };
    }

    pub fn init(env: Env) !Context {
        return make(env, "not empty", null, null);
    }

    pub fn withData(env: Env, data: []const u8) !Context {
        return make(env, data, true, null);
    }

    pub fn withBuffer(env: Env, buf: napi.Typed(Value, "Uint8Array")) !Context {
        return make(env, "not empty", null, buf.value);
    }

    pub fn deinit(self: *Context, env: Env) void {
        napi.allocator.free(self._data);
        self._buffer.deinit(env);
    }

    fn bufferProp(self: *const Context, env: Env) !napi.Typed(Value, "Uint8Array") {
        return .{ .value = try self._buffer.get(env) };
    }

    pub fn method(self: *const Context) []const u8 {
        return self._data;
    }
};

pub const ObjectFieldClassInstance = struct {
    bird: *Bird,
};

pub fn createObjectWithClassField(env: Env) !Value {
    const obj = try newObject(env);
    try obj.set("bird", try Bird.init("Carolyn"));
    return obj;
}

pub fn receiveObjectWithClassField(object: ObjectFieldClassInstance) *Bird {
    return object.bird;
}

pub const CustomFinalize = struct {
    width: u32,
    height: u32,
    _inner: []u8,

    pub fn init(env: Env, width: u32, height: u32) !CustomFinalize {
        const inner = try napi.allocator.alloc(u8, width * height * 4);
        @memset(inner, 0);
        var adjusted: i64 = 0;
        try env.check(c.napi_adjust_external_memory(env.raw, @intCast(inner.len), &adjusted));
        return .{ .width = width, .height = height, ._inner = inner };
    }

    pub fn deinit(self: *CustomFinalize, env: Env) void {
        var adjusted: i64 = 0;
        _ = c.napi_adjust_external_memory(env.raw, -@as(i64, @intCast(self._inner.len)), &adjusted);
        napi.allocator.free(self._inner);
    }
};

pub const JsRepo = struct {
    _dir: []u8,

    pub fn init(dir: []const u8) !JsRepo {
        return .{ ._dir = try napi.allocator.dupe(u8, dir) };
    }

    pub fn deinit(self: *JsRepo) void {
        napi.allocator.free(self._dir);
    }

    pub fn remote(_: *const JsRepo, env: Env, this: napi.This) !JsRemote {
        return .{ ._repo = try napi.Reference(JsRepo).fromNapi(env, this.value.raw, undefined) };
    }
};

/// Keeps its repository alive (napi-rs: a `SharedReference`).
pub const JsRemote = struct {
    _repo: napi.Reference(JsRepo),

    pub fn init(repo: napi.Reference(JsRepo)) JsRemote {
        return .{ ._repo = repo };
    }

    pub fn deinit(self: *JsRemote, env: Env) void {
        self._repo.deinit(env);
    }

    pub fn name(_: *const JsRemote) []const u8 {
        return "origin";
    }
};

// --- buffers and typed arrays -------------------------------------------------------------

fn ownedBuffer(text: []const u8) !napi.OwnedBuffer {
    return .{ .data = try napi.allocator.dupe(u8, text), .allocator = napi.allocator };
}

pub fn getBuffer() !napi.OwnedBuffer {
    return ownedBuffer("Hello world");
}

pub fn appendBuffer(alloc: Allocator, buf: napi.Buffer) !napi.Buffer {
    return .{ .data = try std.mem.concat(alloc, u8, &.{ buf.data, "!" }) };
}

pub fn getEmptyBuffer() !napi.OwnedBuffer {
    return ownedBuffer("");
}

pub fn getBufferSlice() !napi.OwnedBuffer {
    return ownedBuffer("Hello world");
}

pub fn createExternalBufferSlice() !napi.OwnedBuffer {
    return ownedBuffer("Hello world");
}

pub fn createBufferSliceFromCopiedData() napi.Buffer {
    return .{ .data = @constCast("Hello world") };
}

pub fn asyncBufferToArray(alloc: Allocator, buf: napi.ArrayBuffer) ![]const u32 {
    return bytesToNumbers(alloc, buf.data);
}

pub const Reader = struct {
    _unused: u8 = 0,

    pub fn init() Reader {
        return .{};
    }

    pub fn read(_: *const Reader) !napi.OwnedBuffer {
        return ownedBuffer("Hello world");
    }
};

pub fn getMyVec(env: Env) !Value {
    const array = try Value.from(env, .{ @as(u32, 42), "a string" });
    return array;
}

pub fn acceptSlice(fixture: napi.TypedArray(u8)) i128 {
    return @intCast(fixture.data.len);
}

fn toArray(comptime T: type) fn (Allocator, napi.TypedArray(T)) anyerror![]const T {
    return struct {
        fn f(alloc: Allocator, input: napi.TypedArray(T)) ![]const T {
            return alloc.dupe(T, input.data);
        }
    }.f;
}

/// Byte slices convert to strings in napi-zig: widen to get numbers.
fn bytesToArray(comptime T: type) fn (Allocator, napi.TypedArray(T)) anyerror![]const i32 {
    return struct {
        fn f(alloc: Allocator, input: napi.TypedArray(T)) ![]const i32 {
            const out = try alloc.alloc(i32, input.data.len);
            for (out, input.data) |*o, v| o.* = v;
            return out;
        }
    }.f;
}

pub const u8ArrayToArray = bytesToArray(u8);
pub const i8ArrayToArray = bytesToArray(i8);
pub const u16ArrayToArray = toArray(u16);
pub const i16ArrayToArray = toArray(i16);
pub const u32ArrayToArray = toArray(u32);
pub const i32ArrayToArray = toArray(i32);
pub const f32ArrayToArray = toArray(f32);
pub const f64ArrayToArray = toArray(f64);
pub const i64ArrayToArray = toArray(i64);

pub fn u64ArrayToArray(alloc: Allocator, input: napi.TypedArray(u64)) ![]const napi.BigInt(u64) {
    const out = try alloc.alloc(napi.BigInt(u64), input.data.len);
    for (out, input.data) |*o, v| o.* = .{ .value = v };
    return out;
}

pub fn acceptUint8ClampedSlice(input: napi.TypedArray(u8)) i128 {
    return @intCast(input.data.len);
}

pub fn acceptUint8ClampedSliceAndBufferSlice(a: napi.Buffer, b: napi.TypedArray(u8)) i128 {
    return @intCast(a.data.len + b.data.len);
}

pub fn assignUint8ClampedSliceToThis(this: napi.This, input: napi.Typed(Value, "Uint8ClampedArray")) !napi.Typed(Value, "Uint8ClampedArray") {
    try this.value.set("clamped", input.value);
    return input;
}

pub fn acceptArraybuffer(fixture: napi.ArrayBuffer) i128 {
    return @intCast(fixture.data.len);
}

pub fn getEmptyTypedArray() napi.TypedArray(u8) {
    return .{ .data = &.{} };
}

pub fn derefUint8Array(a: napi.TypedArray(u8), b: napi.TypedArray(u8)) u32 {
    return @intCast(a.data.len + b.data.len);
}

pub fn convertU32Array(alloc: Allocator, input: napi.TypedArray(u32)) ![]const u32 {
    return alloc.dupe(u32, input.data);
}

pub fn createExternalTypedArray() napi.TypedArray(u32) {
    return .{ .data = @constCast(&[_]u32{ 1, 2, 3, 4, 5 }) };
}

pub fn createI32ArrayFromExternal() napi.TypedArray(i32) {
    return .{ .data = @constCast(&[_]i32{ -1, -2, 30000, -40, 5 }) };
}

/// napi-zig has no output type for `Uint8ClampedArray`: built by hand.
fn clampedArray(env: Env, data: []const u8) !napi.Typed(Value, "Uint8ClampedArray") {
    const buffer = try napi.toJs(env, napi.ArrayBuffer{ .data = @constCast(data) });
    var result: c.napi_value = null;
    try env.check(c.napi_create_typedarray(env.raw, .uint8_clamped_array, data.len, buffer, 0, &result));
    return .{ .value = .{ .env = env, .raw = result } };
}

pub fn createUint8ClampedArrayFromData(env: Env) !napi.Typed(Value, "Uint8ClampedArray") {
    return clampedArray(env, "Hello world");
}

pub fn createUint8ClampedArrayFromExternal(env: Env) !napi.Typed(Value, "Uint8ClampedArray") {
    return clampedArray(env, "Hello world");
}

pub fn arrayBufferFromData() napi.ArrayBuffer {
    return .{ .data = @constCast("Hello world") };
}

pub fn arrayBufferFromExternal() napi.ArrayBuffer {
    return .{ .data = @constCast("Hello world from external") };
}

pub fn uint8ArrayFromData() napi.Bytes {
    return .{ .data = "Hello world" };
}

pub fn uint8ArrayFromExternal() napi.Bytes {
    return .{ .data = "Hello world" };
}

pub fn arrayBufferFromExternalReadBack() []const u8 {
    return "Hello world from external";
}

pub fn uint8ArraySliceFromExternalReadBack() []const u8 {
    return "Hello world";
}

pub fn uint8ClampedSliceFromExternalReadBack() []const u8 {
    return "Hello world";
}

pub fn mutateTypedArray(input: napi.TypedArray(f32)) void {
    for (input.data) |*v| v.* *= 2;
}

pub fn mutateArraybuffer(input: napi.ArrayBuffer) void {
    for (input.data) |*v| v.* *%= 2;
}

/// The view's bytes, whatever its element type.
fn viewBytes(env: Env, view: Value) ![]u8 {
    var kind: c.napi_typedarray_type = undefined;
    var len: usize = 0;
    var data: ?*anyopaque = null;
    try env.check(c.napi_get_typedarray_info(env.raw, view.raw, &kind, &len, &data, null, null));
    const size: usize = switch (kind) {
        .int8_array, .uint8_array, .uint8_clamped_array => 1,
        .int16_array, .uint16_array, .float16_array => 2,
        .int32_array, .uint32_array, .float32_array => 4,
        else => 8,
    };
    if (len == 0) return &.{};
    return @as([*]u8, @ptrCast(data.?))[0 .. len * size];
}

pub fn acceptUntypedTypedArray(env: Env, input: napi.Typed(Value, "TypedArray")) !i128 {
    return @intCast((try viewBytes(env, input.value)).len);
}

pub fn acceptUntypedTypedArrayBytes(env: Env, alloc: Allocator, input: napi.Typed(Value, "TypedArray")) ![]const u32 {
    return bytesToNumbers(alloc, try viewBytes(env, input.value));
}

pub fn readFileAsync(path: []const u8) napi.Async(BufferResult) {
    return .spawn(readFileBuffer, .{path});
}

pub fn withinAsyncRuntimeIfAvailable() void {}

fn multiplyByTwo(n: u32) u32 {
    return n * 2;
}

pub fn asyncMultiTwo(arg: u32) napi.Async(u32) {
    return .spawn(multiplyByTwo, .{arg});
}

fn passBytes(bytes: napi.Bytes) napi.Bytes {
    return bytes;
}

/// The bytes are copied into the task's arena (`napi.Bytes`), so the
/// worker thread never touches JS memory; returned as a `Uint8Array`
/// whose prototype is then switched back to `Buffer`'s.
pub fn bufferPassThrough(buf: napi.Bytes) napi.Async(BufferResult) {
    return .spawn(asBuffer, .{buf});
}

fn asBuffer(bytes: napi.Bytes) BufferResult {
    return .{ .data = bytes.data };
}

pub const BufferResult = struct {
    data: []const u8,

    pub const napi_ts = .{ .literal = "Buffer" };

    pub fn toNapi(self: BufferResult, env: Env) napi.Error!c.napi_value {
        var result: c.napi_value = null;
        try env.check(c.napi_create_buffer_copy(env.raw, self.data.len, self.data.ptr, null, &result));
        return result;
    }
};

pub fn arrayBufferPassThrough(buf: napi.Bytes) napi.Async(napi.Bytes) {
    return .spawn(passBytes, .{buf});
}

fn sumBytes(bytes: napi.Bytes) u32 {
    var total: u32 = 0;
    for (bytes.data) |b| total += b;
    return total;
}

pub fn asyncReduceBuffer(buf: napi.Bytes) napi.Async(u32) {
    return .spawn(sumBytes, .{buf});
}

pub fn createArraybuffer() napi.ArrayBuffer {
    return .{ .data = @constCast(&[_]u8{ 1, 2, 3, 4 }) };
}

fn helloBytes() napi.Bytes {
    return .{ .data = "Hello world" };
}

pub fn uInit8ArrayFromString() napi.Async(napi.Bytes) {
    return .spawn(helloBytes, .{});
}

// --- errors ------------------------------------------------------------------------------

pub fn throwError(env: Env) !void {
    return throwCode(env, "InvalidArg", "Manual Error");
}

pub fn throwErrorWithCause(env: Env) !void {
    const err = try createError(env, "Manual Error");
    try err.set("cause", try createError(env, "Inner Error"));
    return env.throwValue(err.raw);
}

/// A custom status is an error name in Zig: `err.code` is `'Panic'`.
pub fn customStatusCode() !void {
    return error.Panic;
}

pub const CustomStruct = struct {
    _unused: u8 = 0,

    pub fn init() !CustomStruct {
        return error.Panic;
    }

    pub fn customStatusCodeForFactory() !CustomStruct {
        return error.Panic;
    }
};

fn failAsync() !void {
    return error.InvalidArg;
}

/// Rejects with an `Error` whose message is 'Async Error'.
pub fn throwAsyncError() napi.Async(AsyncErrorResult) {
    return .spawn(asyncError, .{});
}

fn asyncError() AsyncErrorResult {
    return .{};
}

/// Converting this result throws, which rejects the promise with the
/// thrown error: how a task picks its own error message.
pub const AsyncErrorResult = struct {
    pub const napi_ts = .{ .literal = "void" };

    pub fn toNapi(_: AsyncErrorResult, env: Env) napi.Error!c.napi_value {
        return throwCode(env, "InvalidArg", "Async Error");
    }
};

pub fn throwSyntaxError(env: Env, message: []const u8, code: ?[]const u8) !void {
    var result: c.napi_value = null;
    const code_value = if (code) |text| try env.createString(text) else null;
    try env.check(c.node_api_create_syntax_error(env.raw, code_value, try env.createString(message), &result));
    return env.throwValue(result);
}

// --- TypeScript overrides, optional objects -----------------------------------------------

pub fn tsRename(env: Env, alloc: Allocator, a: Value) ![]const []const u8 {
    return listObjKeys(env, alloc, a);
}

pub fn overrideIndividualArgOnFunction(alloc: Allocator, not_overridden: []const u8, f: napi.Function(fn () []const u8), not_overridden2: u32) ![]u8 {
    const u = try f.callAlloc(alloc, .{});
    return std.fmt.allocPrint(alloc, "oia: {s}-{d}-{s}", .{ not_overridden, not_overridden2, u });
}

pub fn overrideIndividualArgOnFunctionWithCbArg(alloc: Allocator, callback: napi.Function(fn ([]const u8, ?[]const u8) napi.Value), not_overridden: u32) !napi.Value {
    return callback.call(.{ try std.fmt.allocPrint(alloc, "World({d})", .{not_overridden}), null });
}

pub const AllOptionalObject = struct {
    name: ?[]const u8 = null,
    age: ?u32 = null,
};

pub fn receiveAllOptionalObject(obj: ?AllOptionalObject) !void {
    if (obj) |o| if (o.name != null or o.age != null) return error.UnexpectedField;
}

pub const ALIAS = .{ .A = 0, .B = 1 };

pub const AliasedStruct = struct {
    a: u32,
    b: u32,
};

pub fn fnReceivedAliased(s: AliasedStruct, e: u32) void {
    _ = s;
    _ = e;
}

pub fn returnFromSharedCrate() struct { value: u32 } {
    return .{ .value = 42 };
}

pub fn runScript(env: Env, script: []const u8) !Value {
    var result: c.napi_value = null;
    try env.check(c.napi_run_script(env.raw, try env.createString(script), &result));
    return .{ .env = env, .raw = result };
}

pub fn getModuleFileName(env: Env, alloc: Allocator) ![]const u8 {
    var name: ?[*:0]const u8 = null;
    try env.check(c.node_api_get_module_file_name(env.raw, &name));
    return alloc.dupe(u8, std.mem.span(name.?));
}

// --- BufferSlice ---------------------------------------------------------------------------

pub fn bufferSliceFromDataReadBack() []const u8 {
    return "Hello world";
}

pub fn bufferSliceFromExternalReadBack() []const u8 {
    return "Hello world";
}

pub fn bufferSliceCopyFromReadBack() []const u8 {
    return "Hello world";
}

/// Creates a zero-copy buffer, then writes through the native pointer.
fn mutatedBuffer(env: Env, zero_copy: bool) !Value {
    const buffer = if (zero_copy)
        try Value.from(env, try ownedBuffer("Hello world"))
    else
        try Value.from(env, napi.Buffer{ .data = @constCast("Hello world") });
    var data: ?*anyopaque = null;
    var len: usize = 0;
    try env.check(c.napi_get_buffer_info(env.raw, buffer.raw, &data, &len));
    if (zero_copy) @as([*]u8, @ptrCast(data.?))[0] = 'h' else {
        // napi-rs's copy_from writes to its own copy before handing it
        // over; here the copy is JS's, so the write goes there.
        @as([*]u8, @ptrCast(data.?))[0] = 'h';
    }
    return buffer;
}

pub fn bufferSliceFromDataMutated(env: Env) !napi.Typed(Value, "Buffer") {
    return .{ .value = try mutatedBuffer(env, true) };
}

pub fn bufferSliceFromExternalMutated(env: Env) !napi.Typed(Value, "Buffer") {
    return .{ .value = try mutatedBuffer(env, true) };
}

pub fn bufferSliceCopyFromMutated(env: Env) !napi.Typed(Value, "Buffer") {
    return .{ .value = try mutatedBuffer(env, false) };
}

// --- Either: untagged unions, by hand with napi.Value ----------------------------------------
// napi-zig has no untagged union type: a parameter that accepts one of
// several JS types is a `napi.Value` (typed for TypeScript with
// `napi.Typed`) that the function dispatches on itself.

fn stringLength(env: Env, value: Value) !u32 {
    var len: usize = 0;
    try env.check(c.napi_get_value_string_utf8(env.raw, value.raw, null, 0, &len));
    return @intCast(len);
}

fn stringOrNumber(env: Env, input: Value) !u32 {
    return switch (try input.typeOf()) {
        .string => stringLength(env, input),
        else => input.as(u32, undefined),
    };
}

fn stringNumberOrBool(env: Env, input: Value) !u32 {
    return switch (try input.typeOf()) {
        .boolean => @intFromBool(try input.as(bool, undefined)),
        else => stringOrNumber(env, input),
    };
}

pub fn eitherStringOrNumber(env: Env, input: napi.Typed(Value, "string | number")) !u32 {
    return stringOrNumber(env, input.value);
}

pub fn returnEither(env: Env, alloc: Allocator, input: u32) !napi.Typed(Value, "string | number") {
    if (input > 10) return .{ .value = try Value.from(env, try std.fmt.allocPrint(alloc, "{d}", .{input})) };
    return .{ .value = try Value.from(env, input) };
}

pub fn either3(env: Env, input: napi.Typed(Value, "string | number | boolean")) !u32 {
    return stringNumberOrBool(env, input.value);
}

pub fn either4(env: Env, input: napi.Typed(Value, "string | number | boolean | { v: string | number }")) !u32 {
    return switch (try input.value.typeOf()) {
        .object => stringOrNumber(env, try input.value.get("v")),
        else => stringNumberOrBool(env, input.value),
    };
}

pub const JsClassForEither = struct {
    _unused: u8 = 0,

    pub fn init() JsClassForEither {
        return .{};
    }
};

pub const AnotherClassForEither = struct {
    _unused: u8 = 0,

    pub fn init() AnotherClassForEither {
        return .{};
    }
};

fn isInstance(comptime T: type, env: Env, value: Value) bool {
    _ = napi.Class(T).unwrap(env, value.raw) catch {
        _ = env.takeException();
        return false;
    };
    return true;
}

pub fn receiveClassOrNumber(env: Env, either: napi.Typed(Value, "number | JsClassForEither")) !u32 {
    if (isInstance(JsClassForEither, env, either.value)) return 100;
    return (try either.value.as(u32, undefined)) + 1;
}

pub fn receiveMutClassOrNumber(env: Env, either: napi.Typed(Value, "number | JsClassForEither")) !u32 {
    if (isInstance(JsClassForEither, env, either.value)) return 100;
    return (try either.value.as(u32, undefined)) + 1;
}

pub fn receiveDifferentClass(env: Env, either: napi.Typed(Value, "JsClassForEither | AnotherClassForEither")) !u32 {
    if (isInstance(JsClassForEither, env, either.value)) return 42;
    _ = try napi.Class(AnotherClassForEither).unwrap(env, either.value.raw);
    return 100;
}

pub fn returnEitherClass(env: Env, input: i32) !napi.Typed(Value, "number | JsClassForEither") {
    if (input > 0) return .{ .value = try Value.from(env, @as(u32, @intCast(input))) };
    return .{ .value = try Value.from(env, JsClassForEither{}) };
}

pub fn eitherFromOption() ?JsClassForEither {
    return .{};
}

pub fn eitherFromObjects(input: Value) ![]const u8 {
    if (try input.has("foo")) return "A";
    if (try input.has("bar")) return "B";
    return "C";
}

pub fn eitherF64OrU32(input: f64) f64 {
    return input;
}

/// `number | Promise<number>`: napi.Promise adopts plain values too.
fn greaterThan10(n: u32) bool {
    return n > 10;
}

pub fn promiseInEither(env: Env, input: napi.Typed(Value, "number | Promise<number>")) !napi.Promise(bool) {
    const t = try input.value.typeOf();
    if (t != .number and t != .object) return env.throw(.type_error, "expected a number or a Promise", .{});
    return thenGreaterThan10(env, input.value);
}

fn thenGreaterThan10(env: Env, value: Value) !napi.Promise(bool) {
    const deferred = try napi.Deferred(bool).init(env);
    const promise = try napi.Promise(u32).fromNapi(env, value.raw, undefined);
    try promise.then(deferred, Compare.resolved, Compare.rejected);
    return deferred.promise();
}

const Compare = struct {
    fn resolved(deferred: napi.Deferred(bool), env: Env, n: u32) !void {
        try deferred.resolve(env, greaterThan10(n));
    }

    fn rejected(deferred: napi.Deferred(bool), env: Env, reason: Value) !void {
        try deferred.rejectValue(env, reason);
    }
};

pub fn eitherPromiseInEitherA(env: Env, input: napi.Typed(Value, "Promise<number> | number | string")) !napi.Promise(bool) {
    if (try input.value.typeOf() == .string) {
        const deferred = try napi.Deferred(bool).init(env);
        try deferred.resolve(env, (try stringLength(env, input.value)) > 10);
        return deferred.promise();
    }
    return thenGreaterThan10(env, input.value);
}

pub fn asyncPlus100(env: Env, p: napi.Promise(u32)) !napi.Promise(u32) {
    const deferred = try napi.Deferred(u32).init(env);
    try p.then(deferred, Plus100.resolved, Plus100.rejected);
    return deferred.promise();
}

const Plus100 = struct {
    fn resolved(deferred: napi.Deferred(u32), env: Env, n: u32) !void {
        try deferred.resolve(env, n + 100);
    }

    fn rejected(deferred: napi.Deferred(u32), env: Env, reason: Value) !void {
        try deferred.rejectValue(env, reason);
    }
};

// --- async tasks -------------------------------------------------------------------------------

fn addInts(a: u32, b: u32) u32 {
    return a + b;
}

pub fn withoutAbortController(a: u32, b: u32) napi.Async(u32) {
    return .spawn(addInts, .{ a, b });
}

pub fn withAbortController(a: u32, b: u32, signal: napi.AbortSignal) napi.Async(u32) {
    return napi.Async(u32).spawn(addInts, .{ a, b }).cancelOn(signal);
}

fn nothing() ?u32 {
    return null;
}

pub fn asyncTaskOptionalReturn() napi.Async(?u32) {
    return .spawn(nothing, .{});
}

pub fn asyncTaskReadFile(path: []const u8) napi.Async(BufferResult) {
    return .spawn(readFileBuffer, .{path});
}

fn readFileBuffer(alloc: Allocator, path: []const u8) !BufferResult {
    return .{ .data = try std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .unlimited) };
}

fn rangeArray(alloc: Allocator, n: u32) ![]const u32 {
    const out = try alloc.alloc(u32, n);
    for (out, 0..) |*o, i| o.* = @intCast(i);
    return out;
}

pub fn asyncResolveArray(inner: u32) napi.Async([]const u32) {
    return .spawn(rangeArray, .{inner});
}

fn bytesFromNumbers(alloc: Allocator, data: []const u8) !napi.ArrayBuffer {
    return .{ .data = try alloc.dupe(u8, data) };
}

/// A `number[]` of bytes (a `[]const u8` parameter would be a string).
pub fn asyncTaskArraybuffer(alloc: Allocator, numbers: []const Byte) !napi.Async(napi.ArrayBuffer) {
    const data = try alloc.alloc(u8, numbers.len);
    for (data, numbers) |*d, n| d.* = n.byte;
    return .spawn(bytesFromNumbers, .{data});
}

/// A byte read from a JS number.
pub const Byte = struct {
    byte: u8,

    pub const napi_ts = .{ .literal = "number" };

    pub fn fromNapi(env: Env, raw: c.napi_value, arena: Allocator) napi.Error!Byte {
        return .{ .byte = try napi.fromJs(u8, env, raw, arena) };
    }
};

/// The object is flagged as the task settles, on the JS thread.
pub fn asyncTaskFinally(inner: Value) !napi.Async(FlagOnSettle) {
    return .spawn(passFlag, .{FlagOnSettle{ .ref = try inner.ref() }});
}

fn passFlag(flag: FlagOnSettle) FlagOnSettle {
    return flag;
}

pub const FlagOnSettle = struct {
    ref: napi.Ref,

    pub const napi_ts = .{ .literal = "void" };

    pub fn toNapi(self: FlagOnSettle, env: Env) napi.Error!c.napi_value {
        defer self.ref.deinit(env);
        const obj = try self.ref.get(env);
        try obj.set("resolve", true);
        try obj.set("finally", true);
        return env.getUndefined();
    }
};

// --- BigInt ------------------------------------------------------------------------------------

pub fn bigintAdd(a: i128, b: i128) i128 {
    return a + b;
}

pub fn createBigInt() i128 {
    return -3689348814741910323300;
}

pub fn createBigIntI64() napi.BigInt(i64) {
    return .{ .value = 100 };
}

pub fn bigintGetU64AsString(alloc: Allocator, bi: napi.BigInt(u64)) ![]u8 {
    return std.fmt.allocPrint(alloc, "{d}", .{bi.value});
}

pub fn bigintFromI64() napi.BigInt(i64) {
    return .{ .value = 100 };
}

pub fn bigintFromI128() i128 {
    return -100;
}

// --- dates -------------------------------------------------------------------------------------

pub fn dateToNumber(d: napi.Date) f64 {
    return d.ms;
}

pub fn chronoUtcDateToMillis(d: napi.Date) f64 {
    return d.ms;
}

pub fn chronoLocalDateToMillis(d: napi.Date) f64 {
    return d.ms;
}

pub fn chronoDateWithTimezoneToMillis(d: napi.Date) f64 {
    return d.ms;
}

pub fn chronoDateAdd1Minute(d: napi.Date) napi.Date {
    return .{ .ms = d.ms + 60 * 1000 };
}

pub fn chronoDateFixtureReturn1() napi.Date {
    // 2024-02-07T18:28:18-0800
    return .{ .ms = 1707359298000 };
}

pub fn chronoDateFixtureReturn2() napi.Date {
    // 2024-02-07T18:28:18+0530
    return .{ .ms = 1707310698000 };
}

pub fn chronoNativeDateTime(d: napi.Date) f64 {
    return d.ms;
}

pub fn chronoNativeDateTimeReturn() napi.Date {
    // 2016-12-23T15:25:59.325Z
    return .{ .ms = 1482506759325 };
}

// --- misc classes and objects ------------------------------------------------------------------

pub const Rule = struct {
    name: []const u8,
    handler: napi.Function(fn (u32) u32),
};

pub fn callRuleHandler(rule: Rule, arg: u32) !u32 {
    return rule.handler.call(.{arg});
}

pub const Meta = struct { merge: bool };

/// `[string, number, Meta?]`; a missing third element is `undefined`.
pub fn mergeTupleArray(env: Env, alloc: Allocator, t1: Value, t2: Value) !Value {
    const meta2 = try t2.at(2);
    const merge = if (try meta2.typeOf() == .object) try (try meta2.get("merge")).as(bool, alloc) else false;
    if (!merge) {
        const out = try Value.from(env, .{ try (try t1.at(0)).as([]const u8, alloc), try (try t1.at(1)).as(u32, alloc) });
        try out.setAt(2, {});
        return out;
    }
    const first = try std.mem.concat(alloc, u8, &.{ try (try t1.at(0)).as([]const u8, alloc), try (try t2.at(0)).as([]const u8, alloc) });
    const second = (try (try t1.at(1)).as(u32, alloc)) + (try (try t2.at(1)).as(u32, alloc));
    const out = try Value.from(env, .{ first, second });
    try out.setAt(2, meta2);
    return out;
}

pub const ClassInArray = struct {
    value: u32,

    pub fn init(value: u32) ClassInArray {
        return .{ .value = value };
    }
};

pub fn getClassFromArray(env: Env, arr: Value) !?u32 {
    const first = try arr.at(0);
    if ((try first.typeOf()) != .object) return null;
    return (try napi.Class(ClassInArray).unwrap(env, first.raw)).value;
}

// --- thread-safe functions -------------------------------------------------------------------
// napi-rs's default ("callee handled") convention passes an error or `null`
// first; here that is a `?u32` that is always null.

const ErrFirstU32 = napi.ThreadsafeFunction(fn (?u32, u32) void);

fn callOnce(comptime Tsfn: type, tsfn: Tsfn, args: Tsfn.Args) void {
    defer tsfn.release();
    tsfn.call(args) catch {};
}

fn callOnceBlocking(comptime Tsfn: type, tsfn: Tsfn, args: Tsfn.Args) void {
    defer tsfn.release();
    tsfn.callBlocking(args) catch {};
}

pub fn callThreadsafeFunction(tsfn: ErrFirstU32) !void {
    defer tsfn.release();
    for (0..100) |n| {
        try tsfn.acquire();
        napi.spawnDetached(callOnce, .{ ErrFirstU32, tsfn, .{ null, @as(u32, @intCast(n)) } }) catch |err| {
            tsfn.release();
            return err;
        };
    }
}

pub fn threadsafeFunctionFatalMode(cb: napi.ThreadsafeFunction(fn (bool) void)) !void {
    try napi.spawnDetached(callOnceBlocking, .{ @TypeOf(cb), cb, .{true} });
}

pub fn acceptThreadsafeFunction(func: ErrFirstU32) !void {
    try napi.spawnDetached(callOnce, .{ ErrFirstU32, func, .{ null, 1 } });
}

pub fn acceptThreadsafeFunctionFatal(func: napi.ThreadsafeFunction(fn (u32) void)) !void {
    try napi.spawnDetached(callOnce, .{ @TypeOf(func), func, .{1} });
}

const TupleArgs = napi.ThreadsafeFunction(fn (?u32, u32, bool, []const u8) void);

pub fn acceptThreadsafeFunctionTupleArgs(func: TupleArgs) !void {
    try napi.spawnDetached(callOnce, .{ TupleArgs, func, .{ null, 1, false, "NAPI-RS" } });
}

pub const ObjectOnlyFromJs = struct {
    count: u32,
    callback: ErrFirstU32,
};

pub fn receiveObjectOnlyFromJs(obj: napi.Typed(ObjectOnlyFromJs, "{ count: number, callback: (err: Error | null, count: number) => void }")) !void {
    try napi.spawnDetached(callOnce, .{ ErrFirstU32, obj.value.callback, .{ null, obj.value.count } });
}

const Multiply = napi.ThreadsafeFunction(fn (u32, u32) void);

/// Three calls from other threads, as napi-rs makes through three
/// thread-safe functions built from the same callback.
pub fn buildThreadsafeFunctionFromFunction(callback: Multiply) !void {
    defer callback.release();
    for (0..3) |_| {
        try callback.acquire();
        napi.spawnDetached(callOnce, .{ Multiply, callback, .{ 1, 2 } }) catch |err| {
            callback.release();
            return err;
        };
    }
}

pub fn buildThreadsafeFunctionFromFunctionCalleeHandle(callback: napi.ThreadsafeFunction(fn () void)) !void {
    try napi.spawnDetached(callOnce, .{ @TypeOf(callback), callback, .{} });
}

fn spawnInner(tsfn: ErrFirstU32) void {
    napi.spawnDetached(callOnce, .{ ErrFirstU32, tsfn, .{ null, 42 } }) catch tsfn.release();
}

pub fn spawnThreadInThread(tsfn: ErrFirstU32) !void {
    try napi.spawnDetached(spawnInner, .{tsfn});
}

const FooBar = struct { foo: []const u8 };

pub fn callbackInSpawn(env: Env, callback: napi.ThreadsafeFunction(fn (FooBar) void)) !void {
    try napi.spawnOnPool(env, callOnce, .{ @TypeOf(callback), callback, .{FooBar{ .foo = "bar" }} });
}

// --- thread-safe function results (napi.Outcome, 1.8) ----------------------------------------
// napi-rs `call_with_return_value` / `call_async`: the JS return value (or
// exception, or a returned promise's outcome) comes back to the calling
// thread. Here a pool task polls the call (`Pending.poll`), so no thread
// waits while JS runs, and settles with the outcome: a throw rejects the
// promise with the very value JS threw.

fn PollCall(comptime Tsfn: type) type {
    return struct {
        fn run(alloc: Allocator, waker: napi.Waker, pending: Tsfn.Pending) !napi.Poll(napi.Outcome(Tsfn.Result)) {
            return switch (pending.poll(alloc, waker)) {
                .pending => .pending,
                .ready => |outcome| .{ .ready = try outcome },
            };
        }
    };
}

/// Starts `tsfn(args...)` and returns a task that settles with its outcome.
fn awaitCall(comptime Tsfn: type, tsfn: Tsfn, args: Tsfn.Args) !napi.Async(napi.Outcome(Tsfn.Result)) {
    defer tsfn.release();
    const pending = try tsfn.start(args);
    return .spawn(PollCall(Tsfn).run, .{pending});
}

fn rejectWith(value: napi.Captured) napi.Outcome(void) {
    return .{ .threw = value };
}

/// A task that rejects with a JS value captured on the JS thread.
pub fn asyncTaskRejectWithCapturedValue(value: napi.Captured) napi.Async(napi.Outcome(void)) {
    return .spawn(rejectWith, .{value});
}

const ReturnsString = napi.ThreadsafeFunction(fn () []const u8);

fn callWithCallbackThread(tsfn: ReturnsString) void {
    defer tsfn.release();
    var arena: std.heap.ArenaAllocator = .init(napi.allocator);
    defer arena.deinit();
    // (Blocks this thread until JS has returned.)
    const outcome = tsfn.callWait(arena.allocator(), .{}) catch return;
    outcome.deinit();
}

pub fn tsfnCallWithCallback(tsfn: ReturnsString) !void {
    errdefer tsfn.release();
    try napi.spawnDetached(callWithCallbackThread, .{tsfn});
}

const ThreeArgs = napi.ThreadsafeFunction(fn (u32, u32, u32) []const u8);

pub fn tsfnAsyncCall(tsfn: ThreeArgs) !napi.Async(napi.Outcome([]const u8)) {
    return awaitCall(ThreeArgs, tsfn, .{ 0, 1, 2 });
}

/// Whatever the callback returns (or its promise resolves with) is ignored.
const NoArgs = napi.ThreadsafeFunction(fn () void);

pub fn tsfnThrowFromJs(tsfn: NoArgs) !napi.Async(napi.Outcome(void)) {
    return awaitCall(NoArgs, tsfn, .{});
}

pub fn tsfnThrowFromJsCallbackContainsTsfn(tsfn: NoArgs) !napi.Async(napi.Outcome(void)) {
    return awaitCall(NoArgs, tsfn, .{});
}

pub fn tsfnThrowFromJsCatchRecover(tsfn: NoArgs) !napi.Async(napi.Outcome(void)) {
    return awaitCall(NoArgs, tsfn, .{});
}

const TakesString = napi.ThreadsafeFunction(fn ([]const u8) void);

pub fn tsfnThrowFromJsCatch(tsfn: TakesString) !napi.Async(napi.Outcome(void)) {
    return awaitCall(TakesString, tsfn, .{"foo"});
}

/// Err-first: `(null, 'foo')`.
const ErrFirstString = napi.ThreadsafeFunction(fn (?anyerror, []const u8) void);

pub fn tsfnThrowFromJsCatchHandled(tsfn: ErrFirstString) !napi.Async(napi.Outcome(void)) {
    return awaitCall(ErrFirstString, tsfn, .{ null, "foo" });
}

const ErrFirstAnswer = napi.ThreadsafeFunction(fn (?anyerror, u32) u32);

pub fn tsfnReturnPromise(tsfn: ErrFirstAnswer) !napi.Async(napi.Outcome(u32)) {
    return awaitCall(ErrFirstAnswer, tsfn, .{ null, 3 });
}

fn returnPromiseTimeoutWork(alloc: Allocator, tsfn: ErrFirstAnswer) !napi.Outcome(u32) {
    defer tsfn.release();
    const pending = try tsfn.start(.{ null, 3 });
    errdefer pending.deinit();
    return pending.timedWait(alloc, 150 * std.time.ns_per_ms);
}

/// Rejects with `Timeout` when the promise takes longer than 150 ms.
pub fn tsfnReturnPromiseTimeout(tsfn: ErrFirstAnswer) napi.Async(napi.Outcome(u32)) {
    return .spawn(returnPromiseTimeoutWork, .{tsfn});
}

const ErrFirstUnknown = napi.ThreadsafeFunction(fn (?anyerror, u32) void);

fn plus110(alloc: Allocator, waker: napi.Waker, pending: ErrFirstUnknown.Pending) !napi.Poll(u32) {
    return switch (pending.poll(alloc, waker)) {
        .pending => .pending,
        .ready => |outcome| blk: {
            try (try outcome).unwrap();
            break :blk .{ .ready = 110 };
        },
    };
}

pub fn callAsyncWithUnknownReturnValue(tsfn: ErrFirstUnknown) !napi.Async(u32) {
    defer tsfn.release();
    const pending = try tsfn.start(.{ null, 42 });
    return .spawn(plus110, .{pending});
}

// Errors created off the JS thread reach the callback as `Error` objects
// (message and `code`: the error's name).
const ErrFirst = napi.ThreadsafeFunction(fn (?anyerror) void);

pub fn threadsafeFunctionThrowError(tsfn: ErrFirst) !void {
    try napi.spawnDetached(callOnce, .{ ErrFirst, tsfn, .{error.ThrowFromNative} });
}

pub fn threadsafeFunctionThrowErrorWithStatus(tsfn: ErrFirst) !void {
    try napi.spawnDetached(callOnce, .{ ErrFirst, tsfn, .{error.CustomErrorStatus} });
}

pub fn threadsafeFunctionBuildThrowErrorWithStatus(tsfn: ErrFirst) !void {
    try napi.spawnDetached(callOnce, .{ ErrFirst, tsfn, .{error.CustomErrorStatus} });
}

const PassBack = napi.ThreadsafeFunction(fn (napi.Captured) void);

/// The JS value captured on the JS thread is handed to the callback from
/// another thread, as itself.
pub fn threadsafeFunctionClosureCapture(value: napi.Captured, tsfn: PassBack) !void {
    errdefer value.deinit();
    try napi.spawnDetached(callOnce, .{ PassBack, tsfn, .{value} });
}

// --- per-member attributes and symbol keys (napi_members, 1.8) --------------------------------

pub const NotWritableClass = struct {
    name: []u8,

    pub const napi_members = .{ .setName = .{ .writable = false } };

    pub fn init(name: []const u8) !NotWritableClass {
        return .{ .name = try napi.allocator.dupe(u8, name) };
    }

    pub fn deinit(self: *NotWritableClass) void {
        napi.allocator.free(self.name);
    }

    pub fn setName(self: *NotWritableClass, name: []const u8) !void {
        const copy = try napi.allocator.dupe(u8, name);
        napi.allocator.free(self.name);
        self.name = copy;
    }
};

/// napi-rs's static members default to no attributes at all; napi-zig's
/// to writable and configurable, so each is spelled out.
pub const StaticPropertyFlags = struct {
    _unused: u8 = 0,

    pub const napi_members = .{
        .defaultFlags = .{ .writable = false, .enumerable = false, .configurable = false },
        .writableConfigurable = .{ .writable = true, .enumerable = false, .configurable = true },
        .enumerableOnly = .{ .writable = false, .enumerable = true, .configurable = false },
        .allOff = .{ .writable = false, .enumerable = false, .configurable = false },
        .create = .{ .writable = true, .enumerable = false, .configurable = false },
        .instanceNotWritable = .{ .writable = false, .enumerable = true, .configurable = true },
    };

    pub fn defaultFlags() u32 {
        return 1;
    }
    pub fn writableConfigurable() u32 {
        return 2;
    }
    pub fn enumerableOnly() u32 {
        return 3;
    }
    pub fn allOff() u32 {
        return 4;
    }
    pub fn create() StaticPropertyFlags {
        return .{};
    }
    pub fn instanceNotWritable(_: *const StaticPropertyFlags) u32 {
        return 5;
    }
};

pub const WellKnownSymbolClass = struct {
    _value: i64,
    _tag: [64]u8 = undefined,
    _tag_len: usize = 0,
    spreadable: bool = false,
    disposed: bool = false,

    pub const napi_members = .{
        .tag = .{ .symbol = .to_string_tag },
        .toPrimitive = .{ .symbol = .to_primitive },
        .classToPrimitive = .{ .symbol = .to_primitive, .writable = false, .enumerable = false, .configurable = false },
        .dispose = .{ .symbol = .dispose },
        .spreadable = .{ .symbol = .is_concat_spreadable },
    };
    pub const napi_accessors = .{ .tag = .{ .get = getTag, .set = setTag } };

    pub fn init(value: i64) WellKnownSymbolClass {
        var self: WellKnownSymbolClass = .{ ._value = value };
        self.storeTag("WellKnownSymbolClass");
        return self;
    }

    fn storeTag(self: *WellKnownSymbolClass, tag: []const u8) void {
        const n = @min(tag.len, self._tag.len);
        @memcpy(self._tag[0..n], tag[0..n]);
        self._tag_len = n;
    }

    fn getTag(self: *const WellKnownSymbolClass) []const u8 {
        return self._tag[0..self._tag_len];
    }

    fn setTag(self: *WellKnownSymbolClass, tag: []const u8) void {
        self.storeTag(tag);
    }

    pub fn toPrimitive(self: *const WellKnownSymbolClass, env: Env, hint: []const u8) !Value {
        if (std.mem.eql(u8, hint, "string")) {
            var buf: [64]u8 = undefined;
            return Value.from(env, try std.fmt.bufPrint(&buf, "value:{d}", .{self._value}));
        }
        return Value.from(env, self._value);
    }

    pub fn classToPrimitive(alloc: Allocator, hint: []const u8) ![]u8 {
        return std.fmt.allocPrint(alloc, "WellKnownSymbolClass:{s}", .{hint});
    }

    pub fn dispose(self: *WellKnownSymbolClass) void {
        self.disposed = true;
    }
};

pub const SymbolNamedClass = struct {
    value: i64,
    field: i64,
    readonly_field: i64,
    unusual_name: i64,

    pub const napi_members = .{
        .value = .{ .symbol_for = "_value", .enumerable = false },
        .field = .{ .symbol_for = "napi.test.field" },
        .readonly_field = .{ .symbol_for = "napi.test.readonly", .writable = false },
        .unusual_name = .{ .symbol_for = "内部\x00属性" },
        .increment = .{ .symbol_for = "_method", .writable = false, .configurable = false },
        .emptyName = .{ .symbol_for = "" },
        ._method = .{ .enumerable = true },
        .shared = .{ .enumerable = true },
        .staticMethod = .{ .symbol_for = "_method" },
        .factory = .{ .symbol_for = "napi.test.factory" },
        .staticShared = .{ .name = "shared" },
    };
    pub const napi_accessors = .{ ._value = .{ .get = getPlus100, .set = setMinus100 } };

    pub fn init(value: i64) SymbolNamedClass {
        return .{ .value = value, .field = value, .readonly_field = value, .unusual_name = value };
    }

    fn getPlus100(self: *const SymbolNamedClass) i64 {
        return self.value + 100;
    }

    fn setMinus100(self: *SymbolNamedClass, value: i64) void {
        self.value = value + 100;
    }

    pub fn increment(self: *const SymbolNamedClass) i64 {
        return self.value + 1;
    }

    pub fn _method(self: *const SymbolNamedClass) i64 {
        return self.value + 201;
    }

    pub fn emptyName(self: *const SymbolNamedClass) i64 {
        return self.value;
    }

    pub fn shared(self: *const SymbolNamedClass) i64 {
        return self.value + 300;
    }

    pub fn staticShared(value: i64) i64 {
        return value + 400;
    }

    pub fn staticMethod(value: i64) i64 {
        return value + 1;
    }

    pub fn factory(value: i64) SymbolNamedClass {
        return init(value);
    }
};

pub const SymbolNamedFields = struct {
    value: i64,
    label: []u8,

    pub const napi_members = .{ .value = .{ .symbol_for = "napi.test.autoField" } };

    pub fn init(value: i64, label: []const u8) !SymbolNamedFields {
        return .{ .value = value, .label = try napi.allocator.dupe(u8, label) };
    }

    pub fn deinit(self: *SymbolNamedFields) void {
        napi.allocator.free(self.label);
    }
};

/// napi-rs issue 3427: a class exported under another name, taken as an
/// argument.
pub const RenamedForIssue3427 = struct {
    value: u32,

    pub fn init(value: u32) RenamedForIssue3427 {
        return .{ .value = value };
    }
};

pub fn issue3427Strict(value: *const RenamedForIssue3427) u32 {
    return value.value;
}

pub fn issue3427Either(value: *const RenamedForIssue3427) u32 {
    return value.value;
}

// Keys known only at run time: defined by hand.

fn symbolFor(env: Env, name: []const u8) !c.napi_value {
    return (try napi.Symbol.forKey(env, name)).raw;
}

/// `{ [Symbol.for(name)]: 42, stringValue: 42, valueName: 42 }`
pub fn defineSymbolObject(env: Env, name: []const u8) !Value {
    const object = try newObject(env);
    const answer = try napi.toJs(env, @as(u32, 42));
    const props = [_]c.napi_property_descriptor{
        .{ .name = try symbolFor(env, name), .value = answer, .attributes = c.napi_default_jsproperty },
        .{ .utf8name = "stringValue", .value = answer, .attributes = c.napi_default_jsproperty },
        .{ .utf8name = "valueName", .value = answer, .attributes = c.napi_default_jsproperty },
    };
    try env.check(c.napi_define_properties(env.raw, object.raw, props.len, &props));
    return object;
}

fn symbolClassConstructor(raw_env: c.napi_env, info: c.napi_callback_info) callconv(.c) c.napi_value {
    var this: c.napi_value = null;
    if (c.napi_get_cb_info(raw_env, info, null, null, &this, null) != .ok) return null;
    const env: Env = .{ .raw = raw_env };
    const answer = napi.toJs(env, @as(u32, 42)) catch return null;
    _ = c.napi_set_named_property(raw_env, this, "stringValue", answer);
    _ = c.napi_set_named_property(raw_env, this, "valueName", answer);
    return this;
}

/// A class defined at run time whose prototype has `[Symbol.for(name)]: 42`.
pub fn defineSymbolClass(env: Env, name: []const u8) !Value {
    const props = [_]c.napi_property_descriptor{
        .{ .name = try symbolFor(env, name), .value = try napi.toJs(env, @as(u32, 42)), .attributes = c.napi_default_jsproperty },
    };
    var ctor: c.napi_value = null;
    try env.check(c.napi_define_class(env.raw, "SymbolClass", 11, &symbolClassConstructor, null, props.len, &props, &ctor));
    return .{ .env = env, .raw = ctor };
}

// --- napi.External (1.8) ----------------------------------------------------------------------
// napi-rs `External<T>`: an opaque, type-checked handle. napi-zig refuses a
// wrong external with its own TypeError; these wrappers rethrow it the way
// napi-rs reports it (code InvalidArg).

fn externalOf(comptime T: type, env: Env, value: Value) !napi.External(T) {
    return napi.External(T).fromNapi(env, value.raw, undefined) catch {
        _ = env.takeException();
        return throwCode(env, "InvalidArg", "<u32> on `External` is not the type of wrapped object");
    };
}

pub fn createExternal(value: u32) napi.External(u32) {
    return .init(value);
}

pub fn createExternalRef(value: u32) napi.External(u32) {
    return .init(value);
}

pub fn getExternal(env: Env, external: napi.Typed(Value, "ExternalObject<'u32'>")) !u32 {
    return (try externalOf(u32, env, external.value)).ptr.*;
}

pub fn getExternalRef(env: Env, external: napi.Typed(Value, "ExternalObject<'u32'>")) !u32 {
    return (try externalOf(u32, env, external.value)).ptr.*;
}

pub fn mutateExternal(env: Env, external: napi.Typed(Value, "ExternalObject<'u32'>"), value: u32) !void {
    (try externalOf(u32, env, external.value)).ptr.* = value;
}

const ExternalText = struct {
    text: []u8,

    pub fn deinit(self: *ExternalText) void {
        napi.allocator.free(self.text);
    }
};

pub fn createExternalString(text: []const u8) !napi.External(ExternalText) {
    return .create(.{ .text = try napi.allocator.dupe(u8, text) });
}

pub fn createOptionalExternal(value: ?u32) napi.External(?u32) {
    return .init(value);
}

pub fn getOptionalExternal(env: Env, external: napi.Typed(Value, "ExternalObject<'?u32'>")) !?u32 {
    return (try externalOf(?u32, env, external.value)).ptr.*;
}

pub fn mutateOptionalExternal(env: Env, external: napi.Typed(Value, "ExternalObject<'?u32'>"), value: u32) !void {
    (try externalOf(?u32, env, external.value)).ptr.* = value;
}

var foreign_payload: u64 = 0xdead_beef;

/// An external made by plain Node-API, not tagged by napi-zig.
pub fn createForeignExternal(env: Env) !Value {
    var result: c.napi_value = null;
    try env.check(c.napi_create_external(env.raw, &foreign_payload, null, null, &result));
    return .{ .env = env, .raw = result };
}

// --- handle scopes -------------------------------------------------------------------------

/// The length of each string, 1 for objects, 0 otherwise; each element is
/// looked at inside a handle scope of its own.
pub fn shorterScope(env: Env, alloc: Allocator, arr: Value) ![]const u32 {
    const out = try alloc.alloc(u32, try arr.len());
    for (out, 0..) |*slot, i| {
        var scope: c.napi_handle_scope = null;
        try env.check(c.napi_open_handle_scope(env.raw, &scope));
        defer _ = c.napi_close_handle_scope(env.raw, scope);
        const value = try arr.at(@intCast(i));
        slot.* = switch (try value.typeOf()) {
            .string => try stringLength(env, value),
            .object => 1,
            else => 0,
        };
    }
    return out;
}

/// Calls `create_string` until it returns null and keeps the longest
/// string, escaping it from each iteration's scope.
pub fn shorterEscapableScope(env: Env, create_string: napi.Function(fn () napi.Value)) !Value {
    var longest = try env.createString("");
    var longest_len: u32 = 0;
    while (true) {
        var scope: c.napi_escapable_handle_scope = null;
        try env.check(c.napi_open_escapable_handle_scope(env.raw, &scope));
        defer _ = c.napi_close_escapable_handle_scope(env.raw, scope);
        const elem = try create_string.call(.{});
        if (elem.isNullish()) break;
        const len = try stringLength(env, elem);
        if (len > longest_len) {
            longest_len = len;
            try env.check(c.napi_escape_handle(env.raw, scope, elem.raw, &longest));
        }
    }
    return .{ .env = env, .raw = longest };
}

// --- more classes ----------------------------------------------------------------------------

pub const ComplexClass = struct {
    _value: []u8,
    number: i32,

    pub const napi_accessors = .{ .value = .{ .get = getValue } };

    /// `value` is a string or another `ComplexClass` (cloned).
    pub fn init(env: Env, value: napi.Typed(Value, "string | ComplexClass"), number: i32) !ComplexClass {
        var arena: std.heap.ArenaAllocator = .init(napi.allocator);
        defer arena.deinit();
        const text = if (try value.value.typeOf() == .string)
            try napi.allocator.dupe(u8, try value.value.as([]const u8, arena.allocator()))
        else
            try std.fmt.allocPrint(napi.allocator, "cloned:{s}", .{(try napi.Class(ComplexClass).unwrap(env, value.value.raw))._value});
        return .{ ._value = text, .number = number };
    }

    pub fn deinit(self: *ComplexClass) void {
        napi.allocator.free(self._value);
    }

    fn getValue(self: *const ComplexClass) []const u8 {
        return self._value;
    }

    pub fn methodOne(self: *const ComplexClass, alloc: Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "method_one: {s}", .{self._value});
    }

    pub fn methodTwo(self: *const ComplexClass) i32 {
        return self.number * 2;
    }

    pub fn methodThree(self: *const ComplexClass, alloc: Allocator) ![]u8 {
        return std.fmt.allocPrint(alloc, "method_three: {s} - {d}", .{ self._value, self.number });
    }

    pub fn methodFour(self: *const ComplexClass) bool {
        return self.number > 0;
    }

    pub fn methodFive(self: *const ComplexClass, alloc: Allocator) ![]u8 {
        return std.ascii.allocUpperString(alloc, self._value);
    }
};

pub const Thing = struct {
    _unused: u8 = 0,

    pub fn init() Thing {
        return .{};
    }
};

pub const ThingList = struct {
    _unused: u8 = 0,

    pub const napi_accessors = .{ .thing = .{ .get = getThing } };

    pub fn init() ThingList {
        return .{};
    }

    fn getThing(_: *const ThingList) Thing {
        return .{};
    }
};

pub fn arrayParams(arr: []const napi.Value) u32 {
    return @intCast(arr.len);
}

comptime {
    napi.module(@This());
}

// --- reading a JS ReadableStream (napi.ReadableStreamReader, 1.9) ----------------------------
// napi-rs `ReadableStream<T>` input, `Reader`, `ReaderCancelHandle`. A
// polling `napi.Async` task reads the stream (no thread waits for JS); the
// reader is owned by the task it is handed to. A shared handle
// (`reader.share()`) plays the part of napi-rs's cancel handle.

const ByteReader = napi.ReadableStreamReader(napi.Bytes);
const PromiseTsfn = napi.ThreadsafeFunction(fn () void);
const PromiseWait = PromiseTsfn.Pending;

/// The message of a captured error, on the JS thread (released).
fn capturedMessage(env: Env, thrown: napi.Captured) !c.napi_value {
    defer thrown.deinitOnJsThread(env);
    const value = try thrown.value(env);
    const message = value.get("message") catch {
        _ = env.takeException();
        return env.getNull();
    };
    return message.raw;
}

/// `null` when a cancel fulfilled, else the message of its rejection.
const CancelMessage = struct {
    thrown: ?napi.Captured,

    pub const napi_ts = .{ .literal = "string | null" };

    pub fn toNapi(self: CancelMessage, env: Env) napi.Error!c.napi_value {
        const thrown = self.thrown orelse return env.getNull();
        return capturedMessage(env, thrown);
    }

    fn of(result: napi.ReadError!napi.Outcome(void)) CancelMessage {
        const outcome = result catch return .{ .thrown = null };
        return .{ .thrown = if (outcome == .threw) outcome.threw else null };
    }
};

fn AcceptStream() type {
    return struct {
        fn run(alloc: Allocator, waker: napi.Waker, reader: ByteReader, acc: *std.ArrayList(u8)) !napi.Poll(napi.Outcome(napi.Buffer)) {
            while (true) switch (reader.next(alloc, waker)) {
                .pending => return .pending,
                .ready => |step| switch (try step) {
                    .returned => |chunk| {
                        const bytes = chunk orelse return .{ .ready = .{ .returned = .{ .data = acc.items } } };
                        try acc.appendSlice(alloc, bytes.data);
                    },
                    .threw => |thrown| return .{ .ready = .{ .threw = thrown } },
                },
            };
        }
    };
}

/// Concatenates the chunks of a byte stream into a `Buffer`.
pub fn acceptStream(alloc: Allocator, stream: ByteReader) !napi.Async(napi.Outcome(napi.Buffer)) {
    const acc = try alloc.create(std.ArrayList(u8));
    acc.* = .empty;
    return .spawn(AcceptStream().run, .{ stream, acc });
}

fn drainCount(alloc: Allocator, waker: napi.Waker, reader: ByteReader, count: *u32) !napi.Poll(u32) {
    while (true) switch (reader.next(alloc, waker)) {
        .pending => return .pending,
        .ready => |step| switch (try step) {
            .returned => |chunk| if (chunk == null) return .{ .ready = count.* } else {
                count.* += 1;
            },
            // Dropped on the pool thread.
            .threw => |thrown| {
                thrown.deinit();
                return .{ .ready = count.* };
            },
        },
    };
}

/// Counts the chunks read, swallowing a read error.
pub fn drainStreamCount(alloc: Allocator, stream: ByteReader) !napi.Async(u32) {
    const count = try alloc.create(u32);
    count.* = 0;
    return .spawn(drainCount, .{ stream, count });
}

/// What `readThenCancel` / `cancelPendingRead` saw (null fields left out).
pub const ReaderCancelOutcome = struct {
    chunks: u32 = 0,
    cancel_error: ?napi.Captured = null,
    second_cancel_error: ?napi.Captured = null,
    ended: bool = false,
    stays_ended: bool = false,

    pub const napi_ts = .{ .literal = "{ chunks: number; cancelError?: string; secondCancelError?: string; ended: boolean; staysEnded: boolean }" };

    pub fn toNapi(self: ReaderCancelOutcome, env: Env) napi.Error!c.napi_value {
        const obj = try newObject(env);
        try obj.set("chunks", self.chunks);
        if (self.cancel_error) |e| try obj.set("cancelError", Value{ .env = env, .raw = try capturedMessage(env, e) });
        if (self.second_cancel_error) |e| try obj.set("secondCancelError", Value{ .env = env, .raw = try capturedMessage(env, e) });
        try obj.set("ended", self.ended);
        try obj.set("staysEnded", self.stays_ended);
        return obj.raw;
    }
};

const ReadThenCancel = struct {
    want: u32,
    reason: ?[]const u8,
    out: ReaderCancelOutcome = .{},
    phase: enum { reading, first, second } = .reading,
    cancel: ?ByteReader.Cancel = null,

    fn run(alloc: Allocator, waker: napi.Waker, reader: ByteReader, self: *ReadThenCancel) !napi.Poll(napi.Outcome(ReaderCancelOutcome)) {
        while (self.phase == .reading and self.out.chunks < self.want) switch (reader.next(alloc, waker)) {
            .pending => return .pending,
            .ready => |step| switch (try step) {
                .returned => |chunk| if (chunk == null) break else {
                    self.out.chunks += 1;
                },
                .threw => |thrown| return .{ .ready = .{ .threw = thrown } },
            },
        };
        while (true) {
            if (self.cancel == null) self.cancel = try reader.cancel(self.reason);
            const settled = switch (self.cancel.?.poll(alloc, waker)) {
                .pending => return .pending,
                .ready => |r| CancelMessage.of(r).thrown,
            };
            self.cancel = null;
            switch (self.phase) {
                .reading => {
                    self.out.cancel_error = settled;
                    self.phase = .first;
                },
                .first, .second => {
                    self.out.second_cancel_error = settled;
                    break;
                },
            }
        }
        self.out.ended = isEnd(reader.next(alloc, waker));
        self.out.stays_ended = isEnd(reader.next(alloc, waker));
        return .{ .ready = .{ .returned = self.out } };
    }
};

fn isEnd(poll: napi.Poll(napi.ReadError!napi.Outcome(?napi.Bytes))) bool {
    return switch (poll) {
        .pending => false,
        .ready => |r| if (r) |o| (o == .returned and o.returned == null) else |_| false,
    };
}

/// Reads up to `chunks` chunks, cancels twice through the reader, then
/// reads again.
pub fn readThenCancel(alloc: Allocator, stream: ByteReader, chunks: u32, reason: ?[]const u8) !napi.Async(napi.Outcome(ReaderCancelOutcome)) {
    const state = try alloc.create(ReadThenCancel);
    state.* = .{ .want = chunks, .reason = reason };
    return .spawn(ReadThenCancel.run, .{ stream, state });
}

const CancelPendingRead = struct {
    reason: ?[]const u8,
    pulled: ?PromiseWait,
    out: ReaderCancelOutcome = .{},
    reads: u2 = 0,
    first: ?ByteReader.Cancel = null,
    second: ?ByteReader.Cancel = null,
    cancels_settled: u2 = 0,

    /// Reads twice (`ended`, `stays_ended`) while, once `pulled` has
    /// resolved, cancelling twice through the other handle.
    fn run(alloc: Allocator, waker: napi.Waker, reader: ByteReader, handle: ByteReader, self: *CancelPendingRead) !napi.Poll(napi.Outcome(ReaderCancelOutcome)) {
        while (self.reads < 2) switch (reader.next(alloc, waker)) {
            .pending => break,
            .ready => |step| {
                const ended = if (step) |o| (o == .returned and o.returned == null) else |_| false;
                if (step) |o| o.deinit() else |_| {}
                if (self.reads == 0) self.out.ended = ended else self.out.stays_ended = ended;
                self.reads += 1;
            },
        };
        if (self.pulled) |pulled| switch (pulled.poll(alloc, waker)) {
            .pending => return .pending,
            .ready => |r| {
                self.pulled = null;
                if (r) |o| switch (o) {
                    .returned => {},
                    .threw => |thrown| return .{ .ready = .{ .threw = thrown } },
                } else |err| return err;
                // Both are sent before either is waited for.
                self.first = try handle.cancel(self.reason);
                self.second = try handle.cancel(self.reason);
                // (The cancel ended the reader: read on.)
                return run(alloc, waker, reader, handle, self);
            },
        };
        if (self.first) |p| switch (p.poll(alloc, waker)) {
            .pending => return .pending,
            .ready => |r| {
                self.first = null;
                self.out.cancel_error = CancelMessage.of(r).thrown;
            },
        };
        if (self.second) |p| switch (p.poll(alloc, waker)) {
            .pending => return .pending,
            .ready => |r| {
                self.second = null;
                self.out.second_cancel_error = CancelMessage.of(r).thrown;
            },
        };
        if (self.reads < 2) return .pending;
        return .{ .ready = .{ .returned = self.out } };
    }
};

/// Starts reading, waits until JS has a read in flight (`pulled`), then
/// cancels twice through a shared handle while that read is pending.
pub fn cancelPendingRead(env: Env, alloc: Allocator, stream: ByteReader, pulled: napi.Typed(Value, "Promise<undefined>"), reason: ?[]const u8) !napi.Async(napi.Outcome(ReaderCancelOutcome)) {
    const state = try alloc.create(CancelPendingRead);
    // (napi-zig's own way of following a promise from a task: the same
    // machinery as a thread-safe function's result.)
    state.* = .{ .reason = reason, .pulled = try PromiseTsfn.pendingFor(env, pulled.value.raw) };
    return .spawn(CancelPendingRead.run, .{ stream, stream.share(), state });
}

fn awaitCancel(alloc: Allocator, waker: napi.Waker, cancel: ByteReader.Cancel) napi.Poll(CancelMessage) {
    return switch (cancel.poll(alloc, waker)) {
        .pending => .pending,
        .ready => |r| .{ .ready = CancelMessage.of(r) },
    };
}

/// `stream.cancel(reason)`: rejects on a locked stream.
pub fn cancelReadableStream(stream: napi.Typed(Value, "ReadableStream<Uint8Array>"), reason: ?[]const u8) !Value {
    const s = stream.value;
    const cancel = try s.get("cancel");
    const env = s.env;
    const arg: Value = .{ .env = env, .raw = if (reason) |r| try env.createString(r) else try env.getUndefined() };
    return cancel.call(s, .{arg});
}

var stash_lock: std.atomic.Value(bool) = .init(false);
var stashed_handle: ?ByteReader = null;

fn takeStash() ?ByteReader {
    while (stash_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    defer stash_lock.store(false, .release);
    const h = stashed_handle;
    stashed_handle = null;
    return h;
}

fn putStash(handle: ?ByteReader) void {
    while (stash_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    const old = stashed_handle;
    stashed_handle = handle;
    stash_lock.store(false, .release);
    if (old) |h| h.deinit();
}

fn readToEndWork(alloc: Allocator, waker: napi.Waker, reader: ByteReader, count: *u32) !napi.Poll(napi.Outcome(u32)) {
    while (true) switch (reader.next(alloc, waker)) {
        .pending => return .pending,
        .ready => |step| switch (try step) {
            .returned => |chunk| if (chunk == null) return .{ .ready = .{ .returned = count.* } } else {
                count.* += 1;
            },
            .threw => |thrown| return .{ .ready = .{ .threw = thrown } },
        },
    };
}

/// Reads a stream on a task and cancels it from a JS call, like a decoder
/// whose `close()` cancels the stream it reads.
pub const ClosableStreamRead = struct {
    _reader: ?ByteReader,
    _cancel: ByteReader,

    pub fn init(stream: ByteReader) ClosableStreamRead {
        return .{ ._reader = stream, ._cancel = stream.share() };
    }

    pub fn deinit(self: *ClosableStreamRead) void {
        if (self._reader) |r| r.deinit();
        self._cancel.deinit();
    }

    /// Reads to the end; resolves with the number of chunks.
    pub fn readToEnd(self: *ClosableStreamRead, env: Env, alloc: Allocator) !napi.Async(napi.Outcome(u32)) {
        const reader = self._reader orelse return env.throw(.@"error", "readToEnd was already called", .{});
        self._reader = null;
        const count = try alloc.create(u32);
        count.* = 0;
        return .spawn(readToEndWork, .{ reader, count });
    }

    /// Cancels on the JS thread (`cancelNow`), throwing at once what it
    /// throws; resolves with `null` or the message of the rejection.
    pub fn close(self: *ClosableStreamRead, env: Env, reason: ?[]const u8) !napi.Async(CancelMessage) {
        return .spawn(awaitCancel, .{try self._cancel.cancelNow(env, reason)});
    }

    /// The same with the queued `cancel`.
    pub fn closeQueued(self: *ClosableStreamRead, reason: ?[]const u8) !napi.Async(CancelMessage) {
        return .spawn(awaitCancel, .{try self._cancel.cancel(reason)});
    }

    /// Cancels through a handle of its own as this env is torn down (see
    /// `closeQueuedAtEnvTeardownHook`).
    pub fn closeQueuedAtEnvTeardown(self: *ClosableStreamRead, env: Env) !void {
        const handle = try napi.allocator.create(ByteReader);
        handle.* = self._cancel.share();
        try env.addCleanupHook(handle, closeQueuedAtEnvTeardownHook);
    }

    /// Keeps a handle in a global, for `cancelStashedOnJsThread`.
    pub fn stashCancelHandle(self: *ClosableStreamRead) void {
        putStash(self._cancel.share());
    }
};

/// `cancelNow` with this env on the stashed handle: the error message, or
/// `null` if it was accepted.
pub fn cancelStashedOnJsThread(env: Env) !?Value {
    const handle = takeStash() orelse return env.throw(.@"error", "no cancel handle stashed", .{});
    const mine = handle.share();
    putStash(handle);
    defer mine.deinit();
    const cancel = mine.cancelNow(env, null) catch |err| {
        if (err != error.PendingException) return err;
        const thrown = env.takeException() orelse return null;
        return try (Value{ .env = env, .raw = thrown }).get("message");
    };
    cancel.deinit();
    return null;
}

/// Drops the stashed handle.
pub fn dropStashedCancelHandle() void {
    putStash(null);
}

/// Makes a queued `cancel` from an env cleanup hook, as the env is torn
/// down, and keeps it for `queuedCancelAtTeardownOutcome`.
fn closeQueuedAtEnvTeardownHook(handle: *ByteReader) void {
    const kept: QueuedCancel = if (handle.cancel(null)) |p| .{ .pending = p } else |_| .dropped;
    handle.deinit();
    napi.allocator.destroy(handle);
    while (stash_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    defer stash_lock.store(false, .release);
    queued_at_teardown = kept;
}

const QueuedCancel = union(enum) { pending: ByteReader.Cancel, dropped };
var queued_at_teardown: ?QueuedCancel = null;

/// `null`, the message of the rejection, "still pending", or the message
/// for a cancel that never ran.
const TeardownOutcome = union(enum) {
    settled: CancelMessage,
    text: []const u8,

    pub const napi_ts = .{ .literal = "string | null" };

    pub fn toNapi(self: TeardownOutcome, env: Env) napi.Error!c.napi_value {
        return switch (self) {
            .settled => |m| m.toNapi(env),
            .text => |t| env.createString(t),
        };
    }
};

const dropped_text = "ReadableStream cancel was dropped before it settled";

fn waitQueued(alloc: Allocator, kept: QueuedCancel, ms: u32) TeardownOutcome {
    const pending = switch (kept) {
        .pending => |p| p,
        .dropped => return .{ .text = dropped_text },
    };
    const result = pending.timedWait(alloc, @as(u64, ms) * std.time.ns_per_ms) catch |err| switch (err) {
        error.Timeout => {
            pending.deinit();
            return .{ .text = "still pending" };
        },
        else => return .{ .text = dropped_text },
    };
    return .{ .settled = CancelMessage.of(result) };
}

/// Waits up to `ms` for the cancel kept by `closeQueuedAtEnvTeardown`.
pub fn queuedCancelAtTeardownOutcome(env: Env, ms: u32) !napi.Async(TeardownOutcome) {
    while (stash_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
    const kept = queued_at_teardown;
    queued_at_teardown = null;
    stash_lock.store(false, .release);
    return .spawn(waitQueued, .{ kept orelse return env.throw(.@"error", "no queued cancel kept", .{}), ms });
}

// --- strict.spec -------------------------------------------------------------------------------

/// napi-rs `#[napi(strict)] fn validate_optional(Option<String>, Option<bool>)`:
/// napi-zig validates every argument anyway.
pub fn validateOptional(input1: ?[]const u8, input2: ?bool) bool {
    return input1 != null or (input2 orelse false);
}

// --- creating a ReadableStream (napi.ReadableStream, 1.11) --------------------------------------
// napi-rs `ReadableStream::create_with_stream_bytes` / `new` /
// `with_stream_bytes_and_readable_stream_class` over a channel a thread
// fills. Here the producer is the stream's own iterator, run on the pool
// as the stream pulls.

const Hellos = struct {
    left: u32 = 100,

    pub fn next(self: *Hellos) ?napi.Bytes {
        if (self.left == 0) return null;
        self.left -= 1;
        return .{ .data = "hello" };
    }
};

/// 100 chunks of `hello`.
pub fn createReadableStream() napi.ReadableStream(Hellos) {
    return .{ .state = .{} };
}

/// The same, built with the `ReadableStream` class given (a polyfill).
pub fn createReadableStreamFromClass(readable_stream_class: napi.Typed(Value, "typeof ReadableStream")) napi.ReadableStream(Hellos) {
    return .{ .state = .{}, .class = readable_stream_class.value };
}

const ErroringBytes = struct {
    sent: bool = false,

    pub fn next(self: *ErroringBytes) !?napi.Bytes {
        if (self.sent) return error.boom;
        self.sent = true;
        return .{ .data = "partial" };
    }
};

/// One chunk, then an error.
pub fn createErroringReadableStream() napi.ReadableStream(ErroringBytes) {
    return .{ .state = .{} };
}

pub const NestedMetadata = struct {
    hello: []const u8 = "",
};

pub const StreamItem = struct {
    something: NestedMetadata = .{},
    name: []const u8 = "",
    size: i32,
};

const StreamItems = struct {
    size: i32 = 0,

    pub fn next(self: *StreamItems) ?StreamItem {
        if (self.size == 100) return null;
        defer self.size += 1;
        return .{ .size = self.size };
    }
};

/// 100 `StreamItem` objects, `size` 0 to 99.
pub fn createReadableStreamWithObject() napi.ReadableStream(StreamItems) {
    return .{ .state = .{} };
}

// --- namespaces (napi_namespace, 1.9) ---------------------------------------------------------
// napi-rs `#[napi] mod xxh3` / `#[napi(namespace = "a.b")]`.

fn byteSum(input: napi.Buffer) u64 {
    var h: u64 = 0;
    for (input.data) |b| h +%= b;
    return h;
}

pub fn xxh64_alias(input: napi.Buffer) napi.BigInt(u64) {
    return .{ .value = byteSum(input) };
}

pub const xxh3 = struct {
    pub const napi_namespace = true;
    pub const napi_members = .{ .xxh3_64 = .{ .name = "xxh3_64" } };

    pub const ALIGNMENT: u32 = 16;

    pub fn xxh3_64(input: napi.Buffer) napi.BigInt(u64) {
        return .{ .value = byteSum(input) };
    }

    /// xxh128 function
    pub fn xxh128(input: napi.Buffer) u128 {
        var h: u128 = 0;
        for (input.data) |b| h +%= b;
        return h;
    }

    /// Xxh3 class
    pub const Xxh3 = struct {
        _inner: u64,

        pub fn init() Xxh3 {
            return .{ ._inner = 0 };
        }

        /// update
        pub fn update(self: *Xxh3, input: napi.Buffer) void {
            self._inner +%= byteSum(input);
        }

        pub fn digest(self: *const Xxh3) napi.BigInt(u64) {
            return .{ .value = self._inner };
        }
    };

    pub const nested = struct {
        pub const napi_namespace = true;

        pub fn xxh3_nested_plus(a: u32, b: u32) u32 {
            return a + b;
        }
    };
};

pub const xxh2 = struct {
    pub const napi_namespace = true;

    pub fn xxh2_plus(a: u32, b: u32) u32 {
        return a + b;
    }

    pub fn xxh3_xxh64_alias(input: napi.Buffer) napi.BigInt(u64) {
        return .{ .value = byteSum(input) };
    }
};

/// `deep` is also the root of the `deep.*` namespaces, which are set on this function.
pub const deep = struct {
    pub const napi_namespace = deepRoot;

    fn deepRoot() []const u8 {
        return "root";
    }

    pub const left = struct {
        pub const napi_namespace = true;

        pub fn deep_left() []const u8 {
            return "left";
        }

        /// Uses `DeepRight` from another namespace.
        pub fn deep_left_to_right(v: u32) right.DeepRight {
            return .{ ._value = v };
        }

        pub const inner = struct {
            pub const napi_namespace = true;
            pub const DEEP_DEPTH: u32 = 3;
        };
    };

    pub const right = struct {
        pub const napi_namespace = true;

        pub const DeepRight = struct {
            _value: u32,

            pub fn init(v: u32) DeepRight {
                return .{ ._value = v };
            }

            pub fn value(self: *const DeepRight) u32 {
                return self._value;
            }

            pub fn describe() []const u8 {
                return "DeepRight";
            }
        };
    };
};

// --- classes and accessors defined at run time (napi.defineClass, 1.10) ----------------
// napi-rs `Env::define_class` and `Property::with_getter_closure` /
// `with_setter_closure`. A napi-zig run-time property binds one piece of
// data to its getter and setter (a Node-API property has one data
// pointer), so napi-rs's two captured `DropCounter`s live in one bound
// value that counts both when the env releases it.

fn rustClassConstructor(this: napi.This, value: i32) !void {
    try this.value.set("dynamicValue", value);
}

fn rustClassMethod(this: napi.This) !i32 {
    return (try this.value.get("dynamicValue")).as(i32, undefined);
}

pub fn defineClass(env: Env) !napi.Typed(Value, "typeof DynamicRustClass") {
    return .{ .value = try napi.defineClass(env, "DynamicRustClass", rustClassConstructor, &[_]napi.Property{
        .method("rustMethod", rustClassMethod, null),
    }) };
}

var closure_drops: std.atomic.Value(u32) = .init(0);

/// What napi-rs's getter and setter closures capture: a counter each.
const ClosureCounters = struct {
    getter_value: u32 = 42,
    setter_value: u32 = 0,

    pub fn deinit(self: *ClosureCounters) void {
        _ = self;
        _ = closure_drops.fetchAdd(2, .seq_cst);
    }
};

fn closureGet(counters: *const ClosureCounters) u32 {
    return counters.getter_value;
}

fn closureSet(counters: *const ClosureCounters, this: napi.This, value: u32) !void {
    try this.value.set("lastSet", value + counters.setter_value);
}

fn closureProperties(env: Env) ![1]napi.Property {
    const counters = try napi.bind(env, ClosureCounters{});
    return .{.accessor("value", closureGet, closureSet, counters)};
}

fn noConstructor() void {}

const closure_class_ts = "new () => { value: number; readonly lastSet?: number }";

pub fn defineClassWithClosures(env: Env) !napi.Typed(Value, closure_class_ts) {
    const properties = try closureProperties(env);
    return .{ .value = try napi.defineClass(env, "ClosureAccessorClass", noConstructor, &properties) };
}

pub fn defineClassTwiceWithClosures(env: Env) ![2]napi.Typed(Value, closure_class_ts) {
    const properties = try closureProperties(env);
    return .{
        .{ .value = try napi.defineClass(env, "ClosureAccessorClassA", noConstructor, &properties) },
        .{ .value = try napi.defineClass(env, "ClosureAccessorClassB", noConstructor, &properties) },
    };
}

pub fn definePropertiesTwiceWithClosures(env: Env) ![2]napi.Typed(Value, "{ value: number; readonly lastSet?: number }") {
    const properties = try closureProperties(env);
    const first = try newObject(env);
    try napi.defineProperties(first, &properties);
    const second = try newObject(env);
    try napi.defineProperties(second, &properties);
    return .{ .{ .value = first }, .{ .value = second } };
}

pub fn closureDropCount() u32 {
    return closure_drops.load(.seq_cst);
}

/// Accessors defined on the instance by its constructor.
pub const GetterSetterWithClosures = struct {
    pub fn init(env: Env, this: napi.This) !GetterSetterWithClosures {
        const age_symbol = try napi.Symbol.create(env, "age");
        try napi.defineProperties(this.value, &[_]napi.Property{
            .accessor("name", getClosureName, setClosureName, null),
            .accessor("age", getAge, null, null),
            .accessor(age_symbol, getAge, null, null),
        });
        try this.value.set("ageSymbol", age_symbol);
        return .{};
    }

    fn getClosureName(this: napi.This) !Value {
        return this.value.get("_name");
    }

    fn setClosureName(alloc: Allocator, this: napi.This, value: []const u8) !void {
        try this.value.set("_name", try std.fmt.allocPrint(alloc, "I'm {s}", .{value}));
    }

    fn getAge() f64 {
        return 0.3;
    }
};

/// napi-rs `#[napi(module_exports)]`: adds a value to the exports.
pub fn napi_init(env: Env, exports: Value) !void {
    try exports.set("NAPI_RS_SYMBOL", try napi.Symbol.forKey(env, "NAPI_RS_SYMBOL"));
}

// --- type tags (type-tag.spec) ------------------------------------------------------------
// napi-zig tags every instance with its class and checks the tag for
// receivers and arguments; only the error text is napi-rs's here.

pub const TypeTagA = struct {
    value: i32,

    pub fn init(value: i32) TypeTagA {
        return .{ .value = value };
    }

    pub fn fromValue(value: i32) TypeTagA {
        return .{ .value = value };
    }

    pub fn getValue(self: *const TypeTagA) i32 {
        return self.value;
    }

    pub fn addOther(self: *const TypeTagA, alloc: Allocator, other: napi.Typed(Value, "TypeTagB")) !i32 {
        return self.value + (try tagged(TypeTagB, "TypeTagB", alloc, other.value)).value;
    }

    pub fn bumpOther(self: *const TypeTagA, alloc: Allocator, other: napi.Typed(Value, "TypeTagB")) !i32 {
        const b = try tagged(TypeTagB, "TypeTagB", alloc, other.value);
        b.value += 1;
        return self.value + b.value;
    }
};

pub const TypeTagB = struct {
    value: i32,

    pub fn init(value: i32) TypeTagB {
        return .{ .value = value };
    }

    pub fn getValue(self: *const TypeTagB) i32 {
        return self.value;
    }
};

pub fn makeTypeTagA(value: i32) TypeTagA {
    return .{ .value = value };
}

/// The instance of `T` in `value`, or napi-rs's error.
fn tagged(comptime T: type, comptime name: []const u8, alloc: Allocator, value: Value) !*T {
    return value.as(*T, alloc) catch |err| {
        if (err != error.PendingException) return err;
        _ = value.env.takeException();
        return throwCode(value.env, "InvalidArg", "Value is not an instance of class " ++ name);
    };
}

// --- typed-array-input-gc.spec ---------------------------------------------------------

/// napi-rs `Either<Uint16Array, Float64Array>`: the first variant that
/// converts (a failed attempt keeps nothing alive).
pub fn eitherUint16OrFloat64Array(alloc: Allocator, input: napi.Typed(Value, "Uint16Array | Float64Array")) ![]const u8 {
    if (input.value.as(napi.TypedArray(u16), alloc)) |array| {
        return debugList(alloc, "Uint16Array", array.data);
    } else |err| {
        if (err != error.PendingException) return err;
        _ = input.value.env.takeException();
    }
    const array = try input.value.as(napi.TypedArray(f64), alloc);
    return debugList(alloc, "Float64Array", array.data);
}

/// Rust's `{:?}` of a slice: `Name [1, 2.5]`.
fn debugList(alloc: Allocator, name: []const u8, items: anytype) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    try out.writer.print("{s} [", .{name});
    for (items, 0..) |item, i| try out.writer.print("{s}{d}", .{ if (i == 0) "" else ", ", item });
    try out.writer.writeAll("]");
    return out.written();
}

// --- generator classes (napi_iterator, 1.12) -------------------------------------
//
// napi-rs's `#[napi(iterator)]` / `#[napi(async_iterator)]` classes. Their
// argument and yield conversion errors carry napi-rs's codes and texts
// (with explicit lengths: some contain NUL bytes), done by hand with types
// that have `fromNapi` / `toNapi` hooks.

/// Throws an `Error` with `code` and a message of any bytes.
fn throwExact(env: Env, code: []const u8, message: []const u8) error{PendingException} {
    var err: c.napi_value = null;
    const code_value = env.createString(code) catch return error.PendingException;
    const message_value = env.createString(message) catch return error.PendingException;
    if (c.napi_create_error(env.raw, code_value, message_value, &err) != .ok) return error.PendingException;
    return env.throwValue(err);
}

/// napi-rs's name for a value's type in conversion errors.
fn napiRsTypeName(env: Env, raw: c.napi_value) []const u8 {
    return switch (env.typeOf(raw) catch return "Unknown") {
        .undefined => "Undefined",
        .null => "Null",
        .boolean => "Boolean",
        .number => "Number",
        .string => "String",
        .symbol => "Symbol",
        .object => "Object",
        .function => "Function",
        .external => "External",
        .bigint => "BigInt",
        else => "Unknown",
    };
}

/// napi-rs's `Option<i32>` generator argument.
const I32Arg = struct {
    value: ?i32,

    pub const napi_ts = .{ .literal = "number" };

    pub fn fromNapi(env: Env, raw: c.napi_value, _: Allocator) !I32Arg {
        switch (try env.typeOf(raw)) {
            .undefined, .null => return .{ .value = null },
            .number => {
                var n: i32 = 0;
                try env.check(c.napi_get_value_int32(env.raw, raw, &n));
                return .{ .value = n };
            },
            else => {
                var buffer: [96]u8 = undefined;
                const message = std.fmt.bufPrint(&buffer, "Failed to convert napi value {s} into rust type `i32`", .{napiRsTypeName(env, raw)}) catch unreachable;
                return throwExact(env, "NumberExpected", message);
            },
        }
    }
};

/// One step of napi-rs's example Fibonacci generators: `next(n)` restarts
/// the sequence at `n`.
fn fibStep(current: *u32, following: *u32, value: I32Arg) u32 {
    if (value.value) |n| {
        current.* = @bitCast(n);
        following.* = @as(u32, @bitCast(n)) +% 1;
    } else {
        const next_value = following.*;
        following.* = current.* +% next_value;
        current.* = next_value;
    }
    return current.*;
}

pub const Fib = struct {
    _current: u32 = 0,
    _next: u32 = 1,

    pub const napi_iterator = .sync;

    pub fn init() Fib {
        return .{};
    }

    pub fn next(self: *Fib, value: I32Arg) ?u32 {
        return fibStep(&self._current, &self._next, value);
    }
};

pub const Fib2 = struct {
    _current: u32,
    _next: u32,

    pub const napi_iterator = .sync;
    pub const napi_constructor = false;

    pub fn create(seed: u32) Fib2 {
        return .{ ._current = seed, ._next = seed + 1 };
    }

    pub fn next(self: *Fib2, value: I32Arg) ?u32 {
        return fibStep(&self._current, &self._next, value);
    }
};

pub const Fib3 = struct {
    current: u32,
    next_num: u32,

    pub const napi_iterator = .sync;

    pub fn init(current: u32, next_num: u32) Fib3 {
        return .{ .current = current, .next_num = next_num };
    }

    pub fn next(self: *Fib3, value: I32Arg) ?u32 {
        return fibStep(&self.current, &self.next_num, value);
    }
};

const FibNumber = struct { number: u32 };

pub const Fib4 = struct {
    current: u32,
    next_item: u32,

    pub const napi_iterator = .sync;

    pub fn init(current: u32, next_item: u32) Fib4 {
        return .{ .current = current, .next_item = next_item };
    }

    pub fn next(self: *Fib4, value: I32Arg) ?FibNumber {
        return .{ .number = fibStep(&self.current, &self.next_item, value) };
    }

    pub fn toJSON(self: *const Fib4) [2]u32 {
        return .{ self.current, self.next_item };
    }
};

pub const AsyncFib = struct {
    _current: u32 = 0,
    _next: u32 = 1,

    pub const napi_iterator = .async;

    pub fn init() AsyncFib {
        return .{};
    }

    pub fn next(self: *AsyncFib, value: I32Arg) ?u32 {
        return fibStep(&self._current, &self._next, value);
    }
};

/// How many `DelayedCounter` sleeps are pending at once (shared by the
/// probe and the counters made with it).
const SleepCounts = struct {
    in_flight: std.atomic.Value(u32) = .init(0),
    max_in_flight: std.atomic.Value(u32) = .init(0),
    refs: std.atomic.Value(u32) = .init(1),

    fn retain(self: *SleepCounts) *SleepCounts {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    fn release(self: *SleepCounts) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) napi.allocator.destroy(self);
    }

    fn enter(self: *SleepCounts) void {
        const now = self.in_flight.fetchAdd(1, .seq_cst) + 1;
        _ = self.max_in_flight.fetchMax(now, .seq_cst);
    }

    fn exit(self: *SleepCounts) void {
        _ = self.in_flight.fetchSub(1, .seq_cst);
    }
};

/// Counts how many `DelayedCounter` sleeps are pending at the same time.
pub const SleepOverlapProbe = struct {
    _counts: *SleepCounts,

    pub const napi_accessors = .{ .max_in_flight = .{ .get = getMaxInFlight } };

    pub fn init() !SleepOverlapProbe {
        const counts = try napi.allocator.create(SleepCounts);
        counts.* = .{};
        return .{ ._counts = counts };
    }

    pub fn deinit(self: *SleepOverlapProbe) void {
        self._counts.release();
    }

    fn getMaxInFlight(self: *const SleepOverlapProbe) u32 {
        return self._counts.max_in_flight.load(.seq_cst);
    }
};

/// napi-rs's `String` generator argument (`Option<String>`).
const StringArg = struct {
    value: ?[]const u8,

    pub const napi_ts = .{ .literal = "string" };

    pub fn fromNapi(env: Env, raw: c.napi_value, arena: Allocator) !StringArg {
        switch (try env.typeOf(raw)) {
            .undefined, .null => return .{ .value = null },
            .string => return .{ .value = try napi.fromJs([]const u8, env, raw, arena) },
            else => {
                const shown = try coerceToString(arena, .{ .env = env, .raw = raw });
                const message = try std.fmt.allocPrint(arena, "Failed to convert JavaScript value `{s} {s} ` into rust type `String`", .{ napiRsTypeName(env, raw), shown });
                return throwExact(env, "StringExpected", message);
            },
        }
    }
};

/// Counts from 0 to `max - 1`, sleeping `delay_ms` before each value (on
/// the thread pool).
pub const DelayedCounter = struct {
    _current: u32 = 0,
    _max: u32,
    _delay_ms: u32,
    _probe: ?*SleepCounts = null,

    pub const napi_iterator = .async;

    pub fn init(max: u32, delay_ms: u32) DelayedCounter {
        return .{ ._max = max, ._delay_ms = delay_ms };
    }

    /// Like the constructor, but every sleep is counted by `probe`.
    pub fn withProbe(max: u32, delay_ms: u32, probe: *SleepOverlapProbe) DelayedCounter {
        return .{ ._max = max, ._delay_ms = delay_ms, ._probe = probe._counts.retain() };
    }

    pub fn deinit(self: *DelayedCounter) void {
        if (self._probe) |probe| probe.release();
    }

    pub fn next(self: *DelayedCounter) ?u32 {
        const current = self._current;
        self._current += 1;
        if (self._probe) |probe| probe.enter();
        sleepMs(self._delay_ms);
        if (self._probe) |probe| probe.exit();
        return if (current >= self._max) null else current;
    }

    pub fn ret(_: *DelayedCounter, _: StringArg) void {}
};

pub const AsyncDataSource = struct {
    _data: [][]u8,
    _index: usize = 0,
    _delay_ms: u32,

    pub const napi_iterator = .async;
    pub const napi_constructor = false;

    /// Yields each item with a simulated I/O delay.
    pub fn fromData(data: []const []const u8, delay_ms: u32) !AsyncDataSource {
        const copy = try napi.allocator.alloc([]u8, data.len);
        for (copy, data, 0..) |*slot, item, i| {
            slot.* = napi.allocator.dupe(u8, item) catch |err| {
                for (copy[0..i]) |done| napi.allocator.free(done);
                napi.allocator.free(copy);
                return err;
            };
        }
        return .{ ._data = copy, ._delay_ms = delay_ms };
    }

    pub fn deinit(self: *AsyncDataSource) void {
        for (self._data) |item| napi.allocator.free(item);
        napi.allocator.free(self._data);
    }

    pub fn next(self: *AsyncDataSource, alloc: Allocator) !?[]const u8 {
        const item = if (self._index < self._data.len) try alloc.dupe(u8, self._data[self._index]) else null;
        self._index += 1;
        sleepMs(self._delay_ms);
        return item;
    }
};

/// napi-rs's `FallibleGeneratorArg`: a string whose conversion fails for
/// some values, with napi-rs's codes and texts.
const FallibleArg = struct {
    mode: ?[]const u8,

    pub const napi_ts = .{ .literal = "string" };

    pub fn fromNapi(env: Env, raw: c.napi_value, arena: Allocator) !FallibleArg {
        const mode = (try StringArg.fromNapi(env, raw, arena)).value orelse return .{ .mode = null };
        if (std.mem.eql(u8, mode, "empty")) return throwExact(env, "InvalidArg", "");
        if (std.mem.eql(u8, mode, "nul")) return throwExact(env, "InvalidArg", "before\x00after");
        if (std.mem.eql(u8, mode, "reason")) return throwExact(env, "InvalidArg", "exact-error-reason");
        return .{ .mode = mode };
    }

    fn is(self: FallibleArg, mode: []const u8) bool {
        return if (self.mode) |m| std.mem.eql(u8, m, mode) else false;
    }
};

/// napi-rs's `FallibleGeneratorYield`: a number, or a conversion error.
const FallibleYield = union(enum) {
    ok: u32,
    empty_err,
    nul_err,

    pub const napi_ts = .{ .literal = "number" };

    pub fn toNapi(self: FallibleYield, env: Env) !c.napi_value {
        return switch (self) {
            .ok => |n| napi.toJs(env, n),
            .empty_err => throwExact(env, "GenericFailure", ""),
            .nul_err => throwExact(env, "GenericFailure", "yield\x00error"),
        };
    }
};

pub const FailingGenerator = struct {
    _next_calls: u32 = 0,
    _return_calls: u32 = 0,

    pub const napi_iterator = .sync;
    pub const napi_accessors = .{
        .next_calls = .{ .get = getNextCalls },
        .return_calls = .{ .get = getReturnCalls },
    };

    pub fn init() FailingGenerator {
        return .{};
    }

    fn getNextCalls(self: *const FailingGenerator) u32 {
        return self._next_calls;
    }

    fn getReturnCalls(self: *const FailingGenerator) u32 {
        return self._return_calls;
    }

    pub fn next(self: *FailingGenerator, value: FallibleArg) ?FallibleYield {
        self._next_calls += 1;
        if (value.is("yield-empty")) return .empty_err;
        if (value.is("yield-nul")) return .nul_err;
        return .{ .ok = self._next_calls };
    }

    pub fn ret(self: *FailingGenerator, _: FallibleArg) void {
        self._return_calls += 1;
    }

    /// napi-rs's `catch`: some strings yield, "pending" throws an error of
    /// its own, anything else is thrown back.
    pub fn throw(_: *FailingGenerator, env: Env, alloc: Allocator, value: Value) !?FallibleYield {
        if (coerceToString(alloc, value)) |mode| {
            if (std.mem.eql(u8, mode, "yield-nul")) return .nul_err;
            if (std.mem.eql(u8, mode, "yield-empty")) return .empty_err;
            if (std.mem.eql(u8, mode, "pending")) return throwCode(env, "PendingCatchCode", "pending-catch-error");
        } else |_| _ = env.takeException();
        return env.throwValue(value.raw);
    }
};

pub const FailingAsyncGenerator = struct {
    _next_calls: std.atomic.Value(u32) = .init(0),
    _return_calls: std.atomic.Value(u32) = .init(0),

    pub const napi_iterator = .async;
    pub const napi_accessors = .{
        .next_calls = .{ .get = getNextCalls },
        .return_calls = .{ .get = getReturnCalls },
    };

    pub fn init() FailingAsyncGenerator {
        return .{};
    }

    fn getNextCalls(self: *const FailingAsyncGenerator) u32 {
        return self._next_calls.load(.monotonic);
    }

    fn getReturnCalls(self: *const FailingAsyncGenerator) u32 {
        return self._return_calls.load(.monotonic);
    }

    pub fn next(self: *FailingAsyncGenerator, _: FallibleArg) ?u32 {
        return self._next_calls.fetchAdd(1, .monotonic) + 1;
    }

    pub fn ret(self: *FailingAsyncGenerator, _: FallibleArg) void {
        _ = self._return_calls.fetchAdd(1, .monotonic);
    }
};

/// napi-rs's reproduction of its issue #3119 (an async generator under GC).
pub const CounterRepro = struct {
    _current: u32 = 0,
    _max: u32,

    pub const napi_iterator = .async;
    pub const napi_members = .{ .iterate = .{ .symbol = .async_iterator } };

    pub fn init(max: u32) CounterRepro {
        return .{ ._max = max };
    }

    pub fn next(self: *CounterRepro) ?u32 {
        const current = self._current;
        self._current += 1;
        return if (current >= self._max) null else current;
    }

    /// napi-rs's `[Symbol.asyncIterator]()` returns an object of its own
    /// with enumerable `next` / `return` / `throw` (the instance's, bound to
    /// it); napi-zig's returns the instance, so this one is by hand.
    pub fn iterate(_: *CounterRepro, this: napi.This) !Value {
        const env = this.value.env;
        const iterator = try newObject(env);
        inline for (.{ "next", "return", "throw" }) |name| {
            const method = try this.value.get(name);
            try iterator.set(name, try (try method.get("bind")).call(method, .{this.value}));
        }
        const self_fn = try (try global(env, "Function")).call(null, .{@as([]const u8, "return this")});
        var symbol: c.napi_value = null;
        try env.check(c.napi_get_named_property(env.raw, (try global(env, "Symbol")).raw, "asyncIterator", &symbol));
        try env.check(c.napi_set_property(env.raw, iterator.raw, symbol, self_fn.raw));
        return iterator;
    }
};

// --- references between instances (napi-rs Reference / WeakReference) -----------

/// The rules a style sheet and its rule lists share.
const OwnedStyleSheet = struct {
    rules: [][]u8,
    refs: u32 = 1,

    fn create(rules: []const []const u8) !*OwnedStyleSheet {
        const copy = try napi.allocator.alloc([]u8, rules.len);
        var done: usize = 0;
        errdefer {
            for (copy[0..done]) |rule| napi.allocator.free(rule);
            napi.allocator.free(copy);
        }
        for (copy, rules) |*slot, rule| {
            slot.* = try napi.allocator.dupe(u8, rule);
            done += 1;
        }
        const owned = try napi.allocator.create(OwnedStyleSheet);
        owned.* = .{ .rules = copy };
        return owned;
    }

    fn retain(self: *OwnedStyleSheet) *OwnedStyleSheet {
        self.refs += 1;
        return self;
    }

    fn release(self: *OwnedStyleSheet) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        for (self.rules) |rule| napi.allocator.free(rule);
        napi.allocator.free(self.rules);
        napi.allocator.destroy(self);
    }
};

/// A style sheet's rules, with a weak link back to the sheet
/// (`napi.WeakRef`): napi-rs's `WeakReference<CSSStyleSheet>`.
pub const CSSRuleList = struct {
    _owned: *OwnedStyleSheet,
    _parent: napi.WeakRef,

    pub const napi_constructor = false;
    pub const napi_accessors = .{
        .parent_style_sheet = .{ .get = getParentStyleSheet },
        .name = .{ .get = getName },
    };

    pub fn deinit(self: *CSSRuleList, env: Env) void {
        self._parent.deinit(env);
        self._owned.release();
    }

    pub fn getRules(self: *const CSSRuleList) []const []const u8 {
        return @ptrCast(self._owned.rules);
    }

    fn getParentStyleSheet(self: *const CSSRuleList, env: Env) !Value {
        return try self._parent.deref(env) orelse .{ .env = env, .raw = try env.getUndefined() };
    }

    fn getName(self: *const CSSRuleList, env: Env, alloc: Allocator) !?[]const u8 {
        const parent = try self._parent.deref(env) orelse return null;
        return (try parent.as(*CSSStyleSheet, alloc)).name;
    }
};

/// Creates its rule list on first use and keeps it (a strong reference,
/// napi-rs's `Reference<CSSRuleList>`), so `sheet.rules === sheet.rules`.
pub const CSSStyleSheet = struct {
    name: []u8,
    _owned: *OwnedStyleSheet,
    _rules: ?napi.Ref = null,

    pub const napi_accessors = .{ .rules = .{ .get = getRules } };

    pub fn init(name: []const u8, rules: []const []const u8) !CSSStyleSheet {
        const owned = try OwnedStyleSheet.create(rules);
        errdefer owned.release();
        return .{ .name = try napi.allocator.dupe(u8, name), ._owned = owned };
    }

    pub fn deinit(self: *CSSStyleSheet, env: Env) void {
        if (self._rules) |rules| rules.deinit(env);
        self._owned.release();
        napi.allocator.free(self.name);
    }

    fn getRules(self: *CSSStyleSheet, this: napi.This) !Value {
        const env = this.value.env;
        if (self._rules) |rules| return rules.get(env);
        const parent = try napi.WeakRef.init(this.value);
        errdefer parent.deinit(env);
        const list: Value = .{ .env = env, .raw = try napi.toJs(env, CSSRuleList{ ._owned = self._owned.retain(), ._parent = parent }) };
        self._rules = try list.ref();
        return list;
    }

    pub fn anotherCssStyleSheet(self: *CSSStyleSheet, env: Env) !AnotherCSSStyleSheet {
        const rules = self._rules orelse return throwCode(env, "GenericFailure", "the rules have not been created yet");
        return .{ ._owned = self._owned.retain(), ._rules = try (try rules.get(env)).ref() };
    }
};

pub const AnotherCSSStyleSheet = struct {
    _owned: *OwnedStyleSheet,
    _rules: napi.Ref,

    pub const napi_constructor = false;
    pub const napi_accessors = .{ .rules = .{ .get = getRules } };

    pub fn deinit(self: *AnotherCSSStyleSheet, env: Env) void {
        self._rules.deinit(env);
        self._owned.release();
    }

    fn getRules(self: *const AnotherCSSStyleSheet, env: Env) !Value {
        return self._rules.get(env);
    }
};

/// napi-rs exports these classes under both spellings.
pub const CssStyleSheet = CSSStyleSheet;
pub const CssRuleList = CSSRuleList;
pub const AnotherCssStyleSheet = AnotherCSSStyleSheet;

/// Throws `new ErrorClass("Error message in Rust")` with napi-rs's `name`
/// and a `nativeStackTrace`.
pub fn extendsJavascriptError(env: Env, error_class: napi.Typed(Value, "new (message: string) => Error")) !void {
    const instance = try construct(error_class.value, .{@as([]const u8, "Error message in Rust")});
    try instance.set("name", @as([]const u8, "RustError"));
    try instance.set("nativeStackTrace", @as([]const u8, "    at extendsJavascriptError (napi-rs-compat.node)"));
    return env.throwValue(instance.raw);
}

// --- fetch (async-exit.spec) -------------------------------------------------------

/// What `fetch` read: the status line's code, the headers and the body.
const FetchedResponse = struct {
    raw: []const u8,
    status: u16,
    header_end: usize,

    /// `new Response(body, { status, headers })`, made on the JS thread when
    /// the task settles.
    pub fn toNapi(self: FetchedResponse, env: Env) !c.napi_value {
        const headers = try construct(try global(env, "Headers"), .{});
        const append = try headers.get("append");
        var lines = std.mem.splitSequence(u8, self.raw[0..self.header_end], "\r\n");
        _ = lines.next(); // the status line
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            _ = try append.call(headers, .{ std.mem.trim(u8, line[0..colon], " "), std.mem.trim(u8, line[colon + 1 ..], " ") });
        }
        const init = try newObject(env);
        try init.set("status", self.status);
        try init.set("headers", headers);
        const body = self.raw[@min(self.header_end + 4, self.raw.len)..];
        return (try construct(try global(env, "Response"), .{ body, init })).raw;
    }
};

/// A minimal `fetch`: an HTTP/1.0 GET of a plain `http://<ipv4>:<port>/...`
/// URL on the thread pool (napi-rs's example fetches with its HTTP client).
/// Only what napi-rs's async-exit test needs.
pub fn fetch(url: []const u8, options: ?Value) napi.Async(FetchedResponse) {
    _ = options;
    return .spawn(fetchWork, .{url});
}

fn fetchWork(alloc: Allocator, url: []const u8) !FetchedResponse {
    const rest = if (std.mem.startsWith(u8, url, "http://")) url["http://".len..] else return error.UnsupportedUrl;
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    const authority = rest[0..slash];
    const path = if (slash == rest.len) "/" else rest[slash..];
    const colon = std.mem.lastIndexOfScalar(u8, authority, ':') orelse return error.UnsupportedUrl;
    const port = try std.fmt.parseInt(u16, authority[colon + 1 ..], 10);
    const address = try std.Io.net.IpAddress.parse(authority[0..colon], port);

    const stream = try address.connect(io, .{ .mode = .stream });
    defer stream.close(io);
    var write_buffer: [512]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    try writer.interface.print("GET {s} HTTP/1.0\r\nHost: {s}\r\nAccept: application/json\r\nConnection: close\r\n\r\n", .{ path, authority });
    try writer.interface.flush();

    var read_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    const raw = try reader.interface.allocRemaining(alloc, .limited(1 << 20));
    const header_end = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return error.BadResponse;
    var status_line = std.mem.tokenizeScalar(u8, raw[0 .. std.mem.indexOf(u8, raw, "\r\n") orelse header_end], ' ');
    _ = status_line.next();
    const status = try std.fmt.parseInt(u16, status_line.next() orelse return error.BadResponse, 10);
    return .{ .raw = raw, .status = status, .header_end = header_end };
}
