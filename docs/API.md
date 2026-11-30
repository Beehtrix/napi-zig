# API reference and stability

napi-zig follows semantic versioning from 1.0.0. This page lists the public
surface and says, for each part, whether it is **stable** (changes only in a
major release) or **experimental** (may change in a minor release; pin the
exact version if you depend on it).

Anything not listed here - in particular everything reachable only through
file imports such as `@import("binding/class.zig")`, the layout of instance boxes,
and the `napi.config`/`napi.typegen`/`napi.convert` namespaces beyond the
functions named below - is internal.

## Stable

1.4 promoted the additions of 1.3 - `Sink`, `Duplex`, `AsyncIterator`
read-ahead, `Bytes`, `spawnOnPool`, `Typed`, generic classes, static
accessors, and Bun and Deno as runtimes - after a release of green CI on
Linux, macOS and Windows. What 1.4 adds on top of them is listed under
[Experimental](#experimental).

### Registration and conventions

| API | Notes |
| --- | --- |
| `napi.module(@This())` | Registers the pub declarations of the root file. Call once, in a `comptime` block. |
| pub `fn` | Exported as a JS function. `snake_case` names become `camelCase`. |
| pub `struct` with fields and a pub fn | Exported as a class: `init` is the constructor, `deinit(self)` / `deinit(self, env)` the finalizer, pub fns are methods (static when they take no `self`), fields are properties (read-only if the type holds pointers, hidden if the name starts with `_`). |
| pub plain `struct`, `enum`, `union(enum)` | Type-only: appear in the `.d.ts` as `interface` / string union / discriminated union. |
| other pub values | Exported as constants. |
| `pub const napi_kind = .object` / `.class` | Overrides the class heuristic for a struct. |
| `pub const napi_accessors = .{ .name = .{ .get = f, .set = g } }` | Computed properties of a class. |
| `pub const napi_extends = Base` | Inheritance by composition (the struct must embed exactly one `Base` field). |
| `pub const napi_static_accessors = .{ .name = .{ .get = f, .set = g } }` | Static properties of a class: `get` takes no JS argument, `set` one; `static` / `static readonly` in the `.d.ts`. (1.3) |
| Generic classes | An exported instantiation of a type function (`pub const IntStack = Stack(i32);`) is a class named after its declaration, in JS and in the `.d.ts`, with parameter names and docs from the type function; a second export of the same instantiation is `export declare const B: typeof A` / `export type B = A`. The shared `interface Stack<T>` (1.4) is experimental, see below. (1.3) |
| `pub const napi_allocator: std.mem.Allocator` (root file) | Replaces the allocator napi-zig uses internally. |
| declarations named `napi_*` | Reserved for napi-zig; never exported. |

### Injected parameters

`napi.Env`, `std.mem.Allocator` (per-call arena), `napi.This`, and a method's
`self` (`T`, `*T`, `*const T`). They consume no JS argument.

### Type mapping

The table in [ARCHITECTURE.md](../ARCHITECTURE.md#type-mapping) is the
contract: the JS/TypeScript type each Zig type maps to, including the error
behaviour (`TypeError` for wrong types, `RangeError` for out-of-range
numbers, `err.code` = Zig error name for error unions).

### Types and functions

| API | Notes |
| --- | --- |
| `napi.Env` | `throw(kind, fmt, args)`, `throwValue`, `throwZigError`, `createZigError`, `takeException`, `isExceptionPending`, `check(status)`, `getUndefined/getNull/getGlobal`, `createString/createObject/createArray`, `typeOf`, `addCleanupHook/removeCleanupHook`, `raw` |
| `napi.Error`, `napi.ErrorKind` | `error{ PendingException, OutOfMemory }`; `.@"error"`, `.type_error`, `.range_error` |
| `napi.Value` | `from`, `as`, `typeOf`, `isNullish`, `isArray`, `get/set/has`, `at/setAt/len`, `call`, `ref`; fields `env`, `raw` |
| `napi.Ref` | `get(env)`, `deinit(env)` |
| `napi.This` | field `value` |
| `napi.Buffer`, `napi.ArrayBuffer`, `napi.TypedArray(T)` | field `data`; zero-copy as input, copied as output |
| `napi.OwnedBuffer` | fields `data`, `allocator`; zero-copy output |
| `napi.BigInt(i64 \| u64)` | field `value` |
| `napi.Date` | field `ms`; `seconds()`, `fromSeconds()` |
| `napi.Record(T)`, `napi.Map(K, V)` | field `entries` (`Entry{ key, value }`); `Record.get(key)` |
| `napi.Function(fn (...) R)` | `call(args)`, `callAlloc(arena, args)`, `value()` |
| `napi.Async(T)` | `spawn(work_fn, args)`, `cancelOn(signal)`; work functions may take leading `std.mem.Allocator` and `napi.CancelToken` parameters |
| `napi.AbortSignal`, `napi.CancelToken` | `isAborted()`; `isCancelled()` |
| `napi.Promise(T)`, `napi.Deferred(T)` | `then(ctx, on_resolved, on_rejected)`; `init(env)`, `promise()`, `resolve`, `reject`, `rejectValue` |
| `napi.ThreadsafeFunction(fn (...) void)` | `call`, `callBlocking`, `acquire`, `release`, `abort`, `ref`, `unref` |
| `napi.Reference(T)` | fields `ptr`, `ref`; `deinit(env)` |
| `napi.Iterator(Iter)` | field `state`; `Iter.next(*Iter[, Allocator]) ?Item` or `!?Item`, optional `Iter.deinit` |
| `napi.AsyncIterator(Iter)` | fields `state`, `read_ahead` (1.3, default 0); same `Iter` contract as `Iterator`, but `next` runs on the thread pool and JS receives an `AsyncIterableIterator<Item>` (`for await`, `Readable.from`, `ReadableStream.from`). Calls are serialized; `return()` ends the iteration; `deinit` runs on the JS thread (from 1.3). With `read_ahead = n` the producer runs up to `n` items ahead of the consumer and pauses when the buffer is full. (1.2) |
| `napi.Sink(S)` | Fields `state`, `high_water_mark` (default 1). `S.write(self, [Allocator,] chunk) !void` on the thread pool, optional `close(self, [Allocator]) !void`, `abort(self) void`, `deinit(self) void`. A `WritableStream<Chunk>` in JS; `Writable.fromWeb` for a Node.js stream. (1.3) |
| `napi.Duplex(D)` | Fields `state`, `writable_high_water_mark`, `readable_high_water_mark` (default 1). `write` / `close` as for `Sink`, plus `next(self, [Allocator]) !?Out` (`null`: nothing until the next write; after `close`, the end). `{ readable: ReadableStream<Out>; writable: WritableStream<In> }` in JS. A write runs once the output of the last one has been read; an error, abort or cancel on one side ends both. The concurrent mode (`napi_duplex = .concurrent`, 1.4) is experimental, see below. (1.3) |
| `napi.Bytes` | Field `data`: bytes copied from a string, typed array or `ArrayBuffer` into the call's arena; a `Uint8Array` as a result. (1.3) |
| `napi.Typed(T, "ts")` | Converted like `T`, spelled `ts` in the `.d.ts`; a pub constant of the root becomes `export type Name = ts`. (1.3) |
| `napi.Symbol` | `create(env, ?description)`, `forKey(env, key)`, `wellKnown(env, .iterator \| .async_iterator \| ...)`, `description(arena)`, `value()`; maps to `symbol` (1.2) |
| `napi.WeakRef` | `init(value)`, `deref(env) ?Value`, `deinit(env)`; as a parameter it accepts an object or function without keeping it alive; maps to `object` (1.2) |
| `napi.ExternalString(u8 \| u16)` | fields `data`, `allocator`; `supported()`. Latin-1 / UTF-16 result shared with the engine via Node-API 10 (`.napi_version = 10`, or dynamic binding on a host that has it), copied otherwise; maps to `string` (1.2) |
| `Value.getProperty / setProperty / hasProperty` | property access with a key of any convertible type, e.g. a `napi.Symbol` (1.2) |
| `napi.spawnDetached(f, args)`, `napi.thread_config` | Portable fire-and-forget threads; spawn options for threads you join yourself (1.1) |
| `napi.spawnOnPool(env, func, args)` | A fire-and-forget job on the `Async` pool (libuv natively, napi-zig's pool on threaded wasm). (1.3) |
| `napi.fromJs`, `napi.toJs`, `napi.jsName`, `napi.allocator` | Manual conversion, the name mapping, the internal allocator |
| custom conversion hooks | `fromNapi(env, raw, arena)`, `toNapi(self, env)`, `napi_ts = .{ .literal = "..." }` on your own types |

### Build API (`build.zig`)

| API | Notes |
| --- | --- |
| `napi.addAddon(b, options)` | Options: `name`, `root_source_file`, `target`, `optimize`, `napi`, `imports`, `dts`, `napi_version`, `host_binding`, `link_libc`, `strip` |
| `*Addon` | Fields `lib`, `module`, `napi_module`, `node_file`, `node_file_name`, `dts_file`, `dts_file_name`; `install(b)`, `installTo(b, step, dir)` |
| `HostBinding` | `.import` (default): the functions are imported by name and bound by the loader (on Windows delay-loaded from 1.4, see below). `.dynamic`: Node-API is located in the running process at load time (executable, `node.dll` / `libnode.dll`, module scan), so the addon works under any host executable name. The full test suite runs in both modes on Linux, macOS and Windows in CI, including loading from a renamed copy of the host. From 1.2 CI also loads the dynamically bound addon inside a real Electron (main, renderer and utility process) on all three systems. |
| Modules | `napi`, and `napi-sys` importable from an addon as `@import("napi-sys")` (the module exists from 1.1; its contents are experimental, see below) |
| Outputs | `<name>.node` and `index.d.ts` in the install prefix. The declarations describe the addon **as built for `target`** (from 1.2 the type model is computed for the target, not the build machine), so target-specific root files and target-dependent signatures are supported. |
| Targets | `x86_64`/`aarch64` on `linux-gnu`, `linux-musl`, `macos`, `windows-gnu`; `arm-linux-gnueabihf`; `x86-windows-gnu` |

### CLI (`@hunghg255/napi-zig-cli`)

Commands `new`, `build`, `artifacts`, `publish`, `targets` and their flags as
printed by `napi-zig help`; the `napi` section of `package.json` (`name`,
`targets`, `dts`); output naming `<name>.<target>.node`; the target ids
listed by `napi-zig targets` (except those marked experimental); the
`npm/<target>/` package layout; the `NAPI_ZIG_ZIG` and `NAPI_ZIG_NPM`
environment variables.

## Experimental

| API | Why |
| --- | --- |
| Concurrent duplex: `pub const napi_duplex = .concurrent;` in `D`, `napi.DuplexMode` (1.4) | Socket-style `napi.Duplex`: a read step and a write/close step run at the same time (the value synchronizes what they share), `next` may block and `null` ends the readable side, `close` is a half-close; `readable_high_water_mark` defaults to 0 (read on demand); on teardown (error, abort, cancel) `abort(self)` runs at once on the JS thread and must wake blocked calls. A step that waits keeps its stream and a pool thread until it returns. New; the threading contract may be refined. |
| Generic interfaces in the `.d.ts` (1.4) | Instantiations of a type function also get `export interface Stack<T>` (the instance members every instantiation agrees on, in terms of the type parameters) and `implements Stack<...>`. Type arguments are recognized by name in member signatures, so which members are included may be refined. |
| Delay-loaded import binding on Windows (1.4) | `.import` addons for Windows import nothing from their host: each function is resolved on first use from the executable (`node.exe`, `bun.exe`, `deno.exe`, ...) or `node.dll` / `libnode.dll`, so they load in Bun, Deno and renamed hosts. Checked by inspecting cross-compiled PE images and in CI on Windows; `AddonOptions.delay_load` runs the same path elsewhere (a testing aid). |
| Threaded WebAssembly: `wasm32-wasi` with `atomics` (`wasm32-wasi-threads` in the CLI), `wasm_initial_memory` / `wasm_max_memory` | New in 1.1; pool in 1.2. `Async`, `ThreadsafeFunction`, `spawnDetached`, `spawnOnPool` and the streams work; `Async` (and from 1.3 `spawnOnPool` jobs and stream steps) runs on a bounded pool (`pub const napi_wasm_pool_size`, default 4). Tested on Node.js, Bun and Deno and in headless Chromium, Firefox and WebKit. See [examples/wasm-threads](../examples/wasm-threads/README.md). |
| `HostLookup` / `host_lookup = .scan` | A testing aid for the module-scan fallback. |
| `wasm32-wasi` target (`addAddon` and the CLI's `wasm32-wasi` id) | Depends on emnapi's contract; single-threaded, so no `Async`/`ThreadsafeFunction`. See [examples/wasm/README.md](../examples/wasm/README.md). |
| `napi.sys` / the `napi-sys` module (raw Node-API declarations, `sig`, `bindHost`, `hostSource`, `isAvailable`); `napi.c` is the 1.0 alias | Mirrors the C API; grows with it, and signatures may gain precision (e.g. optional pointers). |
| `napi.Class(T)` (`define`, `defineIn`, `unwrap`, `wrapNew`, `existing`) | Escape hatch for manual class handling (`defineIn(env, Root)` is the naming-aware `define`, 1.3); the automatic path is the stable one. |
| `napi.typegen` (`describe`, `render`, `declarations`, `SourceInfo`) | The generated `.d.ts` *content* for stable features is stable; this Zig API for producing it is not. |
| `napi.convert` (`canConvert`, `problem`, `isSupported`, ...) | Introspection helpers used by the framework itself. |
| `napiAbandon(self, env)` hook | Resource release for arguments of aborted calls. |
| Programmatic CLI API (`import { build } from '@hunghg255/napi-zig-cli'`) | Provided for build scripts; option names may be refined. |
| `darwin-universal` target id | The file format is standard; the loader lookup order may change. |

## Runtimes

napi-zig addons are Node-API addons; where Node-API is, they load.

| Runtime | Status | What is tested | Known gaps |
| --- | --- | --- | --- |
| Node.js >= 18.17 | stable | every example, both host bindings, release modes; Linux, macOS, Windows | - |
| Electron | stable | the Electron example (dynamic host binding) in the main process, a renderer and a utility process; Linux, macOS, Windows | the renderer needs Node integration without context isolation or sandbox |
| Bun | stable (from 1.4; experimental in 1.3) | `zig build test-bun`: every native example with both host bindings (plus the delay-loaded variant off Windows) and both wasm examples, through `bun test` (the same `node:test` suites); Linux, macOS, Windows | Native methods are called with any `this` (napi-zig checks the type tag itself, so borrowing a base class method for a derived instance works). Conservative stack scanning can keep an object - and so its `deinit` - alive while a stack slot still points to it. `node:wasi` lacks `initialize` (the example loaders supply it). Windows import binding works from 1.4 (delay-loaded); 1.3 needed dynamic host binding there. |
| Deno 2 | stable (from 1.4; experimental in 1.3) | `zig build test-deno`, as for Bun, through `deno test`; Linux, macOS, Windows | Native methods are called with any `this` (as for Bun). `napi_get_node_version` reports the release `"Deno"`. Calling a class constructor without `new` reports `undefined` as `new.target` (napi-zig throws the usual `TypeError`). Windows import binding as for Bun. |
| WebAssembly through emnapi | experimental | Node.js, Bun and Deno (`test-wasm`, `test-bun`, `test-deno`); Chromium, Firefox and WebKit (`test-browser`, all three required in CI from 1.4) | see the WebAssembly rows above; method receivers are checked by napi-zig |

Every Node-API function napi-zig declares is exported by Bun 1.4 and Deno
2.9 on Linux; with dynamic host binding a function a host lacks fails with
an error naming it, and `napi.sys.isAvailable(name)` tells beforehand.

## Supported versions

- Zig 0.17.x. Zig's reflection and build APIs changed substantially in 0.17
  and may change again; each napi-zig minor release names the Zig version it
  targets.
- Node.js 18.17 and later (Node-API version 8). Bun 1.4 and Deno 2 (stable
  from napi-zig 1.4).
