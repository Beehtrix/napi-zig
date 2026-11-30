import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import vm from 'node:vm'
import v8 from 'node:v8'
import { addon } from '../load.mjs'

v8.setFlagsFromString('--expose-gc')
const gc = vm.runInNewContext('gc')

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 30 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setImmediate(resolve))
  }
  return condition()
}

describe('Iterator', () => {
  test('is a lazy JS iterable', () => {
    assert.deepEqual([...addon.fibonacci(10)], [0, 1, 1, 2, 3, 5, 8, 13, 21, 34])
    assert.deepEqual(Array.from(addon.fibonacci(0)), [])
    const it = addon.fibonacci(2)
    assert.equal(it[Symbol.iterator](), it)
    assert.deepEqual(it.next(), { value: 0, done: false })
    assert.deepEqual(it.next(), { value: 1, done: false })
    assert.deepEqual(it.next(), { value: undefined, done: true })
    assert.deepEqual(it.next(), { value: undefined, done: true })
  })

  test('for...of with early exit', () => {
    const seen = []
    for (const n of addon.fibonacci(1_000_000)) {
      if (n > 50) break
      seen.push(n)
    }
    assert.deepEqual(seen, [0, 1, 1, 2, 3, 5, 8, 13, 21, 34])
  })

  test('allocating items, errors, and a detached next', () => {
    assert.deepEqual([...addon.upperWords('to be or not')], ['TO', 'BE', 'OR', 'NOT'])
    const it = addon.upperWords('ok boom never')
    assert.equal(it.next().value, 'OK')
    assert.throws(() => it.next(), { code: 'Boom' })
    assert.equal(it.next().done, true, 'an iterator that failed is finished')
    const { next } = addon.fibonacci(3)
    assert.throws(() => next(), { name: 'TypeError', message: /incompatible receiver/ })
  })

  test('deinit runs when the iterator is collected', async () => {
    const before = addon.liveWordIterators()
    ;(() => {
      for (let i = 0; i < 20; i++) addon.upperWords('a b c').next()
    })()
    assert.ok(await collectUntil(() => addon.liveWordIterators() <= before))
  })
})
