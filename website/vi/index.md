---
layout: home

hero:
  name: napi-zig
  text: Native addon cho Node.js bằng Zig thuần
  tagline: Bạn viết hàm và struct bình thường - framework lo phần binding, sinh file TypeScript .d.ts và đóng gói npm ngay lúc biên dịch. Không macro, không codegen, không cần C toolchain.
  image:
    src: /logo.svg
    alt: napi-zig
  actions:
    - theme: brand
      text: Bắt đầu
      link: /vi/guide/getting-started
    - theme: alt
      text: napi-zig là gì?
      link: /vi/guide/introduction
    - theme: alt
      text: GitHub
      link: https://github.com/hunghg255/napi-zig

features:
  - icon: 🔍
    title: Reflection, không macro
    details: "napi.module(@This()) duyệt các khai báo pub bằng @typeInfo tại comptime: hàm thành hàm JS, struct có method thành class."
    link: /guide/functions
    linkText: Hàm và ánh xạ kiểu
  - icon: 🧾
    title: .d.ts từ cùng một nguồn
    details: index.d.ts được sinh từ chính phần reflection đó, kèm tên tham số và doc comment, cho đúng target đang build - JS và TS không thể lệch nhau.
    link: /guide/typescript
    linkText: TypeScript
  - icon: 🧵
    title: Async, thread, stream
    details: napi.Async(T) trả về Promise, ThreadsafeFunction gọi JS từ mọi thread, async iterator, WritableStream và duplex chạy từng bước trên thread pool.
    link: /guide/async
    linkText: Tác vụ async
  - icon: 🧠
    title: Cấp phát tường minh, lỗi là giá trị
    details: Hàm nào cần bộ nhớ thì nhận std.mem.Allocator - arena theo từng lần gọi. Lỗi Zig thành Error của JS với code là tên lỗi.
    link: /guide/memory
    linkText: Allocator và bộ nhớ
  - icon: 🌍
    title: Cross-compile từ bất kỳ máy nào
    details: Một máy build được Linux (glibc, musl), macOS (cả universal), Windows và WebAssembly. CLI tạo gói npm cho từng nền tảng và publish.
    link: /guide/cli
    linkText: CLI
  - icon: ⚡
    title: Chạy ở mọi nơi có Node-API
    details: Node.js, Electron, Bun, Deno và WebAssembly qua emnapi (Node.js, Bun, Deno, trình duyệt). Chi phí gọi trong khoảng ~20% so với C viết tay, ngang napi-rs.
    link: /benchmarks
    linkText: Benchmark
---

<div class="home-example">

## Zig vào, JavaScript và TypeScript ra

<p class="lead">Toàn bộ phần binding là ba dòng cuối của file Zig.</p>

<div class="steps">
<div class="step">

### src/lib.zig

```zig
const std = @import("std");
const napi = @import("napi");

/// Cộng hai số.
pub fn sum(a: i32, b: i32) i32 {
    return a + b;
}

// Lỗi Zig -> JS Error. `alloc` là arena theo từng lần gọi, tự giải phóng.
pub fn greet(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    if (name.len == 0) return error.EmptyName;
    return std.fmt.allocPrint(alloc, "Hello, {s}!", .{name});
}

// Struct có pub fn -> class JS.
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

// Chạy trên worker thread, trả về Promise<number>.
pub fn fib(n: u32) napi.Async(u64) {
    return .spawn(fibWork, .{n});
}

comptime {
    napi.module(@This());
}
```

</div>
<div class="stack">
<div class="step">

### JavaScript

```js
const addon = require('./zig-out/my-addon.node')

addon.sum(2, 3)              // 5
addon.greet('Zig')           // 'Hello, Zig!'
addon.greet('')              // ném lỗi: err.code === 'EmptyName'
new addon.Counter(41).inc()  // 42
await addon.fib(40)          // 102334155, không chặn event loop
```

</div>
<div class="step">

### index.d.ts được sinh tự động

```ts
/** Cộng hai số. */
export declare function sum(a: number, b: number): number
export declare function greet(name: string): string
export declare class Counter {
  constructor(start: number | bigint)
  value: number
  inc(): number
}
export declare function fib(n: number): Promise<number>
```

</div>
</div>
</div>
</div>
