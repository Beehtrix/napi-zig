# napi-zig

Viết native addon cho Node.js bằng **Zig thuần** — bạn viết hàm và struct bình
thường, framework lo phần binding, sinh file TypeScript `.d.ts` và đóng gói npm.

*Write Node.js native addons in plain Zig: you write ordinary functions and
structs; the framework derives the bindings, the TypeScript declarations and
the npm packaging. [English summary below](#english).*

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

```js
const addon = require('./zig-out/my-addon.node')

addon.sum(2, 3)                 // 5
addon.greet('Zig')              // 'Hello, Zig!'
addon.greet('')                 // throws Error { message: 'EmptyName', code: 'EmptyName' }
new addon.Counter(41).inc()     // 42
await addon.fib(40)             // 102334155, không chặn event loop
```

`index.d.ts` được sinh tự động từ chính đoạn code trên (kèm tên tham số và doc comment):

```ts
/** Cộng hai số. */
export declare function sum(a: number, b: number): number
export declare function greet(name: string): string
export declare class Counter {
  constructor(start: number)
  value: number
  inc(): number
}
export declare function fib(n: number): Promise<number>
```

## Vì sao là Zig?

napi-zig lấy *ý tưởng* từ napi-rs nhưng thiết kế lại theo thế mạnh của Zig:

| | Cách làm |
| --- | --- |
| **Không macro, không codegen binding** | `napi.module(@This())` duyệt các khai báo `pub` bằng `@typeInfo` tại comptime và sinh `napi_callback` cho từng hàm. |
| **Cấp phát tường minh** | Hàm nào cần bộ nhớ thì nhận `std.mem.Allocator` (arena theo lần gọi). Không có allocator ẩn. |
| **Lỗi là giá trị** | `E!T` -> ném JS `Error` với `code` là tên lỗi Zig. `env.throw(.type_error, "...", .{})` cho thông báo tuỳ biến. |
| **Không cần C toolchain** | ABI của Node-API được khai báo trực tiếp bằng Zig (`src/c.zig`), không `@cImport`, không header lúc build. |
| **Cross-compile sẵn có** | `zig build -Dtarget=aarch64-macos` trên Linux là đủ; Windows import library được tạo bằng `zig dlltool`. |
| **`.d.ts` từ cùng một nguồn** | Bộ sinh kiểu chạy lại đúng phần reflection đó trên máy host, nên JS và TS không thể lệch nhau. |

## Bắt đầu

Yêu cầu: **Zig 0.17**, **Node.js >= 18**.

### Dùng CLI

```sh
# CLI chưa publish lên npm: chạy trực tiếp từ repo (sau này: npx @napi-zig/cli ...)
node ../napi-zig/cli/bin/napi-zig.mjs new my-addon --napi-path ../napi-zig
cd my-addon
npm run build        # -> my-addon.<platform>.node + index.d.ts
npm test
```

### Tự cấu hình

`build.zig.zon`:

```zig
.dependencies = .{
    .napi = .{ .path = "../napi-zig" },   // hoặc: zig fetch --save=napi <url>
},
```

`build.zig`:

```zig
const std = @import("std");
const napi = @import("napi");

pub fn build(b: *std.Build) void {
    const addon = napi.addAddon(b, .{
        .name = "my-addon",
        .root_source_file = b.path("src/lib.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
        .napi = b.dependency("napi", .{}),
    });
    addon.install(b); // zig-out/my-addon.node + zig-out/index.d.ts
}
```

```sh
zig build                                   # debug, máy hiện tại
zig build -Doptimize=fast                   # release
zig build -Dtarget=x86_64-windows-gnu       # cross-compile
```

`addAddon` trả về `*Addon` với `lib`, `module`, `node_file`, `dts_file` để bạn
tuỳ biến thêm (thêm import, link thư viện C, cài vào thư mục khác bằng `installTo`).

## Ánh xạ kiểu

| Zig | JavaScript / TypeScript |
| --- | --- |
| `i8`..`i32`, `u8`..`u32`, `f32`, `f64` | `number` (kiểm tra số nguyên và khoảng giá trị) |
| `i64`, `u64`, `isize`, `usize` | `number` (phải là safe integer; nhận cả `bigint` đầu vào) |
| `i128`, `u128`, `napi.BigInt(i64)`, `napi.BigInt(u64)` | `bigint` |
| `bool`, `void` | `boolean`, `undefined` |
| `[]const u8`, `[:0]const u8`, `[]u8` | `string` (UTF-8) |
| `[]const T` | `T[]` |
| `[N]T` | `[T, T, ...]` (kiểm tra độ dài) |
| tuple `struct { A, B }` | `[A, B]` |
| `?T` | `T \| null` (nhận cả `undefined`; tham số cuối có thể bỏ qua) |
| `struct` thường | object / `interface` (field có giá trị mặc định là tuỳ chọn) |
| `struct` có `pub fn` | `class` |
| `enum` | union chuỗi: `'red' \| 'green'` |
| `union(enum)` | `{ type: 'circle', value: number } \| { type: 'empty' }` |
| `napi.Buffer`, `napi.ArrayBuffer`, `napi.TypedArray(T)` | `Buffer`, `ArrayBuffer`, `Float64Array`... (đầu vào zero-copy) |
| `napi.Function(fn (A) R)` | `(arg0: A) => R` |
| `napi.ThreadsafeFunction(fn (A) void)` | `(arg0: A) => void`, gọi được từ mọi thread |
| `napi.Async(T)` | `Promise<T>` |
| `napi.Value` | `unknown` (không chuyển đổi) |
| `E!T` | `T`, ném exception khi lỗi |

Tham số được "tiêm" — không chiếm đối số JS và không xuất hiện trong `.d.ts`:
`napi.Env`, `std.mem.Allocator`, `napi.This`, và `self` của method.

Tên `snake_case` của hàm, method và field được đổi thành `camelCase` ở phía JS.

## Tính năng

### Class

```zig
pub const Counter = struct {
    value: i64,              // -> thuộc tính đọc/ghi
    name: []u8,              // -> chỉ đọc (kiểu có con trỏ)
    _allocator: Allocator,   // tiền tố `_` -> ẩn

    pub fn init(start: i64, name: ?[]const u8) !Counter { ... }   // constructor
    pub fn deinit(self: *Counter) void { ... }                    // khi object bị GC thu hồi
    pub fn inc(self: *Counter) i64 { ... }                        // method
    pub fn isGreater(self: *const Counter, other: *const Counter) bool { ... }  // nhận instance khác
    pub fn withStep(start: i64, step: i64) !Counter { ... }       // static, trả về instance mới
};
```

- Struct không có `init` được tạo từ object các field: `new Vec2({ x: 1, y: 2 })`.
- Instance được gắn type tag: truyền nhầm object sẽ ra `TypeError`, không bao giờ cast sai con trỏ.
- Ghi đè cách phân loại bằng `pub const napi_kind = .object;` hoặc `.class`.

### Async và thread

```zig
fn work(alloc: std.mem.Allocator, text: []const u8, times: u32) ![]const u8 { ... }

pub fn shout(text: []const u8, times: u32) napi.Async([]const u8) {
    return .spawn(work, .{ text, times });
}
```

Hàm `work` chạy trên thread pool của libuv. Arena của lần gọi được chuyển cho
task và sống tới khi Promise hoàn tất, nên chuỗi/slice đối số dùng được trực
tiếp trong worker, và kết quả có thể cấp phát từ `alloc`. Lỗi trả về sẽ reject Promise.

```zig
const Progress = napi.ThreadsafeFunction(fn (u32, []const u8) void);

pub fn watch(cb: Progress) !void {
    errdefer cb.release();
    const t = try std.Thread.spawn(.{}, worker, .{cb});
    t.detach();
}

fn worker(cb: Progress) void {
    defer cb.release();
    cb.call(.{ 1, "tick" }) catch {};   // đối số được deep-copy sang thread JS
}
```

### Callback, giá trị thô, lỗi

```zig
pub fn mapInts(alloc: Allocator, items: []const i32, f: napi.Function(fn (i32) i32)) ![]i32 {
    const out = try alloc.alloc(i32, items.len);
    for (items, out) |item, *slot| slot.* = try f.call(.{item});   // exception JS tự lan truyền
    return out;
}

pub fn checkedSqrt(env: napi.Env, x: f64) !f64 {
    if (x < 0) return env.throw(.range_error, "cannot take the square root of {d}", .{x});
    return @sqrt(x);
}

pub fn inspect(v: napi.Value) ![]const u8 {   // truy cập thẳng Node-API khi cần
    return @tagName(try v.typeOf());
}
```

Kiểu riêng có thể tự định nghĩa cách chuyển đổi bằng `fromNapi` / `toNapi` /
`napi_ts` (xem [ARCHITECTURE.md](ARCHITECTURE.md)). Toàn bộ C ABI có ở `napi.c`.

## Đóng gói npm

```sh
napi-zig build --all        # build mọi target trong package.json "napi.targets"
napi-zig artifacts          # tạo npm/<target>/package.json (os/cpu/libc) + optionalDependencies
```

Bố cục giống các addon prebuilt phổ biến: gói chính chứa `index.js` (loader
chọn binary theo nền tảng) và `index.d.ts`; mỗi nền tảng là một gói
`<name>-<target>` trong `optionalDependencies`.

Target hỗ trợ: `linux-x64-gnu`, `linux-arm64-gnu`, `linux-x64-musl`,
`linux-arm64-musl`, `darwin-x64`, `darwin-arm64`, `win32-x64`, `win32-arm64`.

## Kiến trúc

```
src/c.zig         khai báo extern của Node-API (viết tay, không @cImport)
src/env.zig       Env: kiểm tra status, ném lỗi, dữ liệu theo từng env
src/value.zig     Value / Ref / This
src/convert.zig   bộ chuyển đổi Zig <-> JS, phân nhánh theo @typeInfo tại comptime
src/types.zig     Buffer, ArrayBuffer, TypedArray, BigInt, Function
src/function.zig  hàm Zig -> napi_callback (giải mã đối số, tiêm tham số, arena, lỗi)
src/class.zig     struct -> class (define_class + wrap + finalizer + type tag)
src/async.zig     Async(T) -> Promise trên thread pool
src/tsfn.zig      ThreadsafeFunction
src/module.zig    napi.module(): đăng ký mọi khai báo pub
src/typegen*.zig  sinh .d.ts (mô hình comptime + tên tham số/doc từ std.zig.Ast)
build.zig         addAddon(): .node + .d.ts, cross-compile, import lib cho Windows
cli/              @napi-zig/cli: new / build / artifacts
examples/basic/   addon mẫu dùng mọi tính năng + bộ test node:test
vendor/           node-api-headers (header tham khảo + file .def cho Windows)
```

Chi tiết về ranh giới module, interface và các quyết định thiết kế:
[ARCHITECTURE.md](ARCHITECTURE.md).

## Phát triển

```sh
zig build test          # unit test Zig + test end-to-end trên Node.js
zig build test-unit     # chỉ unit test (naming, typegen, clone)
zig build test-node     # build examples/basic rồi chạy node:test
zig build example       # zig-out/example/basic.node + index.d.ts

cd cli && npm test      # test CLI (scaffold, build, cross-compile, artifacts)
cd examples/basic && npm install   # tuỳ chọn: bật test type-check .d.ts bằng TypeScript
```

## Giới hạn hiện tại

- Cần Zig 0.17 (API `@typeInfo` và build system khác các bản cũ).
- `i64`/`u64` ngoài khoảng safe integer sẽ ném `RangeError` khi trả về — dùng `napi.BigInt` hoặc `i128`.
- Class: chưa hỗ trợ kế thừa, getter/setter tuỳ biến, trả về `*T` (con trỏ tới instance có sẵn).
- `Buffer`/`TypedArray` trả về luôn được copy; chưa có external buffer zero-copy.
- `Async`: chưa huỷ được task, chưa có `Deferred` để tự resolve Promise.
- Trên Windows binary gắn với `node.exe`; host đổi tên (Electron) cần delay-load hook.
- Sinh `.d.ts` biên dịch file gốc cho máy host, nên code phụ thuộc target phải nằm sau `comptime` check.
- Thông báo lỗi biên dịch cho kiểu không hỗ trợ chưa chỉ ra tên hàm export.

## Lộ trình

1. **0.2** — external (zero-copy) buffer, `Deferred`/Promise thủ công, nhận `Promise` làm đối số, `Date`, `Map`/`Record`, symbol; chẩn đoán lỗi comptime kèm tên hàm.
2. **0.3** — class: getter/setter tuỳ biến, kế thừa, `napi.Reference(T)` giữ instance; iterator/async iterator; huỷ task (`AbortSignal`).
3. **0.4** — CLI: `publish`, mẫu GitHub Actions build ma trận, `universal` binary macOS, WASI/wasm fallback; delay-load hook cho Electron.
4. **1.0** — ổn định API, benchmark so với napi-rs/node-addon-api, tài liệu đầy đủ, kiểm thử trên CI cho cả 8 target.

---

<a name="english"></a>

## English

napi-zig turns a plain Zig file into a Node.js addon. `napi.module(@This())`
reflects over the root file's `pub` declarations at comptime:

- **functions** become JS functions (arguments and results are converted by
  type; error unions become exceptions; a `std.mem.Allocator` parameter
  receives a per-call arena),
- **structs with pub fns** become classes (`init` -> constructor, fields ->
  accessors, `deinit` -> finalizer),
- **plain structs / enums / tagged unions** become objects, string unions and
  discriminated unions,
- **`napi.Async(T)`** runs work on the libuv pool and returns a `Promise<T>`;
  **`napi.ThreadsafeFunction`** calls JS from any thread.

The build helper `napi.addAddon` produces `<name>.node` and an `index.d.ts`
generated from the same reflection, and cross-compiles to Linux (glibc/musl),
macOS and Windows from any host. `@napi-zig/cli` scaffolds projects and lays
out per-platform npm packages.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the design, the type mapping table
above, and [`examples/basic`](examples/basic) for every feature in use.

## License

MIT. Vendored Node-API headers: MIT, see `vendor/node-api-headers/LICENSE`.
