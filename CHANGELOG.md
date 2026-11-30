# Changelog

All notable changes to napi-zig are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project
follows [Semantic Versioning](https://semver.org/). `docs/API.md` defines
what the version number covers.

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
