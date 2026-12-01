# Threads & callbacks

JS values live on the JS thread. To call JS from anywhere else - a thread
you started, a pool job, an `Async` work function - use a
`napi.ThreadsafeFunction`. Examples come from
[`examples/async`](https://github.com/hunghg255/napi-zig/blob/main/examples/async/src/lib.zig).

## `ThreadsafeFunction`

A parameter of type `napi.ThreadsafeFunction(fn (A, B) void)` accepts a JS
function and can be called from any thread. Each call deep-copies its
arguments and queues them; the callback runs on the JS thread.

```zig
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
    // spawn + detach, in a form that also works on threaded WebAssembly.
    try napi.spawnDetached(countdownThread, .{ from, progress });
}
```

```ts
export declare function countdown(from: number, progress: (arg0: number, arg1: string) => void): void
```

```js
addon.countdown(2, (n, label) => console.log(n, label))
// 2 tick 2
// 1 tick 1
// 0 done
```

Rules of thumb:

- **Release it exactly once** per holder: `release()` when the thread is
  done (`defer`), and `errdefer release()` in the exported function in case
  the thread never starts. `acquire()` adds a holder. The JS function stays
  alive, and keeps the process alive, until every holder has released it
  (`unref()` lets the process exit anyway).
- `call(args)` queues without waiting; `callBlocking(args)` waits while the
  queue is full. Both fail once the function is closing.
- A thread may outlive the env the function belongs to - a worker that
  exits or is terminated. From the next release (#35) a call then fails
  with `error.Closing` and `release()` does nothing (before, both reached
  memory the host had freed); stop the thread from a cleanup hook or a
  `napi.InstanceData(T)` value's `deinit` all the same.
- Use `napi.spawnDetached(func, args)` rather than
  `std.Thread.spawn(...).detach()`: same thing natively, and safe on
  threaded WebAssembly. For a short job,
  `napi.spawnOnPool(env, func, args)` reuses the `Async` thread pool instead
  of starting a thread.

## Waiting for the result

When the signature has a return type, the calling thread can wait for what
JS returns - or for the exception it throws. A returned promise (or
thenable) is awaited first, and the value is converted on the JS thread.

```zig
/// The callback answers with a number - or a promise of one.
const Ask = napi.ThreadsafeFunction(fn (u32) i64);

fn sumAnswersWork(alloc: std.mem.Allocator, ask: Ask, count: u32) !napi.Outcome(i64) {
    defer ask.release();
    var sum: i64 = 0;
    for (0..count) |i| switch (try ask.callWait(alloc, .{@intCast(i)})) {
        .returned => |answer| sum += answer,
        // Rejects with exactly what the callback threw.
        .threw => |thrown| return .{ .threw = thrown },
    };
    return .{ .returned = sum };
}

/// Asks `ask(0)`, `ask(1)`, ... `ask(count - 1)` from a pool thread, one
/// at a time, waiting for each answer; resolves with their sum.
pub fn sumAnswers(count: u32, ask: Ask) napi.Async(napi.Outcome(i64)) {
    return .spawn(sumAnswersWork, .{ ask, count });
}
```

```ts
export declare function sumAnswers(count: number, ask: (arg0: number) => number | Promise<number>): Promise<number>
```

```js
await addon.sumAnswers(4, (i) => i * 10)          // 60
await addon.sumAnswers(3, async (i) => i)         // 3
await addon.sumAnswers(3, () => { throw new RangeError('no') })
// rejects with that very RangeError
```

`napi.Outcome(T)` is `union(enum) { returned: T, threw: napi.Captured }`.
Returned from a function or task, `.returned` converts as `T` and `.threw`
is thrown again - the same JS value, class, `cause` and all. Its `unwrap()`
turns it into a plain Zig error (`error.JsException`) when you do not need
the value.

The ways to wait:

| Call | Behaviour |
| --- | --- |
| `callWait(alloc, args)` | blocks the calling thread until the result is there |
| `start(args)` -> `Pending` | queues the call; then `wait(alloc)`, `timedWait(alloc, ns)` (`error.Timeout`), or `poll(alloc, waker)` |
| `pending.poll(alloc, waker)` | in a work function that takes a `napi.Waker`: no thread waits while JS runs |

```zig
fn askWithin(alloc: std.mem.Allocator, ask: Ask, timeout_ms: u32) !napi.Outcome(i64) {
    defer ask.release();
    const pending = try ask.start(.{1});
    errdefer pending.deinit();
    return pending.timedWait(alloc, @as(u64, timeout_ms) * std.time.ns_per_ms);
}

/// `ask(1)`, rejecting with `Timeout` if the answer takes longer than
/// `timeout_ms`.
pub fn askTimeout(timeout_ms: u32, ask: Ask) napi.Async(napi.Outcome(i64)) {
    return .spawn(askWithin, .{ ask, timeout_ms });
}
```

Polling, so that no pool thread is held while JS works:

```zig
const Rewrite = napi.ThreadsafeFunction(fn ([]const u8) []const u8);

fn rewriteWork(alloc: std.mem.Allocator, waker: napi.Waker, pending: Rewrite.Pending) !napi.Poll(napi.Outcome([]const u8)) {
    return switch (pending.poll(alloc, waker)) {
        .pending => .pending,
        .ready => |outcome| .{ .ready = try outcome },
    };
}

/// `rewrite(text)`, awaited by a task that holds no thread while JS runs.
pub fn rewriteAsync(text: []const u8, rewrite: Rewrite) !napi.Async(napi.Outcome([]const u8)) {
    defer rewrite.release();
    // Queued now; it runs on the JS thread once this call has returned.
    const pending = try rewrite.start(.{text});
    return .spawn(rewriteWork, .{pending});
}
```

::: danger Never wait on the JS thread
The callback runs on the JS thread, so waiting for it there would deadlock:
`callWait` / `wait` on the JS thread return `error.WouldDeadlock`. A promise
that never settles keeps a blocked thread forever - prefer `timedWait` or
`poll`.
:::

## Err-first callbacks and arbitrary values

Arguments may be Zig errors: `anyerror` / `?anyerror` become `Error`
objects (with `code`) or `null`.

```zig
const Report = napi.ThreadsafeFunction(fn (?anyerror, u32) void);

fn reportThread(fail: bool, report: Report) void {
    defer report.release();
    report.call(.{ if (fail) error.DiskFull else null, 7 }) catch {};
}

/// Calls `report(null, 7)` or `report(Error('DiskFull'), 7)` from another
/// thread (an err-first callback).
pub fn reportFrom(fail: bool, report: Report) !void {
    errdefer report.release();
    try napi.spawnDetached(reportThread, .{ fail, report });
}
```

```js
addon.reportFrom(true, (err, n) => { err.code /* 'DiskFull' */; n /* 7 */ })
```

`napi.Captured` holds *any* JS value by reference and can travel to another
thread and back; handed to JS again it is the same value:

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

```js
const object = { x: 1 }
addon.echoLater(object, (v) => console.log(v === object)) // true
```

A `Captured` must be handed back to JS or `deinit()`ed (from any thread);
otherwise the value is held until the env shuts down. More in
[External, Captured, WeakRef, Symbol](/guide/values#captured).

## Threads you join yourself

For threads you manage and join, `std.Thread.spawn(napi.thread_config, f,
args)` passes the spawn options that also work on threaded WebAssembly.

## Lifetimes

| Thing | Lives until |
| --- | --- |
| `ThreadsafeFunction` | every holder has called `release()`, or its env shut down (calls fail with `Closing`) |
| a call's result (`Pending`) | consumed by `wait` / `poll` (`.ready`) / `deinit` |
| `napi.Captured` | handed back to JS or `deinit()` (any thread, also after its env shut down) |
