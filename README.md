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
| **Không cần C toolchain** | ABI của Node-API được khai báo trực tiếp bằng Zig (`src/sys/sys.zig`, dùng riêng được qua module `napi-sys`), không `@cImport`, không header lúc build. |
| **Cross-compile sẵn có** | `zig build -Dtarget=aarch64-macos` trên Linux là đủ; Windows import library được tạo bằng `zig dlltool`. |
| **`.d.ts` từ cùng một nguồn** | Bộ sinh kiểu chạy lại đúng phần reflection đó **cho chính target đang build** (kể cả khi cross-compile, kể cả code chỉ dành cho một hệ điều hành), nên JS và TS không thể lệch nhau. |

## Bắt đầu

Yêu cầu: **Zig 0.17**, **Node.js >= 18.17**.

### Dùng CLI (khuyến nghị)

```sh
npx @hunghg255/napi-zig-cli new my-addon
cd my-addon
zig fetch --save=napi git+https://github.com/hunghg255/napi-zig#v1.2.0
npm install
npm run build        # -> my-addon.<platform>.node + index.d.ts
npm test
```

Project sinh ra có sẵn `src/lib.zig`, `build.zig`, loader `index.js`, test và
workflow GitHub Actions (build mọi nền tảng, test, publish).

### Tự cấu hình

```sh
zig fetch --save=napi git+https://github.com/hunghg255/napi-zig#v1.2.0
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
| `napi.OwnedBuffer` | `Buffer` trả về zero-copy (JS giữ vùng nhớ, tự giải phóng khi GC) |
| `napi.Date` | `Date` |
| `napi.Record(T)`, `napi.Map(K, V)` | `Record<string, T>`, `Map<K, V>` |
| `napi.Promise(T)` | `Promise<T>` (đầu vào nhận cả thenable và giá trị thường) |
| `napi.Iterator(Iter)` | `IterableIterator<Item>` |
| `napi.AsyncIterator(Iter)` | `AsyncIterableIterator<Item>` (mỗi bước chạy trên thread pool) |
| `napi.Symbol` | `symbol` (tạo, `Symbol.for`, well-known symbol làm khoá thuộc tính) |
| `napi.WeakRef` | `object` — tham chiếu yếu, `deref()` trả về `?Value` |
| `napi.ExternalString(u8 \| u16)` | `string` Latin-1 / UTF-16 dùng chung bộ nhớ với engine (Node-API 10, tự copy nếu không có) |
| `napi.AbortSignal` | `AbortSignal` |
| `*T`, `napi.Reference(T)` (T là class) | instance của class (trả về `*T` = chính object JS đang bọc nó) |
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

    // Thuộc tính tính toán (getter / setter)
    pub const napi_accessors = .{
        .doubled = .{ .get = getDoubled, .set = setDoubled },
    };

    pub fn init(start: i64, name: ?[]const u8) !Counter { ... }   // constructor
    pub fn deinit(self: *Counter) void { ... }                    // khi object bị GC thu hồi
    pub fn inc(self: *Counter) *Counter { ... return self; }      // method; trả về `this` để chain
    pub fn isGreater(self: *const Counter, other: *const Counter) bool { ... }  // nhận instance khác
    pub fn withStep(start: i64, step: i64) !Counter { ... }       // static, trả về instance mới
};
```

- Struct không có `init` được tạo từ object các field: `new Vec2({ x: 1, y: 2 })`.
- Truyền nhầm object sẽ ra `TypeError`, không bao giờ cast sai con trỏ.
- `napi.Reference(T)` giữ một instance sống từ phía Zig (ví dụ làm field của class khác).
- Ghi đè cách phân loại bằng `pub const napi_kind = .object;` hoặc `.class`.

**Kế thừa bằng composition.** Zig không có kế thừa, nên class con *nhúng* class cha:

```zig
pub const Dog = struct {
    pub const napi_extends = Animal;
    animal: Animal,          // đúng một field kiểu cha
    tricks: u32 = 0,

    pub fn init(name: []const u8) !Dog { return .{ .animal = try Animal.init(name, 4) }; }
    pub fn learn(self: *Dog) u32 { ... }
};
```

Phía JS là `class Dog extends Animal` thật: `dog instanceof Animal`, gọi được
method/field của `Animal`, override được, class JS kế thừa tiếp được, và hàm
nhận `*Animal` chấp nhận cả `Dog`.

### Iterator và AsyncIterator

```zig
const Fib = struct {
    a: u64 = 0, b: u64 = 1, left: u32,
    pub fn next(self: *Fib) ?u64 { ... }      // null = kết thúc
};

pub fn fibonacci(count: u32) napi.Iterator(Fib) {
    return .{ .state = .{ .left = count } };
}
```

```js
for (const n of addon.fibonacci(10)) { ... }   // lười, từng phần tử một
```

`napi.AsyncIterator(Iter)` giống hệt nhưng mỗi lần `next` chạy trên thread
pool, phía JS dùng `for await` — hợp với đọc file, giải nén, parse theo từng
phần. Nó cũng là nguồn cho stream: `stream.Readable.from(it)` hoặc
`ReadableStream.from(it)`.

```zig
pub fn lines(path: []const u8) !napi.AsyncIterator(LineReader) { ... }
```

```js
for await (const line of addon.lines('big.log')) { ... }   // không chặn event loop
```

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

**Huỷ bằng `AbortSignal`:**

```zig
fn searchWork(token: napi.CancelToken, data: []const u8) !usize {
    for (data, 0..) |byte, i| {
        if (i % 4096 == 0 and token.isCancelled()) return error.Cancelled;
        ...
    }
}

pub fn search(data: []const u8, signal: ?napi.AbortSignal) napi.Async(usize) {
    return napi.Async(usize).spawn(searchWork, .{data}).cancelOn(signal);
}
```

Khi signal abort, Promise reject với `signal.reason`; task còn trong hàng đợi sẽ không chạy.

**Promise từ phía Zig:** `napi.Promise(T)` làm tham số (nhận promise, thenable
hoặc giá trị thường) và `.then(ctx, onResolved, onRejected)`; `napi.Deferred(T)`
để tự `resolve`/`reject`. `env.addCleanupHook(ctx, fn)` chạy khi env/worker tắt.

**Thread tự tạo:** dùng `napi.spawnDetached(func, args)` thay cho
`std.Thread.spawn(...).detach()` — giống nhau trên native, và an toàn trên
WebAssembly đa luồng (`wasm32-wasi` + `atomics`), nơi `Async` và
`ThreadsafeFunction` cũng chạy được ([examples/wasm-threads](examples/wasm-threads/README.md)).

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

## Đóng gói và publish npm

```sh
napi-zig build --all        # build mọi target trong package.json "napi.targets"
napi-zig artifacts          # tạo npm/<target>/package.json (os/cpu/libc) + optionalDependencies
napi-zig publish --dry-run  # kiểm tra; bỏ --dry-run để publish thật
```

Bố cục giống các addon prebuilt phổ biến: gói chính chứa `index.js` (loader
chọn binary theo nền tảng) và `index.d.ts`; mỗi nền tảng là một gói
`<name>-<target>` trong `optionalDependencies`. `publish` đẩy các gói nền tảng
trước, gói chính sau cùng.

| Target | Ghi chú |
| --- | --- |
| `linux-x64-gnu`, `linux-arm64-gnu` | glibc >= 2.28 (đổi bằng `--glibc`) |
| `linux-x64-musl`, `linux-arm64-musl` | Alpine |
| `darwin-x64`, `darwin-arm64` | |
| `darwin-universal` | gộp hai bản trên thành một file fat Mach-O (không cần `lipo`, chạy được trên mọi host) |
| `win32-x64`, `win32-arm64` | |
| `wasm32-wasi` | thử nghiệm, chạy qua emnapi — xem [examples/wasm](examples/wasm/README.md) |
| `wasm32-wasi-threads` | thử nghiệm, có thread: `Async` (thread pool), `ThreadsafeFunction`, chạy được trên Node.js và trình duyệt — xem [examples/wasm-threads](examples/wasm-threads/README.md) |

**Electron / host đổi tên trên Windows:** build với `--dynamic-host`
(`host_binding = .dynamic` trong `addAddon`). Addon sẽ tự tìm các hàm Node-API
trong process đang chạy lúc load thay vì import từ `node.exe` — tương đương
delay-load hook của node-gyp nhưng không cần import library. Thứ tự tìm trên
Windows: file thực thi → `node.dll`/`libnode.dll` → mọi module đã nạp; hàm nào
host không có sẽ báo lỗi rõ tên thay vì crash. CI nạp addon trong Electron thật
(main, renderer, utility process) trên Linux, macOS và Windows. Xem [examples/electron](examples/electron/README.md).

## Hiệu năng

`zig build bench` so sánh với C viết tay trên Node-API, napi-rs và JS thuần
(chi tiết và cách đọc: [bench/README.md](bench/README.md)). Tóm tắt trên
linux-x64, số lần gọi mỗi giây:

| | napi-zig | C (Node-API) | napi-rs |
| --- | ---: | ---: | ---: |
| `add(1, 2)` | 28.2M | 33.9M | 30.3M |
| `greet('napi-zig')` | 12.3M | 7.1M | 8.2M |
| `midpoint(a, b)` (object) | 2.5M | 2.7M | 2.1M |
| `counter.inc()` (method) | 17.9M | 19.3M | 19.3M |
| `sumBuffer(64 KiB)` (`@Vector`) | 584.5k | 383.5k | 162.4k |

Chi phí binding nằm trong khoảng ~20% so với C viết tay và ngang napi-rs, dù
napi-zig kiểm tra kiểu/khoảng giá trị của mọi đối số.

## Kiến trúc và bố cục repo

Thư viện chia thành các tầng, tầng trên chỉ phụ thuộc tầng dưới:

```
src/
  sys/       ABI thô của Node-API (bảng chữ ký viết tay + wrapper sinh tự động),
             tìm Node-API trong process (dynamic host binding) — cũng là module `napi-sys` độc lập
  core/      Env, Value, cấu hình, quy tắc đặt tên, allocator cho wasm đa luồng
  convert/   bộ chuyển đổi Zig <-> JS, phân nhánh theo @typeInfo tại comptime
  types/     Buffer, OwnedBuffer, TypedArray, BigInt, Date, Record, Map, Function, Iterator
  async/     Async(T) + AbortSignal, Promise/Deferred, ThreadsafeFunction, spawnDetached
  binding/   hàm Zig -> napi_callback, struct -> class, napi.module()
  typegen/   sinh .d.ts (mô hình comptime + tên tham số/doc từ std.zig.Ast)
  napi.zig   API công khai
build.zig    điểm vào của package; build/addon.zig = addAddon(), build/dev.zig = các bước dev
examples/    basic · class · async · buffer · electron · wasm · wasm-threads
             (mỗi ví dụ là một project độc lập: build.zig, src/lib.zig, test/, types/usage.ts)
tests/       runner Node.js, kiểm tra kiểu TypeScript, các addon "phải lỗi biên dịch"
bench/       benchmark so với C, napi-rs, JS thuần
cli/         @hunghg255/napi-zig-cli: new / build / artifacts / publish
tools/       gen_c_wrappers.py (sinh lại wrapper trong src/sys/sys.zig)
docs/API.md  API công khai: phần ổn định và phần thử nghiệm
vendor/      node-api-headers (header tham khảo + file .def cho Windows)
```

Muốn tìm một tính năng: `napi.Xxx` được re-export trong `src/napi.zig`, dòng
đó chỉ thẳng tới file cài đặt. Chi tiết từng file, interface và các quyết định
thiết kế: [ARCHITECTURE.md](ARCHITECTURE.md). Hướng dẫn đóng góp:
[CONTRIBUTING.md](CONTRIBUTING.md).

## Phát triển

```sh
npm install               # tuỳ chọn: TypeScript (kiểm tra .d.ts) và emnapi (test wasm)
zig build test            # tất cả: unit + lỗi biên dịch mong đợi + Node.js (2 kiểu binding) + wasm
zig build test-unit       # chỉ phần Zig
zig build test-node       # các ví dụ, import binding
zig build test-node-dynamic   # các ví dụ + electron, dynamic host binding
zig build test-wasm       # wasm và wasm-threads qua emnapi
zig build test-browser    # hai bản wasm trên Chromium headless (cần playwright)
zig build test-electron   # ví dụ electron trong Electron thật (cần gói electron; Linux: xvfb-run)
zig build bench           # benchmark
cd cli && npm test        # test CLI (scaffold, build, cross-compile, universal, publish dry-run)
python3 tools/gen_c_wrappers.py    # sau khi sửa bảng chữ ký trong src/sys/sys.zig
```

Xem [CONTRIBUTING.md](CONTRIBUTING.md) để biết quy ước commit/PR và cách thêm tính năng.

## Độ ổn định

Từ 1.0.0 dự án theo semantic versioning. [docs/API.md](docs/API.md) liệt kê
phần API **ổn định** (quy ước export, bảng ánh xạ kiểu, các kiểu `napi.*`,
`addAddon`, dynamic host binding, lệnh CLI) và phần **thử nghiệm** (WebAssembly,
`napi-sys`, API typegen). Lịch sử thay đổi: [CHANGELOG.md](CHANGELOG.md).

## Giới hạn hiện tại

- Cần Zig 0.17 (API `@typeInfo` và build system khác các bản cũ).
- `i64`/`u64` ngoài khoảng safe integer sẽ ném `RangeError` khi trả về — dùng `napi.BigInt` hoặc `i128`.
- Method của class cha không "mượn" được cho instance class con qua
  `Base.prototype.method.call(derived)` (V8 gắn mỗi native method với class định
  nghĩa nó); gọi trực tiếp trên instance thì bình thường.
- `Buffer`/`TypedArray` thường khi trả về được copy; dùng `OwnedBuffer` để zero-copy.
- `ExternalString` chỉ thật sự zero-copy khi host có Node-API 10 (Node.js >= 22.14)
  và addon khai báo `.napi_version = 10` hoặc dùng dynamic host binding; còn lại sẽ copy.
- WebAssembly đa luồng: không được `detach()` thread — dùng `napi.spawnDetached`;
  trên trình duyệt addon phải chạy trong Web Worker của trang cross-origin isolated.
- Electron: renderer chỉ `require` được addon khi `nodeIntegration: true`,
  `contextIsolation: false`, `sandbox: false`; nên nạp addon ở main/utility process.
- Zig 0.17.1 không auto-vectorize vòng lặp vô hướng; vòng lặp nóng trên buffer
  lớn nên viết bằng `@Vector` (xem `examples/buffer`, nhanh hơn ~6 lần).

## Lộ trình

Đã xong trong 1.2: Electron thật trong CI, thread pool cho `Async` trên
WebAssembly, test trên trình duyệt, `AsyncIterator` / `Symbol` / `WeakRef` /
`ExternalString`, sinh `.d.ts` theo đúng target.

Tiếp theo:

- Luồng hai chiều (`Writable`/duplex), backpressure cho `AsyncIterator`.
- Test wasm trên Firefox/WebKit; bản build wasm dùng thread pool cho cả `ThreadsafeFunction`.
- `napi.Value` có kiểu TypeScript tuỳ biến; generic class; getter/setter tĩnh.
- Kiểm thử trên Bun và Deno (cả hai đều cài đặt Node-API).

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
- **`napi.Async(T)`** runs work on the libuv pool and returns a `Promise<T>`
  (cancellable with an `AbortSignal`); **`napi.ThreadsafeFunction`** calls JS
  from any thread; **`napi.Promise` / `napi.Deferred`** work with JS promises
  from Zig; **`napi.Iterator`** / **`napi.AsyncIterator`** turn a Zig
  iterator into a JS (async) iterable; `napi.Symbol`, `napi.WeakRef` and
  zero-copy `napi.ExternalString` cover the rest of the value model,
- classes support computed properties (`napi_accessors`), inheritance by
  composition (`napi_extends`) and strong references (`napi.Reference`).

Quick start:

```sh
npx @hunghg255/napi-zig-cli new my-addon && cd my-addon
zig fetch --save=napi git+https://github.com/hunghg255/napi-zig#v1.2.0
npm install && npm run build && npm test
```

The build helper `napi.addAddon` produces `<name>.node` and an `index.d.ts`
generated from the same reflection - evaluated for the target being built, so
platform-specific addons get correct types from any host - and cross-compiles
to Linux (glibc/musl),
macOS (including universal binaries) and Windows from any host, with an
experimental WebAssembly target (single-threaded, or threaded with a pool for
`Async`; both tested in Node.js and Chromium). Addons built with dynamic host
binding are tested inside a real Electron. `@hunghg255/napi-zig-cli` scaffolds projects, builds
every target, lays out per-platform npm packages and publishes them
(`napi-zig publish --dry-run` to rehearse). Call overhead is within about
20% of hand-written C and on par with napi-rs ([benchmarks](bench/README.md)).

The public API and its stability guarantees are in [docs/API.md](docs/API.md);
changes are in [CHANGELOG.md](CHANGELOG.md).

See [ARCHITECTURE.md](ARCHITECTURE.md) for the design, the type mapping table
above, and [`examples/`](examples) (basic, class, async, buffer, electron, wasm,
wasm-threads) for every feature in use. [CONTRIBUTING.md](CONTRIBUTING.md)
explains the repository layout and how to run each test suite.

## License

MIT. Vendored Node-API headers: MIT, see `vendor/node-api-headers/LICENSE`.
