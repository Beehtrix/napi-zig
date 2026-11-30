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
