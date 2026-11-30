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
| `src/c.zig` | The Node-API C ABI, declared by hand as a table of function types (`c.sig`) with generated call wrappers (no `@cImport`, so no C toolchain/header is needed). Also the dynamic host binding (`bindHost`). | config |
| `src/env.zig` | `Env`: thin wrapper around `napi_env` - status checking, throwing, primitives, per-env instance data. | c |
| `src/value.zig` | `Value`: an untyped JS value handle plus object/array/function helpers. `Ref` for persistent references. `This` marker. | c, env |
| `src/config.zig` | Build options (`typegen`, `napi_version`) and the root-overridable `allocator`. | - |
| `src/convert.zig` | The conversion engine: `fromJs(T, env, value, arena)`, `toJs(env, value)`, `isSupported(T)`. Pure comptime dispatch on `@typeInfo`. | c, env, value, types, class |
| `src/types.zig` | Wrapper types with custom conversions: `Buffer`, `OwnedBuffer`, `ArrayBuffer`, `TypedArray(T)`, `BigInt(T)`, `Date`, `Record(T)`, `Map(K, V)`, `Function(Signature)`. | c, env, value, convert |
| `src/function.zig` | `callback(fn, Self)` turns any Zig function or method into a `napi_callback`: argument decoding, injected parameters (`Env`, `Allocator`, `This`), per-call arena, error union -> JS exception. | convert, async |
| `src/class.zig` | `Class(T)`: struct -> JS class. Constructor from `init`, methods from pub fns, accessors from fields and `napi_accessors`, `napi_extends`, finalizer -> `deinit`. `Reference(T)`. | function, convert |
| `src/async.zig` | `Async(T)`: a task run on the libuv thread pool, surfaced as a `Promise<T>`; `AbortSignal` / `CancelToken` cancellation. | convert |
| `src/promise.zig` | `Promise(T)` (adopt and react to JS promises) and `Deferred(T)` (settle one by hand). | convert, value |
| `src/iterator.zig` | `Iterator(Iter)`: a Zig iterator as a JS iterable. | convert |
| `src/tsfn.zig` | `ThreadsafeFunction(Signature)`: call a JS callback from any thread; arguments are deep-copied per call. | convert |
| `src/module.zig` | `module(Root)`: exports `napi_register_module_v1` and registers every pub decl. | function, class, convert |
| `src/naming.zig` | Comptime `snake_case` -> `camelCase` mapping shared by runtime binding and typegen. | - |
| `src/typegen.zig` | `describe(Root)`: comptime model of the exports, built from the same predicates the runtime uses (`module.declKind`, `class.memberKind`, `function.paramKind`). `render`: prints it as `.d.ts`. | naming, convert, class, function, module |
| `src/typegen_source.zig` | `SourceInfo`: parameter names and doc comments recovered from the addon source with `std.zig.Ast` (reflection does not expose them). | - |
| `src/typegen_main.zig` | Host executable run by the build: `typegen <out.d.ts> [root.zig]`. | typegen |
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
pub const napi_ts = .{ .literal = "..." };     // what typegen prints; also .promise = T, .function = fn (...) R
pub fn napiAbandon(self: @This()) void         // optional: release a resource if the call is aborted

// function.zig
pub fn callback(comptime func: anytype, comptime Self: ?type) c.napi_callback
pub fn invoke(comptime func, comptime Self: ?type, env, info, arena) !Payload(func)
pub fn paramKind(comptime P: type, index, Self) ParamKind   // .js | .env | .allocator | .this | .self

// class.zig
pub fn isClass(comptime T: type) bool          // struct with fields (or init) and at least one pub fn
pub fn Class(comptime T: type) type            // .define(env), .unwrap(env, v), .wrapNew(env, T)

// module.zig
pub fn module(comptime Root: type) void        // call inside `comptime { ... }`

// typegen.zig
pub fn describe(comptime Root: type) []const Decl
pub fn render(w: *std.Io.Writer, decls: []const Decl, source: ?*const SourceInfo) !void
pub fn declarations(gpa, comptime Root: type, source: ?*const SourceInfo) ![]u8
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
   from the vendored `.def` files with `zig dlltool`. With
   `host_binding = .dynamic` nothing is imported at all: `c.bindHost()` looks
   every function up in the running process (`GetProcAddress` on the host
   executable / `dlsym`), which is what makes an addon independent of the
   host's file name (Electron).
6. **Typegen runs the same reflection on the host.** The addon root is compiled
   into a small host executable with the `napi` module in `typegen` mode (no
   exported symbols, no `napi_*` references); it prints the `.d.ts`.
7. **Multi-env safety.** No mutable globals for JS state: class constructors
   live in per-env instance data, so the addon works in worker threads.
8. **Type-safe unwrapping.** Every wrapped object carries one napi-zig type
   tag and a header pointing to a static `ClassInfo`; passing a foreign
   object where a class is expected is a `TypeError`, never a bad pointer
   cast.
9. **Inheritance is composition.** `napi_extends = Base` requires the struct
   to embed a `Base` field. `ClassInfo.parent` plus the field offset lets a
   derived instance be unwrapped as its base. Because V8 binds each native
   method to the class that defined it, a derived class gets its own copies
   of the inherited methods (unwrapping `this` as the base), and the JS
   prototype chain is linked so `instanceof`, statics and JS subclasses work.
10. **Pay for diagnostics on the failure path.** A conversion makes the one
    Node-API call that does the work; only if that fails does it ask for the
    value's type to build the error message. Synchronous calls allocate from
    a 1 KiB buffer on the native stack before touching the arena.
11. **Identity of instances.** A per-env map from native address to a weak
    reference makes `return self;` (a `*T`) resolve to the JS object that
    already wraps it.

## Lifetimes

| Thing | Lives until |
| --- | --- |
| Per-call arena (`Allocator` parameter, decoded strings/slices) | the return value has been converted; for `Async(T)`, until the promise settles |
| `napi.Value`, `napi.Function`, `Buffer.data` (borrowed JS memory) | the current native call returns |
| Class instance (`*T`) | the JS object is garbage collected (`deinit` is then called) |
| `ThreadsafeFunction` | every holder has called `release()` |
| `napi.Ref` | `deinit(env)` |

## Type mapping

| Zig | JS / TypeScript |
| --- | --- |
| `i8..i32`, `u8..u32`, `f32`, `f64` | `number` |
| `i64`, `u64`, `isize`, `usize` | `number` (checked: must be a safe integer; BigInt accepted as input) |
| `i128`, `u128`, `napi.BigInt(i64)`, `napi.BigInt(u64)` | `bigint` |
| `bool` / `void` | `boolean` / `undefined` (`void`) |
| `[]const u8`, `[:0]const u8`, `[]u8` | `string` (UTF-8) |
| `[]const T` | `T[]` |
| `[N]T` | `[T, T, ...]` (length checked) |
| tuple `struct { A, B }` | `[A, B]` |
| `?T` | `T \| null` (also accepts `undefined`) |
| plain `struct` | object / `interface` (fields with defaults are optional) |
| `struct` with pub fns | class |
| `enum` | string union `'a' \| 'b'` |
| `union(enum)` | `{ type: 'a', value: A } \| ...` |
| `napi.Buffer` / `napi.ArrayBuffer` / `napi.TypedArray(T)` | `Buffer` / `ArrayBuffer` / `Float64Array`... |
| `napi.OwnedBuffer` | `Buffer` (zero-copy result) |
| `napi.Date` | `Date` |
| `napi.Record(T)` / `napi.Map(K, V)` | `Record<string, T>` / `Map<K, V>` |
| `napi.Promise(T)` | `Promise<T>` (as input: any thenable or value) |
| `napi.Iterator(Iter)` | `IterableIterator<Item>` |
| `napi.AbortSignal` | `AbortSignal` |
| `*T` / `*const T` (class) | the class; as a result, the existing JS instance |
| `napi.Reference(T)` | the class |
| `napi.Function(fn (A, B) R)` | `(arg0: A, arg1: B) => R` |
| `napi.ThreadsafeFunction(fn (A, B) void)` | `(arg0: A, arg1: B) => void` |
| `napi.Async(T)` | `Promise<T>` |
| `napi.Value` | `unknown` |
| `E!T` | `T`, throws (`err.code` is the Zig error name) |

Injected parameters (`napi.Env`, `std.mem.Allocator`, `napi.This`, and a
method's `self`) do not consume JS arguments and do not appear in the `.d.ts`.

Names: `snake_case` functions, methods and fields are exposed as `camelCase`;
type names and `ALL_CAPS` constants are kept.

## Repository layout

```
build.zig, build.zig.zon     package + addAddon() build helper
src/                         the napi module
vendor/node-api-headers/     upstream headers + .def files (MIT)
examples/basic/              example addon + node:test suite (all features)
test/compile_errors/         addons that must fail to compile, with expected messages
test/wasm/                   WebAssembly fixture, emnapi loader and test
bench/                       napi-zig vs C vs napi-rs vs plain JS
cli/                         @napi-zig/cli: new / build / artifacts / publish
tools/gen_c_wrappers.py      regenerates the call wrappers in src/c.zig
docs/API.md                  public API: stable vs experimental
```
