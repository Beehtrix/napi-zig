import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { addonPath as wasmPath } from '../load.mjs'

const require = createRequire(import.meta.url)

let load = null
try {
  require.resolve('@emnapi/core')
  require.resolve('@emnapi/wasi-threads')
  load = require('../load.cjs')
} catch {
  // emnapi is an optional dev dependency: `npm install` at the repository root.
}

const skip = load ? false : 'emnapi is not installed (npm install at the repository root)'

test('threaded wasm addon under emnapi', { skip, timeout: 120_000 }, async (t) => {
  process.removeAllListeners('warning') // node:wasi is flagged experimental
  const addon = load(wasmPath)

  await t.test('synchronous functions', () => {
    assert.equal(addon.sum(2, 3), 5)
    assert.equal(addon.greet('threads'), 'Hello, threads!')
  })

  await t.test('Async runs off the main thread', async () => {
    let ticks = 0
    const timer = setInterval(() => ticks++, 1)
    const result = await addon.fibAsync(30)
    clearInterval(timer)
    assert.equal(result, 832040)
    assert.ok(ticks > 0, 'the event loop keeps running while the wasm thread computes')
  })

  await t.test('Async arguments, allocation and errors', async () => {
    assert.equal(await addon.shoutAsync('héllo ', 2), 'HéLLO HéLLO ')
    await assert.rejects(addon.shoutAsync('x', 0), { message: 'NothingToShout' })
    assert.throws(() => addon.fibAsync('x'), TypeError)
  })

  await t.test('concurrent tasks', async () => {
    const inputs = [5, 10, 15, 20, 12, 8]
    const fib = (n) => (n < 2 ? n : fib(n - 1) + fib(n - 2))
    assert.deepEqual(await Promise.all(inputs.map((n) => addon.fibAsync(n))), inputs.map(fib))
  })

  await t.test('AbortSignal cancels a running task', async () => {
    assert.equal(await addon.spin(1000), 1000)
    const controller = new AbortController()
    const promise = addon.spin(2 ** 40, controller.signal)
    setTimeout(() => controller.abort(), 20)
    await assert.rejects(promise, { name: 'AbortError' })
    await assert.rejects(addon.spin(2 ** 40, AbortSignal.abort()), { name: 'AbortError' })
  })

  await t.test('ThreadsafeFunction called from std.Thread', async () => {
    const calls = []
    await new Promise((resolve) => {
      addon.countdown(3, (remaining, label) => {
        calls.push([remaining, label])
        if (remaining === 0) resolve()
      })
    })
    assert.deepEqual(calls, [[3, 'tick 3'], [2, 'tick 2'], [1, 'tick 1'], [0, 'done']])
  })
})
