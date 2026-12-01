# Async tasks

Anything slow - hashing, compression, parsing, I/O - should not run on the
JS thread. `napi.Async(T)` runs a Zig function on the thread pool (libuv's
natively, napi-zig's own on threaded WebAssembly) and hands JS a
`Promise<T>`.

## `napi.Async(T)`

```zig
fn fibWork(n: u32) u64 {
    return if (n < 2) n else fibWork(n - 1) + fibWork(n - 2);
}

/// Computes a Fibonacci number on a worker thread.
pub fn fibAsync(n: u32) napi.Async(u64) {
    return .spawn(fibWork, .{n});
}
```

```ts
/** Computes a Fibonacci number on a worker thread. */
export declare function fibAsync(n: number): Promise<number>
```

```js
await addon.fibAsync(40) // 102334155; the event loop keeps running meanwhile
```

The exported function runs on the JS thread and only *starts* the task: it
converts the arguments and calls `spawn(work, args)`. `work` runs on a pool
thread with those arguments; its result is converted when the promise
resolves, and an error it returns rejects the promise.

### Arguments and the arena

The call's arena is handed over to the task and lives until the promise
settles. Strings and slices received as arguments therefore stay valid in
the worker, and the work function can allocate its result from the same
arena by taking a `std.mem.Allocator` first:

```zig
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
```

```js
await addon.shoutAsync('hi', 2) // 'HIHI'
await addon.shoutAsync('hi', 0) // rejects: Error { code: 'NothingToShout' }
```

The exported function may itself fail before starting anything - return
`!napi.Async(T)`, and the error is thrown synchronously:

```zig
pub fn statsAsync(values: []const f64) !napi.Async(Range) {
    if (values.len == 0) return error.EmptyInput;
    return .spawn(statsWork, .{values});
}
```

::: warning Work functions run off the JS thread
They must not touch JS values: no `napi.Value`, `napi.Env` or
`napi.Function` in a work function. To talk to JS from a pool thread, use a
[`ThreadsafeFunction`](/guide/threads).
:::

## Cancellation with `AbortSignal`

Accept a `?napi.AbortSignal` and chain `.cancelOn(signal)`. A work function
that takes a `napi.CancelToken` can stop early; a task still in the queue
never runs.

```zig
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
```

```js
const controller = new AbortController()
const result = addon.spin(1e12, controller.signal)
controller.abort(new Error('took too long'))
await result // rejects with signal.reason: Error('took too long')

await addon.spin(1e12, AbortSignal.timeout(100))
```

When the signal aborts, the promise rejects with `signal.reason` at once.
If it aborts after the work function has returned but before the result is
converted, the result is dropped and released (from 1.13; it leaked
before): externals, `napi.OwnedBuffer` / `napi.ExternalString` data,
iterator and stream states and class instances returned by value get their
`deinit`, wherever they sit in the result (struct fields, arrays, slices,
optionals, unions).
The injected parameters of a work function - `std.mem.Allocator`,
`napi.CancelToken`, `napi.Waker` - come first and take no
argument from `spawn`'s tuple.

## Waiting without a thread: `napi.Poll` and `napi.Waker`

A work function that has to wait for something outside - a message, a
device, another thread - would block a pool thread (libuv has 4 by
default), and enough blocked tasks deadlock the pool. Instead, take a
`napi.Waker` and return `napi.Poll(T)`: return `.pending` to give the
thread back, and the work function runs again (same arguments, same arena)
when someone calls `waker.wake()` from any thread.

```zig
const io = std.Io.Threaded.global_single_threaded.io();

/// A one-shot gate that tasks wait at without holding a pool thread.
var gate: struct {
    mutex: std.Io.Mutex = .init,
    value: ?u32 = null,
    waiters: std.ArrayList(napi.Waker) = .empty,
} = .{};

fn waitWork(waker: napi.Waker) !napi.Poll(u32) {
    gate.mutex.lockUncancelable(io);
    defer gate.mutex.unlock(io);
    if (gate.value) |value| return .{ .ready = value };
    try gate.waiters.append(napi.allocator, waker); // openGate will wake us
    return .pending; // gives the pool thread back
}

/// Resolves with the gate's value once it opens.
pub fn waitForGate(signal: ?napi.AbortSignal) napi.Async(u32) {
    return napi.Async(u32).spawn(waitWork, .{}).cancelOn(signal);
}

/// Opens the gate: every waiting task runs again and resolves.
pub fn openGate(value: u32) void {
    gate.mutex.lockUncancelable(io);
    defer gate.mutex.unlock(io);
    gate.value = value;
    for (gate.waiters.items) |waker| waker.wake();
    gate.waiters.clearRetainingCapacity();
}
```

```js
const waiting = Array.from({ length: 100 }, () => addon.waitForGate())
addon.openGate(7)
await Promise.all(waiting) // [7, 7, ...] - 100 tasks, never more than 4 threads
```

- Any number of tasks can wait at once, whatever the size of the pool.
- A wake that arrives while the function is still running is not lost;
  spurious wakes are harmless.
- A parked task keeps the process alive. Aborting its signal rejects it at
  once, without running the work function again.
- A waker may be called late, even after the task settled (it is then
  ignored), so it can stay registered somewhere.
- Misuse - `Poll` without a `Waker` or the reverse - is a compile error.

`latchWait` in
[`examples/async`](https://github.com/hunghg255/napi-zig/blob/main/examples/async/src/lib.zig)
is a complete version with failure and reset.

## Promises from Zig

`napi.Promise(T)` as a parameter accepts a promise, a thenable or a plain
value, and `.then(ctx, onResolved, onRejected)` reacts to it on the JS
thread. `napi.Deferred(T)` is a promise you settle by hand:

```zig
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
```

```js
await addon.doubleLater(Promise.resolve(21)) // 42
await addon.doubleLater(21)                  // 42
```

## Stack traces of rejections

A rejected task settles from the event loop, with no JS on the stack, so by
default its error has no useful frames. Opt in, in the root file:

```zig
pub const napi_async_stack_traces = true;
```

and Zig-error rejections carry the stack of the JS call that started the
task. It costs a few microseconds per task, so it is off by default.
Errors thrown by JS keep their own stack either way.

## Short jobs on the pool

`napi.spawnOnPool(env, func, args)` runs a fire-and-forget job on the same
pool, typically one that reports through a
[`ThreadsafeFunction`](/guide/threads); a job that takes a `napi.Waker` and
returns `napi.Poll(void)` can wait without a thread too. Long-running loops
(watchers, event loops) belong on a thread of their own:
`napi.spawnDetached(func, args)`.

## Cleanup when the env goes away

`env.addCleanupHook(ctx, fn)` runs `fn(ctx)` when the env shuts down - the
main thread at exit, or a `worker_threads` worker that ends:

```zig
var teardowns = std.atomic.Value(u32).init(0);

fn onTeardown(counter: *std.atomic.Value(u32)) void {
    _ = counter.fetchAdd(1, .monotonic);
}

/// Registers a hook that runs when the calling env (e.g. a worker thread)
/// shuts down.
pub fn trackTeardown(env: napi.Env) !void {
    try env.addCleanupHook(&teardowns, onTeardown);
}
```

## See also

- [Threads & callbacks](/guide/threads): call JS from other threads, and
  wait for its answer.
- [Iterators & streams](/guide/streams): many results over time instead of
  one.
- `examples/async`: every feature on this page with tests.
