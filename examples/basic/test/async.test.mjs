import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from './load.mjs'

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
    assert.deepEqual(await addon.statsAsync([3, -2, 8]), { x: -2, y: 8, label: null })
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

  test('many concurrent tasks', async () => {
    const inputs = Array.from({ length: 64 }, (_, i) => i % 20)
    const results = await Promise.all(inputs.map((n) => addon.fibAsync(n)))
    const fib = (n) => (n < 2 ? n : fib(n - 1) + fib(n - 2))
    assert.deepEqual(results, inputs.map(fib))
  })
})

describe('ThreadsafeFunction', () => {
  test('calls back from another thread with copied arguments', async () => {
    const calls = []
    await new Promise((resolve, reject) => {
      addon.countdown(3, (remaining, label) => {
        calls.push([remaining, label])
        if (remaining === 0) resolve()
      })
      setTimeout(() => reject(new Error('timed out')), 5000).unref()
    })
    assert.deepEqual(calls, [[3, 'tick 3'], [2, 'tick 2'], [1, 'tick 1'], [0, 'done']])
  })

  test('several functions at once', async () => {
    const totals = await Promise.all([5, 10, 20].map((from) => new Promise((resolve) => {
      let count = 0
      addon.countdown(from, (remaining) => {
        count++
        if (remaining === 0) resolve(count)
      })
    })))
    assert.deepEqual(totals, [6, 11, 21])
  })

  test('is released when a later argument is invalid', () => {
    // If the function leaked here it would keep the event loop (and so
    // this test process) alive forever.
    assert.throws(() => addon.countdownFrom(() => {}, 'three'), TypeError)
  })

  test('requires a function', () => {
    assert.throws(() => addon.countdown(1, null), { name: 'TypeError', message: /expected a function/ })
  })
})
