// Loads a napi-zig addon built for wasm32-wasi through emnapi, the
// Node-API implementation for WebAssembly. Copy this next to your .wasm
// (dependencies: @emnapi/core, @emnapi/runtime).
'use strict'

const { readFileSync } = require('node:fs')
const { WASI } = require('node:wasi')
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

// emnapi keeps the event loop alive while work is pending (a task, a
// referenced thread-safe function) by holding a referenced MessagePort.
// Deno does not count those, so it would leave the loop - and exit, or
// fail a test - with a promise still waiting on a wasm thread. There a
// referenced timer does the job instead.
function context() {
  const ctx = getDefaultContext()
  if (globalThis.Deno && ctx.refCounter && !ctx.refCounter.napiZigTimer) {
    let count = 0
    let timer = null
    ctx.refCounter = {
      napiZigTimer: true,
      increase() {
        if (count++ === 0) timer = setInterval(() => {}, 1 << 30)
      },
      decrease() {
        if (count === 0) return
        if (--count === 0) clearInterval(timer)
      },
    }
  }
  return ctx
}

module.exports = function loadWasmAddon(path) {
  const wasi = newWasi()
  const { napiModule } = instantiateNapiModuleSync(readFileSync(path), {
    context: context(),
    wasi,
  })
  return napiModule.exports
}
