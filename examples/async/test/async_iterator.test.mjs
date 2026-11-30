import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import vm from 'node:vm'
import v8 from 'node:v8'
import { Readable } from 'node:stream'
import { addon } from '../load.mjs'

v8.setFlagsFromString('--expose-gc')
const gc = vm.runInNewContext('gc')

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 40 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setImmediate(resolve))
  }
  return condition()
}

// (Array.fromAsync needs Node.js 22.)
async function collect(iterable) {
  const items = []
  for await (const item of iterable) items.push(item)
  return items
}

describe('AsyncIterator', () => {
  test('for await', async () => {
    const seen = []
    for await (const value of addon.squares(5)) seen.push(value)
    assert.deepEqual(seen, [0, 1, 4, 9, 16])
    assert.deepEqual(await collect(addon.squares(0)), [])
  })

  test('the protocol by hand', async () => {
    const it = addon.squares(2)
    assert.equal(it[Symbol.asyncIterator](), it)
    const first = it.next()
    assert.ok(first instanceof Promise)
    assert.deepEqual(await first, { value: 0, done: false })
    assert.deepEqual(await it.next(), { value: 1, done: false })
    assert.deepEqual(await it.next(), { value: undefined, done: true })
    assert.deepEqual(await it.next(), { value: undefined, done: true })
  })

  test('values are produced off the JS thread', async () => {
    let ticks = 0
    const timer = setInterval(() => ticks++, 1)
    let work = 2_000_000
    // Grow the per-item work until one iteration outlasts the timer.
    while (ticks === 0 && work < 2 ** 31) {
      for await (const _ of addon.squares(3, work)) void _
      await new Promise((resolve) => setImmediate(resolve))
      work *= 4
    }
    clearInterval(timer)
    assert.ok(ticks > 0, 'the event loop keeps running between and during steps')
  })

  test('concurrent next() calls are serialized', async () => {
    const it = addon.squares(6, 10_000)
    const results = await Promise.all(Array.from({ length: 8 }, () => it.next()))
    const values = results.filter((r) => !r.done).map((r) => r.value)
    assert.deepEqual(values.sort((a, b) => a - b), [0, 1, 4, 9, 16, 25])
    assert.equal(results.filter((r) => r.done).length, 2)
  })

  test('breaking out of the loop ends the iteration', async () => {
    const it = addon.squares(1_000_000)
    const seen = []
    for await (const value of it) {
      seen.push(value)
      if (seen.length === 3) break
    }
    assert.deepEqual(seen, [0, 1, 4])
    assert.deepEqual(await it.next(), { value: undefined, done: true })
    assert.deepEqual(await addon.squares(3).return(), { value: undefined, done: true })
  })

  test('allocating items and errors', async () => {
    assert.deepEqual(await collect(addon.upperChunks('hello world', 4)), ['HELL', 'O WO', 'RLD'])
    const failing = addon.upperChunks('ok! no', 3)
    await assert.rejects(failing.next(), { code: 'BadChunk' })
    assert.deepEqual(await failing.next(), { value: undefined, done: true }, 'an iterator that failed is finished')
    assert.throws(() => addon.upperChunks('x', 0), { code: 'EmptyChunk' })
    const { next } = addon.squares(1)
    assert.throws(() => next(), { name: 'TypeError', message: /incompatible receiver/ })
  })

  test('feeds Node.js and web streams', async () => {
    const chunks = []
    for await (const chunk of Readable.from(addon.upperChunks('streams from zig', 5))) chunks.push(chunk)
    assert.equal(chunks.join(''), 'STREAMS FROM ZIG')

    const web = ReadableStream.from(addon.squares(4))
    const read = []
    for await (const value of web) read.push(value)
    assert.deepEqual(read, [0, 1, 4, 9])
  })

  test('deinit runs after the iterator is collected', async () => {
    await collectUntil(() => addon.liveAsyncIterators() === 0)
    const before = addon.liveAsyncIterators()
    await (async () => {
      for (let i = 0; i < 10; i++) await addon.upperChunks('a b c', 2).next()
      for (let i = 0; i < 10; i++) addon.squares(3)
    })()
    assert.ok(await collectUntil(() => addon.liveAsyncIterators() <= before), `live=${addon.liveAsyncIterators()} before=${before}`)
  })
})
