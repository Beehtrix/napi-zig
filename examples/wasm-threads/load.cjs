// Loads a napi-zig addon built for threaded WebAssembly
// (wasm32-wasi with the `atomics` feature) through emnapi.
// Dependencies: @emnapi/core, @emnapi/runtime, @emnapi/wasi-threads.
'use strict'

const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { WASI } = require('node:wasi')
const { Worker } = require('node:worker_threads')
const { instantiateNapiModuleSync } = require('@emnapi/core')
const { getDefaultContext } = require('@emnapi/runtime')

// Bun's node:wasi has no `initialize` (the entry point of reactor modules
// such as this one); do what it does there.
function newWasi() {
  const wasi = new WASI({ version: 'preview1' })
  if (typeof wasi.initialize !== 'function') {
    wasi.initialize = (instance) => {
      wasi.setMemory(instance.exports.memory)
      instance.exports._initialize?.()
    }
  }
  return wasi
}

module.exports = function loadThreadedWasmAddon(path, options = {}) {
  const wasi = newWasi()
  // One memory shared by every thread. The bounds must cover what the
  // module was linked with (addAddon's wasm_initial_memory / wasm_max_memory).
  const memory = new WebAssembly.Memory({
    initial: (options.initialMemory ?? 32 << 20) / 65536,
    maximum: (options.maxMemory ?? 1 << 30) / 65536,
    shared: true,
  })
  const { napiModule } = instantiateNapiModuleSync(readFileSync(path), {
    context: getDefaultContext(),
    wasi,
    // Each `std.Thread.spawn` becomes a worker running worker.cjs.
    onCreateWorker: () => new Worker(join(__dirname, 'worker.cjs'), { env: process.env }),
    // Wait until a new thread is really running before spawn returns.
    waitThreadStart: 5000,
    overwriteImports(imports) {
      imports.env.memory = memory
    },
  })
  return napiModule.exports
}
