import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { Worker } from 'node:worker_threads'
import { addon, addonPath, wasm } from '../load.mjs'

describe('env cleanup hooks', () => {
  // A wasm module loaded in a worker is an instance of its own, with its
  // own memory: the counter it bumps is not the one this thread reads.
  const skip = wasm ? 'a WebAssembly addon has no state shared between workers to observe this with' : false

  test('run when a worker thread shuts down', { skip }, async () => {
    const before = addon.teardownCount()
    await new Promise((resolve, reject) => {
      const worker = new Worker(
        `require(require('node:worker_threads').workerData).trackTeardown()`,
        { eval: true, workerData: addonPath },
      )
      worker.once('error', reject)
      worker.once('exit', resolve)
    })
    assert.equal(addon.teardownCount(), before + 1)
  })
})
