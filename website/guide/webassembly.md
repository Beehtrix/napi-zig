# WebAssembly

The same Zig source builds for `wasm32-wasi` and runs under
[emnapi](https://github.com/toyobayashi/emnapi), which implements Node-API
in JavaScript. The result loads in Node.js, Bun and Deno on any OS and CPU,
and in browsers. Stable from 1.5.

There are two flavours:

| Target id (CLI) | Zig target | Threads | What works |
| --- | --- | --- | --- |
| `wasm32-wasi` | `wasm32-wasi` | no | everything without threads: functions, classes, objects, buffers, iterators, symbols, ... |
| `wasm32-wasi-threads` | `wasm32-wasi` + `atomics`, `bulk_memory` | yes (wasi-threads, shared memory) | also `napi.Async`, `ThreadsafeFunction`, `spawnDetached`, `spawnOnPool`, async iterators and streams |

## With the CLI

List the wasm targets in `napi.targets` (only if you want them: wasm
packages install on every platform):

```json
{ "napi": { "targets": ["linux-x64-gnu", "darwin-arm64", "win32-x64", "wasm32-wasi-threads"] } }
```

```sh
npx napi-zig build --target wasm32-wasi-threads
npx napi-zig artifacts
```

`build` writes `<name>.<target>.wasm` and an emnapi loader
`<name>.<target>.cjs`. `artifacts` makes a `<name>-<target>` package with no
`os`/`cpu` restriction that depends on `@emnapi/core` and `@emnapi/runtime`
(plus `@emnapi/wasi-threads` when threaded). The generated `index.js` tries
the native binary for the platform first, then `wasm32-wasi-threads`, then
`wasm32-wasi` - so wasm is a fallback (a platform or CPU without a native package), never a
replacement.

### Browsers and bundlers

Each wasm package also carries `<name>.<target>.browser.mjs`: an ES module
that fetches the `.wasm` with `new URL('./<file>.wasm', import.meta.url)`
(which webpack, Vite and Rollup turn into an asset), instantiates it on
import (top-level await) and exports `load(options)` for more instances.
The package's `exports` map sends Node.js, Bun and Deno (`node`) to the
CommonJS loader and browsers and bundlers (`browser`, `import`) to the ES
module. New projects have a `browser.mjs` re-exporting one wasm package;
`artifacts` points it at `wasm32-wasi` if listed, else at
`wasm32-wasi-threads`.

```js
import addon from 'my-addon' // in a browser or bundler: the wasm build
addon.sum(2, 3)
```

For the threaded flavour in a browser:

- the page must be **cross-origin isolated** (`Cross-Origin-Opener-Policy:
  same-origin` and `Cross-Origin-Embedder-Policy: require-corp`), or there
  is no `SharedArrayBuffer`;
- import the addon **in a Web Worker**: a threaded module sometimes has to
  wait, which a page's main thread may not do;
- threads are module workers (`<name>.<target>.browser-worker.mjs`).

The browser WASI is minimal (console, clocks, random bytes; no files): pass
a full one as `load({ wasi })` if the addon needs files. Tested in Chromium,
Firefox and WebKit without a bundler; esbuild does not understand
`new Worker(new URL(...))`, so the threaded flavour needs a bundler that
does.

## With `zig build`

`addAddon` produces `<name>.wasm` for a wasm target:

```sh
zig build -Dtarget=wasm32-wasi -Doptimize=small                                   # single-threaded
zig build -Dtarget=wasm32-wasi -Dcpu=baseline+atomics+bulk_memory -Doptimize=small # threaded
```

or set the target in `build.zig`, as `examples/wasm-threads` does:

```zig
const target = b.standardTargetOptions(.{ .default_target = .{
    .cpu_arch = .wasm32,
    .os_tag = .wasi,
    .cpu_features_add = std.Target.wasm.featureSet(&.{ .atomics, .bulk_memory }),
} });
```

The module imports Node-API from the `napi` import module and exports
`napi_register_wasm_v1`, `malloc` and `free`. `examples/wasm/load.cjs` is a
complete loader for the single-threaded flavour
(`npm install @emnapi/core @emnapi/runtime`):

```js
const addon = require('./load.cjs')('./my-addon.wasm')
```

and `examples/wasm-threads/load.cjs` + `worker.cjs` for the threaded one.
They are the reference loaders the CLI's loaders are generated from.

## Threads on WebAssembly

- `napi.Async`, `spawnOnPool` jobs and stream steps run on napi-zig's own
  bounded pool (4 threads by default; `pub const napi_wasm_pool_size` in
  the root file changes it). Each wasm thread is a JS worker.
- **Never `detach()` a thread** - a detached wasi thread frees its own
  stack. Use `napi.spawnDetached`, or `join()`.
- Memory bounds are fixed at link time (`wasm_initial_memory`,
  `wasm_max_memory` in `addAddon`; 32 MiB / 1 GiB by default). The loaders
  read them from the module.

## Limitations

| | |
| --- | --- |
| Single-threaded `wasm32-wasi` | no `std.Thread`, `Async`, `ThreadsafeFunction`, `spawnDetached`, `spawnOnPool` or streams; use the threaded target |
| Buffers are copies | native code gets a copy of a JS buffer's contents; what a call writes is copied back when it returns, but not later writes on either side |
| Error messages | a failed Node-API call reports only its status (`Node-API call failed (napi_invalid_arg)`) |
| Instances | each `load()` is an instance with its own memory: a worker that loads the addon shares no Zig globals with the main thread |
| Browsers | the threaded module needs a cross-origin isolated page and a Web Worker; `napi.Buffer` results need a `Buffer` polyfill |
| Deno | the reference loaders keep Deno's event loop alive with a timer while work is pending; your own loader needs the same |

The full list is in the [API reference](/reference/api#webassembly).
