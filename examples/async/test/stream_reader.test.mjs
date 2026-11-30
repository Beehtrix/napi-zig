import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { addon } from '../load.mjs'

const bytes = (...chunks) => new ReadableStream({
  start(controller) {
    for (const chunk of chunks) controller.enqueue(new Uint8Array(chunk))
    controller.close()
  },
})

/// A stream of any values (ReadableStream.from is not everywhere).
const values = (...items) => new ReadableStream({
  start(controller) {
    for (const item of items) controller.enqueue(item)
    controller.close()
  },
})

/// (Promise.withResolvers is not in Node.js 20.)
function withResolvers() {
  let resolve
  const promise = new Promise((r) => { resolve = r })
  return { promise, resolve }
}

/// A stream whose reader's read() never settles; `pulled` resolves once a
/// read is in flight.
function neverSettling(cancel) {
  const { promise: pulled, resolve } = withResolvers()
  const stream = new ReadableStream()
  stream.getReader = () => ({
    read() {
      resolve()
      return new Promise(() => {})
    },
    ...(cancel ? { cancel } : {}),
    releaseLock() {},
  })
  return { stream, pulled }
}

describe('napi.ReadableStreamReader', () => {
  test('reads a byte stream to the end', async () => {
    assert.deepEqual(await addon.countBytes(bytes([1, 2, 3], [4], [])), { total: 4, chunks: 3 })
    assert.deepEqual(await addon.countBytes(bytes()), { total: 0, chunks: 0 })
  })

  test('chunks come one read at a time, as the consumer asks', async () => {
    let pulls = 0
    const stream = new ReadableStream({
      pull(controller) {
        pulls++
        if (pulls > 50) controller.close()
        else controller.enqueue(new Uint8Array(pulls))
      },
    }, { highWaterMark: 0 })
    assert.deepEqual(await addon.countBytes(stream), { total: 1275, chunks: 50 })
    assert.equal(pulls, 51)
  })

  test('chunks are converted like arguments', async () => {
    assert.equal(await addon.joinStrings(values('a', 'b', 'c')), 'a,b,c')
    await assert.rejects(addon.joinStrings(values('a', 1)), TypeError)
  })

  test('the stream is locked by the call', async () => {
    const stream = bytes([1])
    const counted = addon.countBytes(stream)
    assert.equal(stream.locked, true)
    assert.throws(() => stream.getReader(), TypeError)
    await counted
  })

  test('a stream error rejects the task with that very error', async () => {
    const boom = new Error('boom')
    let pulls = 0
    const stream = new ReadableStream({
      pull(controller) {
        if (pulls++ === 0) controller.enqueue(new Uint8Array([1]))
        else controller.error(boom)
      },
    })
    await assert.rejects(addon.countBytes(stream), (err) => err === boom)
    // Anything can be the reason, and is not inspected.
    const odd = { get message() { throw new Error('never read') } }
    await assert.rejects(addon.countBytes(new ReadableStream({ start: (c) => c.error(odd) })), (err) => err === odd)
  })

  test('a read() that throws rejects the task', async () => {
    const stream = new ReadableStream()
    stream.getReader = () => ({ read() { throw new RangeError('sync') }, releaseLock() {} })
    await assert.rejects(addon.countBytes(stream), RangeError)
  })

  test('a value that is not a stream is a TypeError', () => {
    assert.throws(() => addon.countBytes({}), TypeError)
    assert.throws(() => addon.countBytes(42), TypeError)
  })

  test('cancel from the pool thread cancels the source once, with the reason', async () => {
    const cancels = []
    let pulls = 0
    const stream = new ReadableStream({
      pull(controller) { controller.enqueue(new Uint8Array([++pulls])) },
      cancel(reason) { cancels.push(reason) },
    }, { highWaterMark: 0 })
    assert.equal(await addon.readFirst(stream, 3, 'enough'), 3)
    assert.deepEqual(cancels, ['enough'])
    assert.equal(pulls, 3)
    assert.equal(stream.locked, true)

    const noReason = []
    await addon.readFirst(new ReadableStream({ cancel: (...args) => noReason.push(args) }), 0)
    assert.deepEqual(noReason, [[undefined]])
  })

  test('a failing cancel rejects with its error', async () => {
    const stream = new ReadableStream({ cancel() { throw new Error('cancel threw') } })
    await assert.rejects(addon.readFirst(stream, 0), { message: 'cancel threw' })
    const custom = new ReadableStream()
    custom.getReader = () => ({ read: () => Promise.resolve({ done: true }), releaseLock() {} })
    await assert.rejects(addon.readFirst(custom, 0), { message: 'ReadableStream reader has no cancel method' })
  })

  test('cancelNow runs the source cancel before it returns and ends a waiting read', async () => {
    const log = []
    const { promise: pulled, resolve } = withResolvers()
    const stream = new ReadableStream({
      pull() { log.push('pull'); resolve() },
      cancel(reason) { log.push(`cancel ${reason}`) },
    }, { highWaterMark: 0 })
    const counter = new addon.StreamCounter(stream)
    const counted = counter.count()
    assert.throws(() => counter.count(), /already called/)
    await pulled
    const closed = counter.close('stop')
    log.push('returned')
    assert.deepEqual(log, ['pull', 'cancel stop', 'returned'])
    assert.equal(counter.ended(), true)
    await closed
    assert.deepEqual(await counted, { total: 0, chunks: 0 })
  })

  test('cancelNow ends a read that never settles, and throws what cancel throws', async () => {
    for (const cancel of [undefined, () => { throw new Error('cancel threw') }]) {
      const { stream, pulled } = neverSettling(cancel)
      const counter = new addon.StreamCounter(stream)
      const counted = counter.count()
      await pulled
      assert.throws(() => counter.close(), { message: cancel ? 'cancel threw' : 'ReadableStream reader has no cancel method' })
      assert.deepEqual(await counted, { total: 0, chunks: 0 })
    }
    // A cancel that returns a thenable is followed like await.
    const rejecting = neverSettling(() => ({ then(_, reject) { reject(new Error('later')) } }))
    const counter = new addon.StreamCounter(rejecting.stream)
    const counted = counter.count()
    await rejecting.pulled
    await assert.rejects(counter.close(), { message: 'later' })
    assert.deepEqual(await counted, { total: 0, chunks: 0 })
  })

  test('many streams read at once without holding pool threads', async () => {
    const controllers = []
    const streams = Array.from({ length: 32 }, () => new ReadableStream({ start: (c) => { controllers.push(c) } }))
    const counted = streams.map((s) => addon.countBytes(s))
    // Everything waits on JS; the pool is free.
    assert.equal(await addon.fibAsync(15), 610)
    for (const c of controllers) { c.enqueue(new Uint8Array(2)); c.close() }
    assert.deepEqual(await Promise.all(counted), Array(32).fill({ total: 2, chunks: 1 }))
  })
})
