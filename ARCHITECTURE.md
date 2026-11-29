# napi-zig architecture

napi-zig lets you write Node.js native addons as plain Zig. There is no macro
layer and no code generator for bindings: every binding is derived at compile
time from `@typeInfo` of the user's root module.

```
user code (plain Zig)            napi-zig (comptime)                Node.js
---------------------            ---------------------------        ----------------
pub fn sum(a: i32, b: i32) i32   module.zig   walk pub decls   -->  napi_register_module_v1
pub const Counter = struct {..}  function.zig fn  -> napi_callback
pub fn heavy() napi.Async(u64)   class.zig    struct -> napi_define_class + napi_wrap
                                 convert.zig  Zig <-> JS values
                                 async.zig    Async(T) -> Promise (libuv pool)
                                 tsfn.zig     ThreadsafeFunction(Args)
                                 typegen.zig  same reflection -> index.d.ts
```

## Module boundaries

| File | Responsibility | Depends on |
| --- | --- | --- |
| `src/c.zig` | Hand-written `extern` declarations of the Node-API C ABI (no `@cImport`, so no C toolchain/header is needed to compile an addon). | - |
| `src/env.zig` | `Env`: thin wrapper around `napi_env` - status checking, throwing, primitives, per-env instance data. | c |
| `src/value.zig` | `Value`: an untyped JS value handle plus object/array/function helpers. `Ref` for persistent references. | c, env |
| `src/convert.zig` | The conversion engine: `fromJs(T, env, value, arena)`, `toJs(env, value)`, `isSupported(T)`. Pure comptime dispatch on `@typeInfo`. | c, env, value, types, class |
| `src/types.zig` | Marker/wrapper types with custom conversions: `Buffer`, `ArrayBuffer`, `TypedArray(T)`, `BigInt`, `Callback(Args, Ret)`, `This`. | c, env, value |
| `src/function.zig` | `wrap(fn)` turns any Zig function into a `napi_callback`: argument decoding, injected parameters (`Env`, `Allocator`, `This`), per-call arena, error union -> JS exception. | convert, async |
| `src/class.zig` | `Class(T)`: struct -> JS class. Constructor from `init`, methods from pub fns, accessors from fields, finalizer -> `deinit`. Type-tagged unwrap. | function, convert |
| `src/async.zig` | `Async(T)`: a task run on the libuv thread pool, surfaced as a `Promise<T>`. | convert |
| `src/tsfn.zig` | `ThreadsafeFunction(Args)`: call a JS callback from any thread. | convert |
| `src/module.zig` | `module(Root)`: exports `napi_register_module_v1` and registers every pub decl. | function, class, convert |
| `src/naming.zig` | Comptime `snake_case` -> `camelCase` mapping shared by runtime binding and typegen. | - |
| `src/typegen.zig` | Comptime `.d.ts` text generation from the same reflection (`declarations(Root)`). | naming, types (type identity only) |
| `src/typegen_main.zig` | Host executable: writes `declarations(@import("addon"))` to a file, enriching it with parameter names and doc comments recovered from the addon source via `std.zig.Ast`. | typegen |
| `build.zig` | Exposes the `napi` module and the public build helper `addAddon`. | - |

### Key interfaces

```zig
// convert.zig
pub fn fromJs(comptime T: type, env: Env, v: c.napi_value, arena: Allocator) Error!T
pub fn toJs(env: Env, value: anytype) Error!c.napi_value
pub fn isSupported(comptime T: type) bool

// custom conversions: any struct/union/enum may opt in by declaring
pub fn fromNapi(env: Env, v: c.napi_value, arena: Allocator) Error!@This()
pub fn toNapi(self: @This(), env: Env) Error!c.napi_value
pub const napi_ts_type: []const u8 = "...";   // what typegen prints

// function.zig
pub fn wrap(comptime func: anytype) c.napi_callback

// class.zig
pub fn isClass(comptime T: type) bool          // struct with at least one pub fn
pub fn Class(comptime T: type) type            // .define(env), .unwrap(env, v), .wrapNew(env, T)

// module.zig
pub fn module(comptime Root: type) void        // call inside `comptime { ... }`

// typegen.zig
pub fn declarations(comptime Root: type) []const u8
```

## Design decisions

1. **Reflection, not macros.** `napi.module(@This())` iterates the pub decls of
   the root file. Functions become JS functions, structs with pub fns become
   classes, plain structs/enums become TypeScript `interface`/union types, other
   values become constants.
2. **Explicit allocation.** A function that needs memory asks for a
   `std.mem.Allocator` parameter. It receives a per-call arena that is released
   after the return value has been converted to JS, so `![]u8` results never
   leak. For `Async(T)` the arena is handed over to the task and lives until the
   promise settles.
3. **Errors are values.** Error unions map to JS exceptions (`err.code` is the
   Zig error name). `env.throw*()` returns `error.PendingException` so custom
   messages compose with `try`.
4. **No C toolchain needed.** The C ABI is declared in Zig. The Node-API headers
   are vendored only for reference and for the Windows `.def` files.
5. **Late symbol binding.** `.node` files leave `napi_*` undefined on ELF/Mach-O
   (resolved from the host process). On Windows an import library is generated
   from the vendored `.def` files with `zig dlltool`.
6. **Typegen runs the same reflection on the host.** The addon root is compiled
   into a small host executable with the `napi` module in `typegen` mode (no
   exported symbols, no `napi_*` references); it prints the `.d.ts`.
7. **Multi-env safety.** No mutable globals for JS state: class constructors
   live in per-env instance data, so the addon works in worker threads.

## Type mapping

| Zig | JS / TypeScript |
| --- | --- |
| `i8..i32`, `u8..u32`, `f32`, `f64` | `number` |
| `i64`, `u64`, `isize`, `usize` | `number` (checked: must be a safe integer; BigInt accepted as input) |
| `i128`, `u128`, `napi.BigInt` | `bigint` |
| `bool` / `void` | `boolean` / `undefined` (`void`) |
| `[]const u8`, `[:0]const u8`, `[]u8` | `string` (UTF-8) |
| `[]const T`, `[N]T` | `T[]` |
| tuple `struct { A, B }` | `[A, B]` |
| `?T` | `T \| null` (also accepts `undefined`) |
| plain `struct` | object / `interface` (fields with defaults are optional) |
| `struct` with pub fns | class |
| `enum` | string union `'a' \| 'b'` |
| `union(enum)` | `{ type: 'a', value: A } \| ...` |
| `napi.Buffer` / `napi.ArrayBuffer` / `napi.TypedArray(T)` | `Buffer` / `ArrayBuffer` / `Float64Array`... |
| `napi.Callback(Args, Ret)` | `(...args) => Ret` |
| `napi.ThreadsafeFunction(Args)` | `(...args) => void` |
| `napi.Async(T)` | `Promise<T>` |
| `napi.Value` | `unknown` |
| `E!T` | `T`, throws |

## Repository layout

```
build.zig, build.zig.zon     package + addAddon() build helper
src/                         the napi module
vendor/node-api-headers/     upstream headers + .def files (MIT)
examples/basic/              example addon + node:test suite (all features)
cli/                         @napi-zig/cli: new / build / artifacts (npm layout)
```
