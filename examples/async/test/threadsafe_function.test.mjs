import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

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

  test('small plain arguments travel inline, in order', async () => {
    const seen = await new Promise((resolve, reject) => {
      const calls = []
      addon.pulses(600, (n, signed, direction) => {
        calls.push([n, signed, direction])
        if (calls.length === 600) resolve(calls)
      })
      setTimeout(() => reject(new Error('timed out')), 5000).unref()
    })
    assert.deepEqual(seen, Array.from({ length: 600 }, (_, i) => [i, (i % 256) - 128, i % 2 === 0 ? 'up' : 'down']))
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

  test('called from jobs on the thread pool', async () => {
    const totals = await Promise.all([3, 6, 9, 12].map((from) => new Promise((resolve) => {
      const seen = []
      addon.countdownPooled(from, (remaining) => {
        seen.push(remaining)
        if (remaining === 0) resolve(seen)
      })
    })))
    assert.deepEqual(totals, [3, 6, 9, 12].map((from) => Array.from({ length: from + 1 }, (_, i) => from - i)))
    assert.throws(() => addon.countdownPooled(1, 'x'), TypeError)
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
