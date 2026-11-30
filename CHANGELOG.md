# Changelog

All notable changes to napi-zig are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project
follows [Semantic Versioning](https://semver.org/). `docs/API.md` defines
what the version number covers.

## [1.3.0]

### Added
- **Bun and Deno** (experimental): `zig build test-bun` / `test-deno` run
  every example suite - native with both host bindings, and both wasm
  examples - under the runtime's own `node:test` runner
  (`tests/runtime.mjs`; skipped when the runtime is absent), and a CI job
  runs them on Linux, macOS and Windows. A support matrix with the known
  differences is in `docs/API.md`.
- **`napi.Sink(S)`**: a Zig value with `write` (optional `close`, `abort`,
  `deinit`) as a `WritableStream`; writes run on the thread pool one at a
  time, `high_water_mark` bounds the queue. (Experimental.)
- **`napi.Duplex(D)`**: `write` plus `next` as a `{ readable, writable }`
  pair for `pipeThrough` / `Duplex.fromWeb`; a slow reader holds back the
  writer, and errors, abort and cancel cross over. (Experimental.)
- **Read-ahead for `napi.AsyncIterator`**: `.read_ahead = n` lets the
  producer run up to `n` items ahead in a bounded buffer and pause when
  it is full. (Experimental.)
- `napi.Bytes`: owned bytes from a string, typed array or `ArrayBuffer`.
- `napi.spawnOnPool(env, func, args)`: a fire-and-forget job on the
  `Async` pool - on threaded wasm, `ThreadsafeFunction` jobs no longer
  need a Web Worker each.
- **`napi.Typed(T, "ts type")`**: custom TypeScript types for
  `napi.Value` and any other convertible type; exported, a type alias.
- **Generic classes**: exported instantiations of a type function are
  classes named after their declaration (`pub const IntStack =
  Stack(i32);`), with parameter names and docs from the type function.
- **Static getters and setters**: `pub const napi_static_accessors`.
- Browser tests on **Firefox and WebKit** besides Chromium
  (`NAPI_ZIG_BROWSERS` picks); CI runs all three.
- The wasm examples run their streams and pooled jobs in Node.js and in
  the browser.

### Changed
- `AsyncIterator` steps are scheduled from the JS thread: concurrent
  `next()` calls queue instead of spinning on pool threads, and `deinit`
  always runs on the JS thread.
- Class methods check their receiver's type tag on hosts that call native
  methods with any `this` (Bun, Deno, emnapi); Node.js and Electron keep
  relying on V8's own check.
- Class constructors and error messages use the class's export name.

### Fixed
- A class constructor called without `new` under Deno wrapped `this`
  (Deno reports `undefined` as `new.target`); it now throws a `TypeError`.
- `ArrayBuffer` / `TypedArray` results were empty on WebAssembly (emnapi
  keeps their contents outside wasm memory; they are synced now).
- The wasm loaders work with Bun's `node:wasi` (no `initialize`).
- `tests/browser/run.mjs` no longer hangs when a browser fails to launch.
- A class exported under another name than its struct's
  (`pub const Public = Impl;`) was declared as `class Impl` in the
  `.d.ts`, which does not match the export; it is `class Public` now.

## [1.2.0]

### Added
- **`napi.AsyncIterator(Iter)`**: a Zig iterator whose `next` runs on the
  thread pool, consumed with `for await`; it also feeds
  `stream.Readable.from` and `ReadableStream.from`.
- **`napi.Symbol`** (create, `Symbol.for`, description, well-known symbols)
  and `Value.getProperty` / `setProperty` / `hasProperty` for keys of any
  type.
- **`napi.WeakRef`**: a weak reference whose `deref()` yields `?Value`.
- **`napi.ExternalString(u8 | u16)`**: Latin-1 / UTF-16 string results
  shared with the engine through Node-API 10, copied where that is not
  available.
- **A thread pool for `Async` on threaded WebAssembly** (bounded,
  `pub const napi_wasm_pool_size`, default 4); tasks cancelled while queued
  never run.
- Browser tests: both WebAssembly examples run in headless Chromium
  (`zig build test-browser`), the threaded one in a worker of a
  cross-origin isolated page.
- Electron tests: the Electron example is loaded in the main process, a
  renderer and a utility process of a real Electron on Linux, macOS and
  Windows (`zig build test-electron`).

### Changed
- **TypeScript declarations are generated for the addon's target** instead
  of the build machine: the type model is computed inside an object file
  compiled for the target and read back by a host tool. Root files with
  platform-specific code, signatures that depend on the target, and
  `imports` that pin a target now work, and cross-compiled addons get the
  types of the platform they are built for.
- On threaded WebAssembly `Async` no longer starts one thread per task.

### Fixed
- A malformed line in the generated `node.def` (the Windows import library
  lacked `node_api_create_property_key_utf8`).

## [1.1.1]

### Changed
- Releases are published with npm Trusted Publishing (OIDC) from
  `release.yml`; no npm token is stored in the repository.
- The Release workflow can be started by hand and creates the tag itself.

## [1.1.0]

### Added
- **Threads on WebAssembly.** Targeting `wasm32-wasi` with the `atomics`
  feature (CLI target `wasm32-wasi-threads`) builds a threaded module in
  which `napi.Async`, `napi.ThreadsafeFunction` and `std.Thread` work, with
  an emnapi loader in `examples/wasm-threads`. Experimental.
- `napi.spawnDetached(func, args)`: fire-and-forget threads that are also
  safe on wasi-threads, and `napi.thread_config` for threads you join.
- **`napi-sys` module**: the raw Node-API declarations, importable on their
  own (`@import("napi-sys")`) and exposed as `napi.sys`.
- Dynamic host binding finds Node-API in any loaded module of the process
  (`K32EnumProcessModules` fallback), reports where it was found
  (`sys.hostSource()`), and turns a function the host lacks into an error
  that names it instead of a crash.
- `examples/buffer` shows explicit SIMD for hot loops over large buffers;
  the benchmark's 64 KiB buffer workload is now 1.5x faster than
  auto-vectorized C.
- Community files: `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`,
  issue and pull request templates, `CODEOWNERS`, `.editorconfig`.

### Changed
- **The CLI is published as `@hunghg255/napi-zig-cli`** (the `@napi-zig`
  scope is not available on npm). The command is still `napi-zig`;
  generated projects depend on the new name. Earlier entries keep the old
  name; it was never published.
- **Repository layout.** The library is organised in layers under `src/`
  (`sys`, `core`, `convert`, `types`, `async`, `binding`, `typegen`); the
  build helper moved to `build/addon.zig`; the single showcase example was
  split into `basic`, `class`, `async`, `buffer`, `electron`, `wasm` and
  `wasm-threads`; shared test tooling lives in `tests/`. Nothing changes for
  users: `@import("napi")`, `napi.addAddon` and the CLI are as in 1.0.
- `host_binding = .dynamic` is now part of the stable API.
- `napi.Buffer` parameters cost one Node-API call instead of two.

### Deprecated
- `napi.c` is now an alias of `napi.sys`. It keeps working.

### Migration notes
- Code that imported napi-zig's source files by path (never part of the
  public API) must follow the new paths, e.g. `src/c.zig` is now
  `src/sys/sys.zig`.
- The optional development dependencies moved from `examples/basic` and
  `test/wasm` to one `package.json` at the repository root: run
  `npm install` there.

## [1.0.0]

First stable release. The 0.x entries below were development milestones on
the way here and were not published separately.

### Added
- `docs/API.md`: the public API, split into stable and experimental parts.
- Benchmarks against hand-written C, napi-rs and plain JS (`zig build bench`).
- npm metadata for `@napi-zig/cli`, a programmatic entry point, and release
  workflows. The Zig package is consumed with
  `zig fetch --save=napi git+https://github.com/hunghg255/napi-zig#v1.0.0`.

### Changed
- Conversions take one Node-API call on the success path; short strings are
  read through a stack buffer; synchronous calls allocate from the native
  stack first. Call overhead is now within about 20% of hand-written C.
- The repository's development build steps are skipped when napi-zig is used
  as a dependency.

## [0.4.0]

### Added
- `host_binding = .dynamic`: Node-API functions are resolved in the host
  process at load time, so addons work under Electron and renamed hosts
  without a Windows import library.
- Experimental `wasm32-wasi` target for emnapi.
- CLI: `publish` (with `--dry-run`), `darwin-universal` binaries (fat Mach-O
  written directly, no `lipo` needed), `wasm32-wasi`, `--dynamic-host`.
- GitHub Actions workflows for this repository and for generated projects.

### Changed
- `src/c.zig` is now a signature table plus generated call wrappers
  (`tools/gen_c_wrappers.py`).

### Fixed
- Instance boxes on 32-bit targets, where the header could be laid out
  after the value.

## [0.3.0]

### Added
- `napi_accessors`: computed properties with getters and setters.
- `napi_extends`: class inheritance by composition, with a real JS prototype
  chain.
- Returning `*T` yields the existing JS object; `napi.Reference(T)` keeps an
  instance alive from Zig; `deinit` may take a `napi.Env`.
- `napi.Iterator(Iter)`: Zig iterators as lazy JS iterables.
- `Async(T).cancelOn(signal)` with `napi.AbortSignal` and `napi.CancelToken`.
- `Env.addCleanupHook` / `removeCleanupHook`.

## [0.2.0]

### Added
- `napi.OwnedBuffer` (zero-copy output), `napi.Date`, `napi.Record(T)`,
  `napi.Map(K, V)`.
- `napi.Promise(T)` (accepts promises, thenables and plain values; `then`)
  and `napi.Deferred(T)`.
- Compile errors for unsupported signatures name the exported function or
  method and the offending type.
- Unit test checking every declared Node-API symbol against the upstream
  `.def` file.

## [0.1.0]

### Added
- Core: comptime-derived bindings for functions, classes, structs, enums,
  tagged unions, tuples, optionals, slices, strings, buffers and typed
  arrays; error unions as JS exceptions.
- `napi.Async(T)` and `napi.ThreadsafeFunction`.
- `addAddon` build helper with cross-compilation and TypeScript declaration
  generation (parameter names and doc comments recovered from the source).
- `@napi-zig/cli`: `new`, `build`, `artifacts`.
