# Errors

Errors are values in Zig, and napi-zig keeps them that way: a function that
returns an error union throws in JS.

## Zig errors become JS errors

```zig
pub fn divide(a: f64, b: f64) !f64 {
    if (b == 0) return error.DivisionByZero;
    return a / b;
}
```

```js
try {
  addon.divide(1, 0)
} catch (err) {
  err instanceof Error // true
  err.message          // 'DivisionByZero'
  err.code             // 'DivisionByZero'
}
```

`E!T` appears as plain `T` in the `.d.ts`. The error name is both the
`message` and the `code`, so JS code can branch on `err.code` without
parsing text.

## Custom messages and error classes

To choose the message and the error class, take a `napi.Env` and return
`env.throw(kind, format, args)`. It throws, and returns
`error.PendingException`, which tells napi-zig an exception is already
pending - so it composes with `try` and `return`:

```zig
pub fn checkedSqrt(env: napi.Env, value: f64) !f64 {
    if (value < 0) return env.throw(.range_error, "cannot take the square root of {d}", .{value});
    return @sqrt(value);
}
```

```js
addon.checkedSqrt(-1) // RangeError: cannot take the square root of -1
```

`napi.ErrorKind` is `.@"error"`, `.type_error` or `.range_error`. `napi.Env`
also has `throwValue` (throw any JS value), `throwZigError`,
`createZigError`, `isExceptionPending` and `takeException`.

## Conversion errors

Arguments that do not convert never reach your function. napi-zig throws a
`TypeError` or `RangeError` naming the problem:

| Call | Error |
| --- | --- |
| `sum('1', 2)` for `i32` | `TypeError: expected number, got string` |
| `sum(1.5, 2)` | `TypeError: expected an integer` |
| `sum(2 ** 31, 0)` | `RangeError: 2147483648 does not fit in i32` |
| `addU64(2 ** 53, 1)` for `u64` | `RangeError: 9007199254740992 is not a safe integer; pass a bigint instead` |
| `dot([1, 2], ...)` for `[3]f64` | `TypeError: expected an array of length 3, got length 2` |
| `nextColor('pink')` for an `enum` | `TypeError: invalid value 'pink' for enum Color` |
| `midpoint({ x: 1 }, ...)` for a struct | `TypeError: missing property 'y' (Point)` |
| `echoEvent({ kind: 'nope' })` for a `napi_union` | `TypeError: invalid kind 'nope' for union Event` |
| a `*Animal` parameter given another class | `TypeError` - never a bad pointer cast |

Results are checked too: a `u64` result outside the safe-integer range
throws `RangeError: ... is not a safe integer; return a napi.BigInt or i128
instead`.

## Exceptions from JS callbacks

When a [`napi.Function`](/guide/functions#callbacks) you call throws, `call`
returns an error and the JS exception stays pending. Propagate it with
`try` and the caller receives the original exception, class and all:

```zig
pub fn mapInts(alloc: std.mem.Allocator, items: []const i32, f: napi.Function(fn (i32, u32) i32)) ![]i32 {
    const out = try alloc.alloc(i32, items.len);
    for (items, 0..) |item, i| out[i] = try f.call(.{ item, @intCast(i) });
    return out;
}
```

```js
addon.mapInts([1], () => { throw new RangeError('mine') }) // RangeError: mine
```

## Errors in async code

- A [`napi.Async`](/guide/async) work function that returns an error
  rejects the promise with an `Error` whose `code` is the error name.
- With `pub const napi_async_stack_traces = true;` in the root file, those
  rejections carry the JS stack of the call that started the task. It costs
  a few microseconds per task, so it is off by default.
- What JS threw can cross threads unchanged: a work function that returns
  `napi.Outcome(T)` resolves with `.returned` or rejects with `.threw` - the
  very value JS threw, not a copy. See
  [thread-safe function results](/guide/threads#waiting-for-the-result).
- Zig errors can also be *passed* to JS: an `anyerror` or `?anyerror`
  argument of a thread-safe function becomes an `Error` object (or `null`),
  which is how err-first callbacks are written.

## Panics

A Zig panic is not an exception: it aborts the process, as in any Zig
program. Return errors for anything a caller can cause, and build with
`-Doptimize=safe` (or debug) while developing to get safety checks with
stack traces.
