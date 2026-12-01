import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { Worker } from 'node:worker_threads'
import { addon, addonPath, runtime, wasm, wasmLoaderPath } from '../load.mjs'

// A wasm module loaded in a worker is an instance of its own, with its own
// memory: nothing the worker holds can reach this thread's instance.
const sharedMemory = wasm ? 'a WebAssembly addon has no memory shared between workers' : false

/// Runs `code` in a worker with `addon` loaded; resolves with its first
/// message, then with its exit once `terminate` (if set) has ended it.
function inWorker(code, { terminate = false } = {}) {
  return new Promise((resolve, reject) => {
    const worker = new Worker(
      `const { parentPort, workerData } = require('node:worker_threads')
       const addon = workerData.wasmLoaderPath ? require(workerData.wasmLoaderPath)(workerData.addonPath) : require(workerData.addonPath)
       ${code}`,
      { eval: true, workerData: { addonPath, wasmLoaderPath } },
    )
    let message
    worker.once('message', (m) => {
      message = m
      if (terminate) worker.terminate().catch(reject)
    })
    worker.once('error', reject)
    worker.once('exit', () => resolve(message))
  })
}

describe('handles that outlive their env (#35)', () => {
  test('a Captured released after its worker exited frees only its memory', { skip: sharedMemory }, async () => {
    const before = addon.liveAllocations()
    for (let round = 0; round < 3; round++) {
      // The worker exits by itself: a held value does not keep it alive.
      const sent = await inWorker(`addon.holdCaptured({ big: new Array(1000).fill('x') }); parentPort.postMessage('held')`)
      assert.equal(sent, 'held')
      // Another thread releases it: the worker's env, its references and
      // its release queue are gone.
      assert.deepEqual(addon.useHeldLate(), { released: 1, call: null, cancel: null })
    }
    assert.equal(addon.liveAllocations(), before)
  })

  test('a thread-safe function used after its worker was terminated fails with Closing', { skip: sharedMemory }, async () => {
    const before = addon.liveAllocations()
    for (let round = 0; round < 3; round++) {
      // (A held callback keeps the worker alive: it is terminated.)
      await inWorker(`addon.holdCallback(() => {}); parentPort.postMessage('held')`, { terminate: true })
      assert.deepEqual(addon.useHeldLate(), { released: 0, call: 'Closing', cancel: null })
    }
    assert.equal(addon.liveAllocations(), before)
  })

  test('a ReadableStreamReader cancelled after its worker was terminated fails with Closing', { skip: sharedMemory }, async () => {
    const before = addon.liveAllocations()
    for (let round = 0; round < 3; round++) {
      await inWorker(
        `addon.holdStreamReader(new ReadableStream({ pull() {} })); parentPort.postMessage('held')`,
        { terminate: true },
      )
      assert.deepEqual(addon.useHeldLate(), { released: 0, call: null, cancel: 'Closing' })
    }
    assert.equal(addon.liveAllocations(), before)
  })

  test('a worker\'s Captured is not handed back to JS in another env', { skip: sharedMemory }, async () => {
    // The worker stays alive while this thread tries to use its value.
    const worker = new Worker(
      `const { parentPort, workerData } = require('node:worker_threads')
       const addon = require(workerData)
       addon.holdCaptured('from the worker')
       parentPort.postMessage('held')
       parentPort.once('message', () => process.exit(0))`,
      { eval: true, workerData: addonPath },
    )
    await new Promise((resolve, reject) => {
      worker.once('message', resolve)
      worker.once('error', reject)
    })
    // Not this env's value: its reference means nothing here (it is
    // released, back on the worker's thread).
    assert.throws(() => addon.takeHeld(), /napi\.Captured: the value belongs to another JavaScript environment/)
    assert.equal(addon.takeHeld(), null)
    // Released from another thread while its env lives: likewise.
    addon.holdCaptured('mine')
    assert.equal(addon.takeHeld(), 'mine')
    const sent = await inWorker(`addon.holdCaptured('theirs'); parentPort.postMessage('held')`)
    assert.equal(sent, 'held')
    assert.throws(() => addon.takeHeld(), /belongs to another JavaScript environment/)
    const exited = new Promise((resolve) => worker.once('exit', resolve))
    worker.postMessage('done')
    await exited
  })
})

describe('napi.InstanceData(T)', () => {
  test('is made on first use, kept, replaced and taken', () => {
    const [label, hits] = addon.envHit()
    assert.match(label, /^env \d+$/)
    assert.deepEqual(addon.envHit(), [label, hits + 1])
    // Each type has a slot of its own.
    const count = addon.envCount(0)
    assert.equal(addon.envCount(2), count + 2)
    assert.deepEqual(addon.envHit(), [label, hits + 2])

    const deinits = addon.envStateDeinits()
    addon.envReset('replaced')
    assert.equal(addon.envStateDeinits(), deinits + 1)
    assert.deepEqual(addon.envHit(), ['replaced', 1])
    assert.equal(addon.envTake(), 1)
    assert.equal(addon.envStateDeinits(), deinits + 2)
    assert.equal(addon.envTake(), null)
    const [fresh] = addon.envHit()
    assert.match(fresh, /^env \d+$/)
    assert.notEqual(fresh, label)
    assert.equal(addon.envCount(0), count + 2)
  })

  test('each worker has its own value', async () => {
    const [mine] = addon.envHit()
    const theirs = await Promise.all([1, 2].map(() => inWorker(
      `addon.envHit(); parentPort.postMessage(addon.envHit())`,
    )))
    for (const [label, hits] of theirs) {
      assert.match(label, /^env \d+$/)
      assert.equal(hits, 2)
    }
    if (!wasm) {
      // (A wasm worker has a module instance of its own, whose labels
      // start over.)
      assert.notEqual(theirs[0][0], theirs[1][0])
      assert.notEqual(theirs[0][0], mine)
    }
    assert.equal(addon.envHit()[0], mine)
  })

  test('is released when its worker exits', { skip: sharedMemory }, async () => {
    const before = addon.liveAllocations()
    const deinits = addon.envStateDeinits()
    await inWorker(`addon.envHit(); addon.envCount(1); parentPort.postMessage('done')`)
    await inWorker(`addon.envHit(); setInterval(() => {}, 1000); parentPort.postMessage('done')`, { terminate: true })
    assert.equal(addon.envStateDeinits(), deinits + 2)
    assert.equal(addon.liveAllocations(), before)
  })

  test('a raw napi_set_instance_data is caught in a safe build', { skip: runtime !== 'node' ? 'spawns node' : !addon.runtimeSafety() && 'not a safe build' }, () => {
    const loader = wasmLoaderPath ? `require(${JSON.stringify(wasmLoaderPath)})(${JSON.stringify(addonPath)})` : `require(${JSON.stringify(addonPath)})`
    const result = spawnSync(process.execPath, ['-e', `${loader}.clobberInstanceData()`], { encoding: 'utf8', timeout: 30_000 })
    assert.notEqual(result.status, 0)
    if (!wasm) assert.match(result.stderr, /called napi_set_instance_data, which replaced the per-env state napi-zig keeps there\. Use napi\.InstanceData\(T\)/)
  })
})
