import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

describe('Promise and Deferred', () => {
  test('Deferred settles a promise by hand', async () => {
    const promise = addon.resolvedWith(21)
    assert.ok(promise instanceof Promise)
    assert.equal(await promise, 21)
  })

  test('Promise parameters can be awaited from Zig', async () => {
    assert.equal(await addon.doubleLater(Promise.resolve(4)), 8)
    assert.equal(await addon.doubleLater(new Promise((resolve) => setTimeout(() => resolve(5), 5))), 10)
  })

  test('thenables and plain values are adopted', async () => {
    assert.equal(await addon.doubleLater({ then: (resolve) => resolve(6) }), 12)
    assert.equal(await addon.doubleLater(7), 14)
  })

  test('rejections and bad values propagate', async () => {
    const boom = new Error('boom')
    await assert.rejects(addon.doubleLater(Promise.reject(boom)), (err) => err === boom)
    await assert.rejects(addon.doubleLater(Promise.resolve('nope')), { name: 'TypeError', message: /expected number, got string/ })
  })
})
