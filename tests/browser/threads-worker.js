// Runs in every wasm thread: the browser counterpart of
// examples/wasm-threads/worker.cjs.
/* global emnapiCore */
importScripts('/node_modules/@emnapi/core/dist/emnapi-core.js')

const wasi = {
  wasiImport: {},
  initialize() {},
}

const handler = new emnapiCore.MessageHandler({
  onLoad({ wasmModule, wasmMemory }) {
    return emnapiCore.instantiateNapiModuleSync(wasmModule, {
      childThread: true,
      wasi,
      overwriteImports(imports) {
        imports.env.memory = wasmMemory
      },
    })
  },
})

self.onmessage = (event) => handler.handle(event)
