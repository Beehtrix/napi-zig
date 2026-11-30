import { test } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

test('a class with napi_constructor = false cannot be constructed from JS', () => {
  const { Voucher } = addon
  assert.throws(() => new Voucher(), { name: 'TypeError', message: /Voucher cannot be constructed with 'new'/ })
  assert.throws(() => new Voucher({ number: 5 }), TypeError)
  const first = Voucher.issue()
  assert.ok(first instanceof Voucher)
  const second = first.next()
  assert.ok(second instanceof Voucher)
  assert.equal(second.number, first.number + 1)
})
