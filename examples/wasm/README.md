# WebAssembly target (experimental)

`napi.addAddon` accepts `wasm32-wasi` as a target and then produces
`<name>.wasm` instead of `<name>.node`:

    zig build -Dtarget=wasm32-wasi -Doptimize=small

The module imports the Node-API functions from the `napi` import module and
exports `napi_register_wasm_v1`, `malloc` and `free` - the contract of
[emnapi](https://github.com/toyobayashi/emnapi), which implements Node-API on
top of a JS engine. `load.cjs` in this directory is a complete loader:

    npm install @emnapi/core @emnapi/runtime

    const addon = require('./load.cjs')('./my-addon.wasm')

What works (covered by `zig build test-wasm`): functions, strings, structs,
errors, callbacks, buffers, classes.

Limitations:

- single-threaded: no `std.Thread`, `napi.Async` or
  `napi.ThreadsafeFunction`. For those, build the threaded flavour - see
  [../wasm-threads](../wasm-threads/README.md);
- the two Node-API functions emnapi implements in C
  (`napi_get_last_error_info`, `napi_get_node_version`) are unavailable, so
  failed Node-API calls report a generic message;
- tested with emnapi 1.x on Node.js, Bun and Deno and in headless Chromium, Firefox and WebKit
  (`tests/browser/single.html`, run by `zig build test-browser`). In a
  browser no WASI object is needed - call the module's `_initialize` from
  emnapi's `beforeInit` instead - and `napi.Buffer` results need a `Buffer`
  polyfill (typed arrays work as they are).
