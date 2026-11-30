import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

describe('Async(T)', () => {
  test('returns a promise resolved from a worker thread', async () => {
    const promise = addon.fibAsync(20)
    assert.ok(promise instanceof Promise)
    assert.equal(await promise, 6765)
  })

  test('does not block the event loop', async () => {
    let ticks = 0
    const timer = setInterval(() => ticks++, 1)
    const result = await addon.fibAsync(32)
    clearInterval(timer)
    assert.equal(result, 2178309)
    assert.ok(ticks > 0, 'the event loop should keep running while the worker computes')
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

  test('errors before the task is spawned throw synchronously', () => {
    assert.throws(() => addon.statsAsync([]), { code: 'EmptyInput' })
    assert.throws(() => addon.fibAsync('x'), TypeError)
  })

  test('works in worker threads', async () => {
    const { Worker } = await import('node:worker_threads')
    const { addonPath } = await import('../load.mjs')
    const fib = await new Promise((resolve, reject) => {
      const worker = new Worker(
        `const { parentPort, workerData } = require('node:worker_threads')
         require(workerData).fibAsync(10).then((fib) => parentPort.postMessage(fib))`,
        { eval: true, workerData: addonPath },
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
