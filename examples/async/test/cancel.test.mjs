import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

describe('AbortSignal cancellation', () => {
  const FOREVER = 2 ** 40

  test('without a signal the task completes', async () => {
    assert.equal(await addon.spin(1000), 1000)
    assert.equal(await addon.spin(1000, null), 1000)
    assert.equal(await addon.spin(1000, new AbortController().signal), 1000)
  })

  test('an already aborted signal rejects without running', async () => {
    await assert.rejects(addon.spin(FOREVER, AbortSignal.abort()), { name: 'AbortError' })
    const reason = new Error('nope')
    await assert.rejects(addon.spin(FOREVER, AbortSignal.abort(reason)), (err) => err === reason)
  })

  test('aborting stops a running task through its CancelToken', async () => {
    const controller = new AbortController()
    const started = Date.now()
    const promise = addon.spin(FOREVER, controller.signal)
    setTimeout(() => controller.abort(), 20)
    await assert.rejects(promise, { name: 'AbortError' })
    assert.ok(Date.now() - started < 5000, 'the worker should stop promptly')
  })

  test('queued tasks are cancelled before they start', async () => {
    const controller = new AbortController()
    // More tasks than the libuv pool has threads: some never get to run.
    const promises = Array.from({ length: 16 }, () => addon.spin(FOREVER, controller.signal))
    setTimeout(() => controller.abort(new RangeError('too slow')), 20)
    const results = await Promise.allSettled(promises)
    assert.ok(results.every((r) => r.status === 'rejected' && r.reason instanceof RangeError && r.reason.message === 'too slow'))
  })

  test('AbortSignal.timeout', async () => {
    await assert.rejects(addon.spin(FOREVER, AbortSignal.timeout(20)), { name: 'TimeoutError' })
  })

  test('rejects non-signals', () => {
    assert.throws(() => addon.spin(1, {}), { name: 'TypeError', message: /expected an AbortSignal/ })
  })
})
