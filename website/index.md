---
layout: home

hero:
  name: napi-zig
  text: Node.js native addons in plain Zig
  tagline: Write ordinary functions and structs. napi-zig derives the bindings, the TypeScript declarations and the npm packaging at compile time - no macros, no codegen, no C toolchain.
  image:
    src: /logo.svg
    alt: napi-zig
  actions:
    - theme: brand
      text: Get started
      link: /guide/getting-started
    - theme: alt
      text: What is napi-zig?
      link: /guide/introduction
    - theme: alt
      text: GitHub
      link: https://github.com/hunghg255/napi-zig

features:
  - icon: 🔍
    title: Reflection, not macros
    details: "napi.module(@This()) walks your file's pub declarations with @typeInfo at comptime: functions become JS functions, structs with methods become classes."
    link: /guide/functions
    linkText: Functions & type mapping
  - icon: 🧾
    title: Types from the same source
    details: index.d.ts is generated from the same reflection, with parameter names and doc comments, for the target you build - JS and TypeScript cannot drift apart.
    link: /guide/typescript
    linkText: TypeScript
  - icon: 🧵
    title: Async, threads, streams
    details: napi.Async(T) returns a Promise, ThreadsafeFunction calls JS from any thread, and async iterators, WritableStreams and duplexes run their steps on the thread pool.
    link: /guide/async
    linkText: Async tasks
  - icon: 🧠
    title: Explicit memory, errors as values
    details: A function that needs memory takes a std.mem.Allocator - a per-call arena. Zig errors become JS Error objects whose code is the error name.
    link: /guide/memory
    linkText: Allocators & memory
  - icon: 🌍
    title: Cross-compile from anywhere
    details: One machine builds Linux (glibc, musl), macOS (universal too), Windows and WebAssembly. The CLI lays out per-platform npm packages and publishes them.
    link: /guide/cli
    linkText: The CLI
  - icon: ⚡
    title: Runs where Node-API runs
    details: Node.js, Electron, Bun, Deno and WebAssembly through emnapi (Node.js, Bun, Deno, browsers). Call overhead within ~20% of hand-written C, on par with napi-rs.
    link: /benchmarks
    linkText: Benchmarks
---

<div class="home-example">

## Zig in, JavaScript and TypeScript out

<p class="lead">The whole binding is the last three lines of the Zig file.</p>

<div class="steps">
<div class="step">

### src/lib.zig

```zig
const std = @import("std");
const napi = @import("napi");

/// Adds two numbers.
pub fn sum(a: i32, b: i32) i32 {
    return a + b;
}

/// Zig errors become JS errors. `alloc` is a per-call arena, freed for you.
pub fn greet(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    if (name.len == 0) return error.EmptyName;
    return std.fmt.allocPrint(alloc, "Hello, {s}!", .{name});
}

/// Structs with pub fns become JS classes.
pub const Counter = struct {
    value: i64,

    pub fn init(start: i64) Counter {
        return .{ .value = start };
    }

    pub fn inc(self: *Counter) i64 {
        self.value += 1;
        return self.value;
    }
};

fn fibWork(n: u32) u64 {
    return if (n < 2) n else fibWork(n - 1) + fibWork(n - 2);
}

/// Runs on a worker thread and resolves a Promise.
pub fn fib(n: u32) napi.Async(u64) {
    return .spawn(fibWork, .{n});
}

comptime {
    napi.module(@This());
}
```

</div>
<div class="step">

### JavaScript

```js
const addon = require('./zig-out/my-addon.node')

addon.sum(2, 3)              // 5
addon.greet('Zig')           // 'Hello, Zig!'
addon.greet('')              // throws Error { message: 'EmptyName', code: 'EmptyName' }
addon.sum('1', 2)            // throws TypeError: expected number, got string
new addon.Counter(41).inc()  // 42
await addon.fib(40)          // 102334155, without blocking the event loop
```

</div>
<div class="step">

### Generated index.d.ts

```ts
/** Adds two numbers. */
export declare function sum(a: number, b: number): number
/** Zig errors become JS errors. `alloc` is a per-call arena, freed for you. */
export declare function greet(name: string): string
/** Structs with pub fns become JS classes. */
export declare class Counter {
  constructor(start: number)
  value: number
  inc(): number
}
/** Runs on a worker thread and resolves a Promise. */
export declare function fib(n: number): Promise<number>
```

</div>
</div>
</div>
