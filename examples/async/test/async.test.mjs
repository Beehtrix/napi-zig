import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, runtime, wasm } from '../load.mjs'

describe('Async(T)', () => {
  test('returns a promise resolved from a worker thread', async () => {
    const promise = addon.fibAsync(20)
    assert.ok(promise instanceof Promise)
    assert.equal(await promise, 6765)
  })

  test('does not block the event loop', async () => {
    const fib = [0, 1]
    for (let i = 2; i <= 45; i++) fib.push(fib[i - 1] + fib[i - 2])
    // The work has to outlast the timer resolution (about 15 ms on
    // Windows), which optimized builds of fib(32) do not: grow n until
    // the task runs long enough for the timer to fire if the loop is free.
    for (let n = 32; ; n += 2) {
      let ticks = 0
      const timer = setInterval(() => ticks++, 1)
      const start = performance.now()
      const result = await addon.fibAsync(n)
      const elapsed = performance.now() - start
      clearInterval(timer)
      assert.equal(result, fib[n])
      if (elapsed < 100 && n < 44) continue
      assert.ok(ticks > 0, `the event loop should keep running while the worker computes (fib(${n}), ${elapsed.toFixed(1)} ms)`)
      break
    }
  })

  test('arguments and results live in the task arena', async () => {
    assert.equal(await addon.shoutAsync('héllo ', 3), 'HéLLO HéLLO HéLLO ')
    const big = 'x'.repeat(50_000)
    assert.equal((await addon.shoutAsync(big, 2)).length, 100_000)
  })

  test('struct results', async () => {
    assert.deepEqual(await addon.statsAsync([3, -2, 8]), { min: -2, max: 8 })
  })

  test('worker errors reject the promise', async () => {
    await assert.rejects(addon.shoutAsync('x', 0), (err) => {
      assert.ok(err instanceof Error)
      assert.equal(err.message, 'NothingToShout')
      return true
    })
  })

  test('a rejection made as the task settles has the stack of the call (1.10)', async () => {
    function startShouting() {
      return addon.shoutAsync('x', 0)
    }
    const err = await startShouting().then(() => assert.fail('should reject'), (e) => e)
    assert.equal(err.message, 'NothingToShout')
    assert.equal(err.code, 'NothingToShout')
    assert.match(err.stack, /async\.test\.mjs:\d+/)
    // (JavaScriptCore inlines the function, or drops its frame in a tail call.)
    if (runtime !== 'bun') assert.match(err.stack, /startShouting/)
    // (JavaScriptCore's own stacks, as under emnapi in Bun, are frames only.)
    if (!(runtime === 'bun' && wasm)) assert.match(err.stack, /^Error: NothingToShout\n {4}at /)
  })

  test('a rejection thrown by JS keeps its own stack (1.10)', async () => {
    function makeReason() {
      return new RangeError('mine')
    }
    const reason = makeReason()
    const before = reason.stack
    function startSpinning() {
      return addon.spin(2 ** 40, AbortSignal.abort(reason))
    }
    const controller = new AbortController()
    const running = (function startRunning() {
      return addon.spin(2 ** 40, controller.signal)
    })()
    controller.abort(reason)
    for (const promise of [startSpinning(), running]) {
      const err = await promise.then(() => assert.fail('should reject'), (e) => e)
      assert.equal(err, reason)
      assert.equal(err.stack, before)
    }
  })

  test('errors before the task is spawned throw synchronously', () => {
    assert.throws(() => addon.statsAsync([]), { code: 'EmptyInput' })
    assert.throws(() => addon.fibAsync('x'), TypeError)
  })

  test('works in worker threads', async () => {
    const { Worker } = await import('node:worker_threads')
    const { addonPath, wasmLoaderPath } = await import('../load.mjs')
    const fib = await new Promise((resolve, reject) => {
      const worker = new Worker(
        `const { parentPort, workerData } = require('node:worker_threads')
         // (A wasm build: an instance of the module per worker.)
         const addon = workerData.wasmLoaderPath ? require(workerData.wasmLoaderPath)(workerData.addonPath) : require(workerData.addonPath)
         addon.fibAsync(10).then((fib) => parentPort.postMessage(fib))`,
        { eval: true, workerData: { addonPath, wasmLoaderPath } },
      )
      worker.once('message', resolve)
      worker.once('error', reject)
    })
    assert.equal(fib, 55)
  })

  test('many concurrent tasks', async () => {
    const inputs = Array.from({ length: 64 }, (_, i) => i % 20)
    const results = await Promise.all(inputs.map((n) => addon.fibAsync(n)))
    const fib = (n) => (n < 2 ? n : fib(n - 1) + fib(n - 2))
    assert.deepEqual(results, inputs.map(fib))
  })
})
