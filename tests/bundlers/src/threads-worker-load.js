// The threaded package with a bundler that leaves `new URL(...)` and
// `new Worker(new URL(...))` as they are (esbuild, Rollup): load() from
// '<package>/load' with the URL of the .wasm (an asset) and of the thread
// worker: '<package>/worker' bundled as an entry point of its own, here
// addon-thread.js next to this file.
import { load } from 'napi-zig-fixture-threads-wasm32-wasi-threads/load'
import wasm from 'napi-zig-fixture-threads-wasm32-wasi-threads/wasm'
import { checkThreads, post } from './checks.js'

post(async () => {
  const addon = await load({
    wasm: new URL(wasm, import.meta.url),
    worker: new URL('./addon-thread.js', import.meta.url),
  })
  return checkThreads(addon)
})
