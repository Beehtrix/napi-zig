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

module.exports = function loadWasmAddon(path) {
  const wasi = newWasi()
  const { napiModule } = instantiateNapiModuleSync(readFileSync(path), {
    context: getDefaultContext(),
    wasi,
  })
  return napiModule.exports
}
