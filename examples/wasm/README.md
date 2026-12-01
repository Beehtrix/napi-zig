# WebAssembly target

`napi.addAddon` accepts `wasm32-wasi` as a target and then produces
`<name>.wasm` instead of `<name>.node`:

    zig build -Dtarget=wasm32-wasi -Doptimize=small

The module imports the Node-API functions from the `napi` import module and
exports `napi_register_wasm_v1`, `malloc` and `free` - the contract of
[emnapi](https://github.com/toyobayashi/emnapi), which implements Node-API on
top of a JS engine. `load.cjs` in this directory is a complete loader:

    npm install @emnapi/core @emnapi/runtime

    const addon = require('./load.cjs')('./my-addon.wasm')

Stable from napi-zig 1.5. What is tested (`zig build test-wasm`, and under
Bun and Deno with `test-bun` / `test-deno`): this example, and the full
suites of the native `basic`, `class` and `buffer` examples run against
`wasm32-wasi` builds of the same sources through this loader - functions,
strings, structs, enums, unions, errors, callbacks, `Date` / `Record` /
`Map` / `BigInt`, iterators, symbols, weak references, external strings,
classes with accessors, inheritance and generics, buffers and typed arrays,
the generated `.d.ts`, loading in worker threads and from a renamed
`node`. The `async` example's suite runs against `wasm32-wasi-threads`, see
[../wasm-threads](../wasm-threads/README.md).

Limitations:

- single-threaded: no `std.Thread`, `napi.Async`, `napi.ThreadsafeFunction`
  or streams. For those, build the threaded flavour;
- emnapi gives native code a **copy** of a JS buffer's contents in wasm
  memory: napi-zig copies what a call wrote into a `Buffer`, `ArrayBuffer`
  or `TypedArray` argument back when the call returns (from 1.5), but a
  pointer kept past the call sees no later JS writes, and JS sees none of
  its later Zig writes;
- the two Node-API functions emnapi implements in C
  (`napi_get_last_error_info`, `napi_get_node_version`) are unavailable:
  a failed Node-API call reports Node.js's text for its status, and the
  status (`Invalid argument (napi_invalid_arg)`), instead of the engine's
  message;
- emnapi only accepts identifiers as function names (napi-zig's own
  `[Symbol.iterator]` functions are anonymous there);
- `napi.WeakRef` is a JS `WeakRef` underneath: `deref()` keeps the target
  alive at least until the current job is over;
- each `load()` is a separate instance with its own memory: a worker
  thread that loads the addon shares no Zig globals with the main thread;
- the CLI builds `wasm32-wasi` (and `-threads`), but its npm packaging and
  generated `index.js` load native binaries only, so those target ids stay
  experimental there;
- tested with emnapi 1.x on Node.js, Bun and Deno (the loader keeps Deno's
  event loop alive with a timer, since Deno ignores emnapi's referenced
  `MessagePort`) and in headless Chromium, Firefox and WebKit
  (`tests/browser/single.html`, run by `zig build test-browser`). In a
  browser no WASI object is needed - call the module's `_initialize` from
  emnapi's `beforeInit` instead - and `napi.Buffer` results need a `Buffer`
  polyfill (typed arrays work as they are).
