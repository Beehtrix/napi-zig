// Loads a napi-zig addon built for wasm32-wasi through emnapi, the
// Node-API implementation for WebAssembly. Copy this next to your .wasm
// (dependencies: @emnapi/core, @emnapi/runtime).
'use strict'

const { readFileSync } = require('node:fs')
const { WASI } = require('node:wasi')
const { instantiateNapiModuleSync } = require('@emnapi/core')
const { getDefaultContext } = require('@emnapi/runtime')

module.exports = function loadWasmAddon(path) {
  const wasi = new WASI({ version: 'preview1' })
  const { napiModule } = instantiateNapiModuleSync(readFileSync(path), {
    context: getDefaultContext(),
    wasi,
  })
  return napiModule.exports
}
