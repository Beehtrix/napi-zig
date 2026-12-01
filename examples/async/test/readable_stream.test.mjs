import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon, gc } from '../load.mjs'

const turn = () => new Promise((resolve) => setTimeout(resolve, 1))

/// Waits (generously) for something the thread pool will get to.
async function eventually(condition, what) {
  for (let attempt = 0; attempt < 5000 && !condition(); attempt++) await turn()
  assert.ok(condition(), what)
}

async function collectUntil(condition) {
  for (let attempt = 0; attempt < 40 && !condition(); attempt++) {
    gc()
    await new Promise((resolve) => setImmediate(resolve))
  }
  return condition()
}

// Through a reader rather than `for await`, which not every host has on
// web streams.
async function readAll(stream) {
  const items = []
  const reader = stream.getReader()
  for (;;) {
    const { value, done } = await reader.read()
    if (done) return items
    items.push(value)
  }
}

const text = (chunks) => new TextDecoder().decode(new Uint8Array(chunks.flatMap((chunk) => [...chunk])))

describe('ReadableStream from Zig (napi.ReadableStream)', () => {
  test('a ReadableStream that reads every item, then closes', async () => {
    const stream = addon.countStream(5)
    assert.ok(stream instanceof ReadableStream)
    assert.deepEqual(await readAll(stream), [0, 1, 2, 3, 4])
    assert.deepEqual(await readAll(addon.countStream(0)), [])
  })

  test('byte chunks, and an error errors the stream in order', async () => {
    const chunks = await readAll(addon.upperStream('hello from zig', 4))
    assert.ok(chunks.every((chunk) => chunk instanceof Uint8Array))
    assert.equal(text(chunks), 'HELLO FROM ZIG')

    const reader = addon.upperStream('hello! world', 3).getReader()
    assert.equal(text([(await reader.read()).value]), 'HEL')
    await assert.rejects(reader.read(), { code: 'BadChunk' })
    await assert.rejects(reader.closed, { code: 'BadChunk' })
    assert.throws(() => addon.upperStream('x', 0), { code: 'EmptyChunk' })
  })

  test('the stream pulls up to its highWaterMark ahead of the reader', async () => {
    const stream = addon.countStream(1000, 3)
    await eventually(() => addon.countedSoFar() === 3, 'the queue fills up to the high-water mark')
    for (let i = 0; i < 20; i++) await turn()
    assert.equal(addon.countedSoFar(), 3, 'then the producer waits')
    const reader = stream.getReader()
    assert.deepEqual(await reader.read(), { value: 0, done: false })
    await eventually(() => addon.countedSoFar() === 4, 'a read makes room for one more')
    for (let i = 0; i < 20; i++) await turn()
    assert.equal(addon.countedSoFar(), 4)
    await reader.cancel()

    // highWaterMark 0: only what a read asks for.
    const lazy = addon.countStream(1000, 0).getReader()
    for (let i = 0; i < 20; i++) await turn()
    assert.equal(addon.countedSoFar(), 0, 'nothing is produced before a read')
    assert.deepEqual(await lazy.read(), { value: 0, done: false })
    assert.deepEqual(await lazy.read(), { value: 1, done: false })
    for (let i = 0; i < 20; i++) await turn()
    assert.equal(addon.countedSoFar(), 2)
    await lazy.cancel()
  })

  test('cancel ends the iteration', async () => {
    const reader = addon.countStream(1_000_000, 2).getReader()
    assert.deepEqual(await reader.read(), { value: 0, done: false })
    assert.deepEqual(await reader.read(), { value: 1, done: false })
    await reader.cancel('user cancelled')
    assert.deepEqual(await reader.read(), { value: undefined, done: true })
    const produced = addon.countedSoFar()
    for (let i = 0; i < 20; i++) await turn()
    assert.equal(addon.countedSoFar(), produced, 'nothing runs after the cancel')
    assert.ok(produced <= 5, `produced ${produced}`)
  })

  test('pipes into a WritableStream', async () => {
    const seen = []
    await addon.countStream(6, 2).pipeTo(new WritableStream({ write: (value) => void seen.push(value) }))
    assert.deepEqual(seen, [0, 1, 2, 3, 4, 5])
  })

  test('another ReadableStream class', async () => {
    class Counted extends ReadableStream {}
    const stream = addon.countStreamOf(Counted, 3)
    assert.ok(stream instanceof Counted)
    assert.deepEqual(await readAll(stream), [0, 1, 2])
    assert.throws(() => addon.countStreamOf({}, 3), { name: 'TypeError', message: /not a constructor/ })
  })

  test('steps that wait without a thread; a cancel ends a waiting one', async () => {
    const base = addon.feedWaitingReads()
    const feed = new addon.Feed()
    const reader = feed.stream().getReader()
    const first = reader.read()
    await eventually(() => addon.feedWaitingReads() === base + 1, 'the pull is parked')
    feed.push('a')
    assert.deepEqual(await first, { value: 'a', done: false })
    feed.pushFromThread('b')
    assert.deepEqual(await reader.read(), { value: 'b', done: false })
    // The stream pulls the next one ahead (highWaterMark 1), which waits.
    await eventually(() => addon.feedWaitingReads() === base + 1, 'the pull ahead is parked')
    await reader.cancel(new Error('enough'))
    assert.deepEqual(await reader.read(), { value: undefined, done: true })
    feed.push('late')
    for (let i = 0; i < 10; i++) await turn()
    assert.deepEqual(await reader.read(), { value: undefined, done: true })

    const ended = new addon.Feed()
    const all = readAll(ended.stream(0))
    ended.push('x')
    ended.pushFromThread('y')
    ended.end()
    assert.deepEqual(await all, ['x', 'y'])
  })

  test('a read waiting on a parked pull keeps the stream alive', async () => {
    // Nothing but the pending read refers to the stream and its reader.
    const feed = new addon.Feed()
    const base = addon.feedWaitingReads()
    const read = feed.stream().getReader().read()
    await eventually(() => addon.feedWaitingReads() === base + 1, 'the pull is parked')
    for (let i = 0; i < 5; i++) {
      gc()
      await turn()
    }
    feed.push('still here')
    assert.deepEqual(await read, { value: 'still here', done: false })
    feed.end()
  })

  test('deinit runs once an ended or abandoned stream is collected', async () => {
    await collectUntil(() => addon.liveAsyncIterators() === 0)
    const before = addon.liveAsyncIterators()
    const kept = []
    await (async () => {
      for (let i = 0; i < 5; i++) await addon.upperStream('a b c', 2).getReader().read()
      for (let i = 0; i < 5; i++) addon.upperStream('abc', 1)
      // Cancelled or finished, but the stream object is still referenced.
      for (let i = 0; i < 5; i++) {
        const stream = addon.upperStream('a b c', 2)
        await stream.cancel()
        kept.push(stream)
      }
      const done = addon.upperStream('ab', 1)
      await readAll(done)
      kept.push(done)
    })()
    assert.ok(await collectUntil(() => addon.liveAsyncIterators() <= before), `live=${addon.liveAsyncIterators()} before=${before}`)
    assert.equal(kept.length, 6)
  })
})
