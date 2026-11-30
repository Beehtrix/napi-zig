// Runs in every wasm thread: instantiates the same module over the shared
// memory and lets emnapi route messages between the thread and the main
// thread. `load.cjs` starts one of these per `std.Thread.spawn`.
'use strict'

const { parentPort } = require('node:worker_threads')
const { WASI } = require('node:wasi')
const { instantiateNapiModuleSync, MessageHandler } = require('@emnapi/core')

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

const postMessage = (message) => parentPort.postMessage(message)
// emnapi's thread-side code talks to the main thread through the web
// worker globals; give it those names on Node.js.
Object.assign(globalThis, { self: globalThis, postMessage })

const handler = new MessageHandler({
  postMessage,
  onLoad({ wasmModule, wasmMemory }) {
    const wasi = newWasi()
    return instantiateNapiModuleSync(wasmModule, {
      childThread: true,
      wasi,
      postMessage,
      overwriteImports(imports) {
        imports.env.memory = wasmMemory
      },
    })
  },
})

parentPort.on('message', (data) => handler.handle({ data }))
