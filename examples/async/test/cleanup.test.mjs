import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { Worker } from 'node:worker_threads'
import { addon, addonPath } from '../load.mjs'

describe('env cleanup hooks', () => {
  test('run when a worker thread shuts down', async () => {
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
