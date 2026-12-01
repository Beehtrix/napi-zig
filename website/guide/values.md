# External, Captured, WeakRef, Symbol

Four wrapper types cover the parts of the JS value model that are not plain
data. Examples come from
[`examples/basic`](https://github.com/hunghg255/napi-zig/blob/main/examples/basic/src/lib.zig)
and `examples/async`.

## `napi.External(T)`: opaque native handles

`napi.External(T)` gives JS an opaque handle - no properties, no prototype -
to a `T` on the heap. JS can only pass it back. The handle is type-tagged
with `T`, so an external of another type (or from another addon) is
rejected with a `TypeError` before its pointer is read, and `T.deinit` runs
when the handle is garbage collected.

```zig
/// Reads a string one character at a time; JS only holds a handle to it.
const Cursor = struct {
    text: []u8,
    pos: usize = 0,

    pub fn deinit(self: *Cursor) void {
        napi.allocator.free(self.text);
    }
};

/// A cursor at the start of `text`.
pub fn cursorOpen(text: []const u8) !napi.External(Cursor) {
    const copy = try napi.allocator.dupe(u8, text);
    errdefer napi.allocator.free(copy);
    return napi.External(Cursor).create(.{ .text = copy });
}

/// The next byte as a one-character string, or null at the end.
pub fn cursorNext(cursor: napi.External(Cursor)) ?[]const u8 {
    const c = cursor.ptr;
    if (c.pos == c.text.len) return null;
    c.pos += 1;
    return c.text[c.pos - 1 .. c.pos];
}
```

```ts
/** An opaque native value (napi.External), branded with its type. */
export interface ExternalObject<T extends string> {
  readonly [napiExternal]: T
}
export declare function cursorOpen(text: string): ExternalObject<'Cursor'>
export declare function cursorNext(cursor: ExternalObject<'Cursor'>): string | null
```

```js
const cursor = addon.cursorOpen('ab')
addon.cursorNext(cursor)            // 'a'
addon.cursorNext(cursor)            // 'b'
addon.cursorNext(cursor)            // null
addon.cursorNext(addon.tallyNew())  // TypeError: expected an External(Cursor)
```

The tag also carries the addon (from 1.13, a hash of the name given to
`addAddon`), so another napi-zig addon's `ExternalObject<'Cursor'>` is
refused too, even though its type has the same name. Two addons built from
the same source under different names refuse each other's handles.

Use an External when JS should hold native state but never look inside it;
use a [class](/guide/classes) when JS should call methods on it.
`External(T).init(value)` makes one without a heap allocation of your own;
a value made but never handed to JS is released with `deinit(env)`.

## `napi.Captured`: any JS value, across threads

`napi.Captured` holds any JS value - object, function, primitive,
exception - by reference. Unlike `napi.Value` it may outlive the call and
travel to other threads; handed back to JS (returned, passed to a JS
function, rethrown) it is the very same value.

```zig
const Echo = napi.ThreadsafeFunction(fn (napi.Captured) void);

fn echoThread(value: napi.Captured, echo: Echo) void {
    defer echo.release();
    echo.call(.{value}) catch value.deinit();
}

/// Hands `value` - any JS value - to another thread and back to `echo`.
pub fn echoLater(value: napi.Captured, echo: Echo) !void {
    errdefer echo.release();
    errdefer value.deinit();
    try napi.spawnDetached(echoThread, .{ value, echo });
}
```

API: `capture(env, value)`, `takePending(env)` (capture the pending
exception), `value(env)` (on the JS thread), `rethrow(env)`, `deinit()` (any
thread) and `deinitOnJsThread(env)`. A `Captured` must be handed to JS or
released; otherwise the value is held until the env shuts down. It is what
`napi.Outcome(T).threw` carries, so exceptions cross threads unchanged
([details](/guide/threads#waiting-for-the-result)).

A `Captured` belongs to the env (thread) it was captured in. Released
after that env is gone - a worker that exited while a native thread still
held its value - `deinit()` only frees napi-zig's memory, since the value
went with the env (from the next release; before, it reached memory the
host had freed, #35). Handed back to JS in another env, it throws an
`Error` rather than use a reference that means nothing there.

## `napi.WeakRef`

A `napi.WeakRef` parameter accepts an object or function *without* keeping
it alive. `deref(env)` returns the value, or `null` once it has been
collected; release it with `deinit(env)`.

```zig
var observed: ?napi.WeakRef = null;

/// Remembers `target` without keeping it alive.
pub fn observe(env: napi.Env, target: napi.WeakRef) void {
    if (observed) |previous| previous.deinit(env);
    observed = target;
}

/// The observed object's `name`, or null once it has been collected.
pub fn observedName(env: napi.Env, alloc: std.mem.Allocator) !?[]const u8 {
    const weak = observed orelse return null;
    const target = try weak.deref(env) orelse return null;
    return try (try target.get("name")).as([]const u8, alloc);
}
```

```js
addon.observe({ name: 'x' })
addon.observedName() // 'x' - until the object is collected, then null
```

The strong counterpart for class instances is `napi.Reference(T)`; for any
value, `napi.Value.ref` gives a `napi.Ref`.

## `napi.Symbol`

`napi.Symbol` is a JS `symbol`: create one, look one up in the registry, or
use a well-known symbol as a property key.

```zig
/// A fresh, unique symbol.
pub fn makeSymbol(env: napi.Env, description: ?[]const u8) !napi.Symbol {
    return napi.Symbol.create(env, description);
}

/// `Symbol.for(key)`: the same symbol for the same key, everywhere.
pub fn registeredSymbol(env: napi.Env, key: []const u8) !napi.Symbol {
    return napi.Symbol.forKey(env, key);
}

/// Reads and writes a property whose key is a symbol.
pub fn bumpSymbolCounter(object: napi.Value, key: napi.Symbol) !i32 {
    const current: i32 = if (try object.hasProperty(key)) try (try object.getProperty(key)).as(i32, undefined) else 0;
    try object.setProperty(key, current + 1);
    return current + 1;
}

/// Uses a well-known symbol: is the value iterable?
pub fn isIterable(env: napi.Env, value: napi.Value) !bool {
    const t = try value.typeOf();
    if (t != .object and t != .string and t != .function) return false;
    const key = try napi.Symbol.wellKnown(env, .iterator);
    return try (try value.getProperty(key)).typeOf() == .function;
}
```

```js
addon.registeredSymbol('k') === Symbol.for('k') // true
addon.isIterable([])                             // true
```

`getProperty` / `setProperty` / `hasProperty` take a key of any convertible
type. To key a *class member* by a symbol, use
[`napi_members`](/guide/classes#per-member-options-napi-members).
