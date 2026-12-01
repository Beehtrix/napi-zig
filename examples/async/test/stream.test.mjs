import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { Duplex, Readable, Writable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { addon, gc, runtime } from '../load.mjs'

const { Tally } = addon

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

function checksum(...chunks) {
  let sum = 0
  for (const chunk of chunks) {
    for (const byte of typeof chunk === 'string' ? new TextEncoder().encode(chunk) : chunk) sum = (Math.imul(sum, 31) + byte) >>> 0
  }
  return sum
}

async function readAll(readable) {
  const items = []
  const reader = readable.getReader()
  for (;;) {
    const { value, done } = await reader.read()
    if (done) return items
    items.push(value)
  }
}

describe('AsyncIterator read-ahead', () => {
  test('without read-ahead a value is produced only when asked for', async () => {
    const it = addon.countTo(10, 0)
    assert.deepEqual(await it.next(), { value: 0, done: false })
    for (let i = 0; i < 20; i++) await turn()
    assert.equal(addon.countedSoFar(), 1)
  })

  test('the producer runs ahead, then pauses when the buffer is full', async () => {
    const it = addon.countTo(100, 4)
    assert.deepEqual(await it.next(), { value: 0, done: false })
    await eventually(() => addon.countedSoFar() === 5, `produced ${addon.countedSoFar()}, expected 1 taken + 4 buffered`)
    for (let i = 0; i < 20; i++) await turn()
    assert.equal(addon.countedSoFar(), 5, 'a full buffer pauses the producer')
    // Taking one makes room for one more.
    assert.deepEqual(await it.next(), { value: 1, done: false })
    await eventually(() => addon.countedSoFar() === 6, `produced ${addon.countedSoFar()}`)
    const rest = []
    for await (const n of it) rest.push(n)
    assert.deepEqual(rest, Array.from({ length: 98 }, (_, i) => i + 2))
  })

  test('concurrent next() calls and read-ahead', async () => {
    const it = addon.countTo(5, 2)
    const results = await Promise.all(Array.from({ length: 7 }, () => it.next()))
    assert.deepEqual(results.map((r) => r.value), [0, 1, 2, 3, 4, undefined, undefined])
  })

  test('errors arrive in order, after the values before them', async () => {
    const it = addon.countThenFail(3, 8)
    await eventually(() => true)
    const seen = []
    await assert.rejects(async () => {
      for await (const n of it) seen.push(n)
    }, { code: 'CountFailed' })
    assert.deepEqual(seen, [0, 1, 2])
    assert.deepEqual(await it.next(), { value: undefined, done: true })
  })

  test('return() drops what was read ahead', async () => {
    const it = addon.countTo(1_000, 8)
    for await (const n of it) {
      if (n === 2) break
    }
    for (let i = 0; i < 20; i++) await turn()
    assert.ok(addon.countedSoFar() <= 3 + 8 + 1, `produced ${addon.countedSoFar()}`)
    assert.deepEqual(await it.next(), { value: undefined, done: true })
  })

  test('feeds Readable.from with backpressure', async () => {
    const values = []
    await pipeline(Readable.from(addon.countTo(50, 16)), async function* (source) {
      for await (const n of source) values.push(n)
    })
    assert.deepEqual(values, Array.from({ length: 50 }, (_, i) => i))
  })
})

describe('Sink', () => {
  test('a WritableStream whose writes run in Zig', async () => {
    const tally = new Tally()
    const sink = tally.sink()
    assert.ok(sink instanceof WritableStream)
    const writer = sink.getWriter()
    await writer.write(new Uint8Array([1, 2, 3]))
    await writer.write('héllo')
    await writer.write(new Uint16Array([0x0102]).buffer)
    await writer.close()
    assert.equal(tally.bytes(), 3 + 6 + 2)
    assert.equal(tally.chunks(), 3)
    assert.equal(tally.checksum(), checksum(new Uint8Array([1, 2, 3]), 'héllo', new Uint8Array(new Uint16Array([0x0102]).buffer)))
    assert.equal(tally.closed(), true)
  })

  test('stream.pipeline, as a web stream and as a Node.js Writable', async () => {
    const chunks = Array.from({ length: 40 }, (_, i) => Buffer.from(`chunk ${i};`))
    const web = new Tally()
    await pipeline(Readable.from(chunks), web.sink(4))
    const node = new Tally()
    await pipeline(Readable.from(chunks), Writable.fromWeb(node.sink(4)))
    for (const tally of [web, node]) {
      assert.equal(tally.chunks(), 40)
      assert.equal(tally.checksum(), checksum(...chunks))
      assert.equal(tally.closed(), true)
    }
    const piped = new Tally()
    await new Blob(chunks).stream().pipeTo(piped.sink())
    assert.equal(piped.checksum(), checksum(...chunks))
  })

  test('backpressure: the queue is bounded by the high-water mark', async () => {
    const tally = new Tally()
    const writer = tally.sink(2).getWriter()
    assert.equal(writer.desiredSize, 2)
    const writes = [1, 2, 3, 4].map((n) => writer.write(new Uint8Array([n])))
    assert.ok(writer.desiredSize <= 0, `desiredSize ${writer.desiredSize}`)
    await Promise.all(writes)
    await writer.ready
    assert.equal(writer.desiredSize, 2)
    assert.equal(tally.checksum(), checksum(new Uint8Array([1, 2, 3, 4])), 'chunks are written in order')
    await writer.close()

    // The same through a Node.js Writable: write() says when to wait.
    const node = Writable.fromWeb(new Tally().sink(1), { highWaterMark: 1, objectMode: true })
    assert.equal(node.write(Buffer.from('a')), false)
    await new Promise((resolve) => node.once('drain', resolve))
    node.end()
  })

  test('errors from write error the stream', async () => {
    const tally = new Tally()
    const writer = tally.sink(1, 9).getWriter()
    await writer.write(new Uint8Array([1]))
    await assert.rejects(writer.write(new Uint8Array([2, 9])), { code: 'RejectedByte' })
    await assert.rejects(writer.write(new Uint8Array([3])), { code: 'RejectedByte' })
    await assert.rejects(writer.closed, { code: 'RejectedByte' })
    assert.equal(tally.closed(), false)

    await assert.rejects(pipeline(Readable.from([Buffer.from([1]), Buffer.from([9])]), new Tally().sink(1, 9)), { code: 'RejectedByte' })
    await assert.rejects(new Tally().sink().getWriter().write(42), TypeError)
  })

  test('early destroy aborts the sink', async () => {
    const tally = new Tally()
    const writer = tally.sink().getWriter()
    await writer.write('x')
    await writer.abort(new Error('stop'))
    assert.equal(tally.aborted(), true)
    assert.equal(tally.closed(), false)

    const other = new Tally()
    const node = Writable.fromWeb(other.sink())
    node.on('error', () => {})
    await new Promise((resolve) => node.write('y', resolve))
    node.destroy(new Error('stop'))
    await eventually(() => other.aborted(), 'destroy(error) aborts the web stream')
  })

  test('sinks and duplexes are released when collected', async () => {
    await collectUntil(() => addon.liveSinks() === 0)
    const before = addon.liveSinks()
    await (async () => {
      const tally = new Tally()
      for (let i = 0; i < 10; i++) {
        const writer = tally.sink().getWriter()
        await writer.write('abc')
        await writer.close()
      }
      for (let i = 0; i < 10; i++) tally.sink()
      for (let i = 0; i < 10; i++) {
        const { readable, writable } = addon.lineSplitter()
        const lines = readAll(readable)
        const writer = writable.getWriter()
        await writer.write('a\nb')
        await writer.close()
        assert.deepEqual(await lines, ['a', 'b'])
      }
      for (let i = 0; i < 10; i++) addon.lineSplitter()
    })()
    assert.ok(await collectUntil(() => addon.liveSinks() <= before), `live=${addon.liveSinks()} before=${before}`)
  })
})

describe('Duplex', () => {
  test('a readable/writable pair over one Zig value', async () => {
    const { readable, writable } = addon.lineSplitter()
    assert.ok(readable instanceof ReadableStream)
    assert.ok(writable instanceof WritableStream)
    const lines = readAll(readable)
    const writer = writable.getWriter()
    await writer.write('a\nb')
    await writer.write(new TextEncoder().encode('c\n'))
    await writer.write('d')
    await writer.close()
    assert.deepEqual(await lines, ['a', 'bc', 'd'])
  })

  test('a side reachable only through the other one is not collected', async () => {
    // Settles `promise` or fails after a while: a promise whose settling
    // side was collected never settles.
    const settled = (promise, what) => {
      let timer
      const late = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`${what} never settled`)), 5000)
      })
      return Promise.race([promise, late]).finally(() => clearTimeout(timer))
    }
    // Made in functions of their own so that no frame of the test holds the
    // side that is not returned.
    {
      // A read waits for input; only the writer is held.
      const { lines, writer } = (() => {
        const { readable, writable } = addon.lineSplitter()
        return { lines: readAll(readable), writer: writable.getWriter() }
      })()
      await collectUntil(() => false)
      await writer.write('a\nb')
      await writer.close()
      assert.deepEqual(await settled(lines, 'the read'), ['a', 'b'])
    }
    {
      // A write waits for the reader (nothing is read ahead); only the
      // reader is held.
      const { written, reader } = (() => {
        const { readable, writable } = addon.lineSplitter(0)
        const writer = writable.getWriter()
        const written = (async () => {
          await writer.write('a\nb')
          await writer.close()
        })()
        return { written, reader: readable.getReader() }
      })()
      await collectUntil(() => false)
      const lines = []
      for (;;) {
        const { value, done } = await settled(reader.read(), 'a read')
        if (done) break
        lines.push(value)
      }
      assert.deepEqual(lines, ['a', 'b'])
      await settled(written, 'the writes')
    }
  })

  test('pipeThrough and stream.pipeline', async () => {
    const text = Array.from({ length: 100 }, (_, i) => `line ${i}`).join('\n')
    const source = new Blob([text]).stream()
    assert.deepEqual(await readAll(source.pipeThrough(addon.lineSplitter())), text.split('\n'))

    const lines = []
    await pipeline(
      Readable.from(['x\ny', '\nz']),
      Duplex.fromWeb(addon.lineSplitter(), { objectMode: true }),
      async function* (source) {
        for await (const line of source) lines.push(line)
      },
    )
    assert.deepEqual(lines, ['x', 'y', 'z'])
  })

  test('backpressure: a slow reader holds back the writer', async () => {
    addon.maxLinesHeld()
    const { readable, writable } = addon.lineSplitter(1)
    const writer = writable.getWriter()
    const writes = Array.from({ length: 20 }, (_, i) => writer.write(`${i}\n`))
    for (let i = 0; i < 20; i++) await turn()
    assert.ok(writer.desiredSize <= 0, 'nobody reads, so the writable side reports backpressure')
    const reader = readable.getReader()
    const lines = []
    for (let i = 0; i < 20; i++) lines.push((await reader.read()).value)
    await Promise.all(writes)
    assert.deepEqual(lines, Array.from({ length: 20 }, (_, i) => `${i}`))
    assert.ok(addon.maxLinesHeld() <= 1, 'a write only runs once the output of the last one was read')
    await writer.close()
    assert.deepEqual(await reader.read(), { value: undefined, done: true })
  })

  test('an error on either side errors both', async () => {
    {
      const { readable, writable } = addon.lineSplitter()
      const writer = writable.getWriter()
      const reader = readable.getReader()
      writer.write('ok\nboom\nlater\n').catch(() => {})
      assert.deepEqual(await reader.read(), { value: 'ok', done: false })
      await assert.rejects(reader.read(), { code: 'Boom' })
      await assert.rejects(writer.closed, { code: 'Boom' })
    }
    {
      const { readable, writable } = addon.lineSplitter()
      const writer = writable.getWriter()
      const reader = readable.getReader()
      await assert.rejects(writer.write('a\0b'), { code: 'NulByte' })
      await assert.rejects(reader.read(), { code: 'NulByte' })
    }
  })

  test('cancelling one side ends the other', async () => {
    {
      const { readable, writable } = addon.lineSplitter()
      const writer = writable.getWriter()
      await readable.cancel(new Error('enough'))
      await assert.rejects(writer.write('more\n'), /enough/)
    }
    {
      const { readable, writable } = addon.lineSplitter()
      const reader = readable.getReader()
      await writable.getWriter().abort(new Error('gone'))
      await assert.rejects(reader.read(), /gone/)
    }
    {
      const duplex = Duplex.fromWeb(addon.lineSplitter(), { objectMode: true })
      duplex.write('a\n')
      duplex.destroy()
      await new Promise((resolve) => duplex.once('close', resolve))
    }
  })
})

describe('concurrent Duplex', () => {
  test('reads and writes run at the same time', async () => {
    addon.pipeStats()
    const { readable, writable } = addon.pipe(1)
    const reader = readable.getReader()
    const writer = writable.getWriter()
    // This read waits on the pool for a write; only a write step running
    // alongside it can deliver one.
    const first = reader.read()
    await writer.write('a')
    assert.deepEqual(await first, { value: 'a', done: false })
    // And a write that waits in Zig for room (the pipe holds one message)
    // is let through by a read.
    await writer.write('b')
    const blocked = writer.write('c')
    assert.deepEqual(await reader.read(), { value: 'b', done: false })
    await blocked
    assert.deepEqual(await reader.read(), { value: 'c', done: false })
    await writer.close()
    assert.deepEqual(await reader.read(), { value: undefined, done: true })
    assert.equal(addon.pipeStats().maxHeld, 1, 'the pipe never holds more than its capacity')
  })

  test('the writable side does not wait for the reader', async () => {
    const { readable, writable } = addon.pipe(8)
    const writer = writable.getWriter()
    // Unlike a transform, nothing here is read until every write is done.
    for (let i = 0; i < 8; i++) await writer.write(`m${i}`)
    await writer.close()
    assert.deepEqual(await readAll(readable), Array.from({ length: 8 }, (_, i) => `m${i}`))
  })

  test('backpressure on both sides', async () => {
    addon.pipeStats()
    const { readable, writable } = addon.pipe(4, 2)
    const writer = writable.getWriter()
    const writes = Array.from({ length: 7 }, (_, i) => writer.write(`${i}`))
    // Two messages fit in the readable's queue and four in the pipe...
    await Promise.all(writes.slice(0, 6))
    // ...so the seventh waits, and the writable side reports it.
    assert.ok(writer.desiredSize <= 0, `desiredSize ${writer.desiredSize}`)
    const stats = addon.pipeStats()
    assert.equal(stats.taken, 2, 'the readable side runs only its high-water mark ahead of the reader')
    assert.equal(stats.maxHeld, 4)
    const reader = readable.getReader()
    const values = []
    for (let i = 0; i < 7; i++) values.push((await reader.read()).value)
    await writes[6]
    assert.deepEqual(values, ['0', '1', '2', '3', '4', '5', '6'])
    await writer.close()
    assert.deepEqual(await reader.read(), { value: undefined, done: true })
  })

  test('half-closed either way', async () => {
    {
      // The writable side ends; the readable side drains what is left.
      const { readable, writable } = addon.pipe()
      const writer = writable.getWriter()
      await writer.write('x')
      await writer.write('y')
      await writer.close()
      assert.deepEqual(await readAll(readable), ['x', 'y'])
    }
    {
      // The readable side ends on its own; writes still go through.
      const { readable, writable } = addon.pipe()
      const writer = writable.getWriter()
      await writer.write('a')
      await writer.write('end')
      assert.deepEqual(await readAll(readable), ['a'])
      await writer.write('more')
      await writer.close()
    }
  })

  test('pipeline through Duplex.fromWeb', async () => {
    const lines = []
    await pipeline(
      Readable.from(['one', 'two', 'three']),
      Duplex.fromWeb(addon.pipe(2), { objectMode: true }),
      async function* (source) {
        for await (const line of source) lines.push(line)
      },
    )
    assert.deepEqual(lines, ['one', 'two', 'three'])
  })

  test('an error on either side errors both and wakes the other', async () => {
    addon.pipeStats()
    {
      const { readable, writable } = addon.pipe()
      const writer = writable.getWriter()
      const reader = readable.getReader()
      await writer.write('ok')
      await writer.write('boom')
      assert.deepEqual(await reader.read(), { value: 'ok', done: false })
      await assert.rejects(reader.read(), { code: 'Boom' })
      await assert.rejects(writer.closed, { code: 'Boom' })
    }
    {
      // The read is waiting on the pool when the write fails.
      const { readable, writable } = addon.pipe()
      const writer = writable.getWriter()
      const reader = readable.getReader()
      const waiting = reader.read()
      await assert.rejects(writer.write('refused'), { code: 'Refused' })
      await assert.rejects(waiting, { code: 'Refused' })
    }
    assert.equal(addon.pipeStats().aborts, 2, 'abort runs on teardown')
  })

  test('abort and cancel wake a blocked step', async () => {
    addon.pipeStats()
    {
      // A read waiting for input, and the writable side is aborted.
      const { readable, writable } = addon.pipe()
      const reader = readable.getReader()
      const waiting = reader.read()
      await writable.getWriter().abort(new Error('gone'))
      await assert.rejects(waiting, /gone/)
    }
    {
      // A write waiting for room, and the readable side is cancelled: the
      // write fails because abort woke it, and reports why.
      const { readable, writable } = addon.pipe(1)
      const writer = writable.getWriter()
      await writer.write('a')
      const waiting = writer.write('b')
      const reason = new Error('enough')
      const rejected = assert.rejects(waiting, (err) => err === reason)
      await readable.cancel(reason)
      await rejected
      await assert.rejects(writer.write('c'), (err) => err === reason)
    }
    {
      // A write waiting for room, and the writable side is aborted: the
      // streams only call the sink's abort once the write is over, so the
      // stream is torn down as abort() is called.
      const { readable, writable } = addon.pipe(1)
      const writer = writable.getWriter()
      const reader = readable.getReader()
      await writer.write('a')
      const waiting = writer.write('b')
      const reason = new Error('stop')
      const aborting = writer.abort(reason)
      await assert.rejects(waiting, (err) => err === reason)
      await aborting
      await assert.rejects(reader.read(), (err) => err === reason)
    }
    assert.equal(addon.pipeStats().aborts, 3)
    {
      const duplex = Duplex.fromWeb(addon.pipe(), { objectMode: true })
      duplex.write('a')
      duplex.destroy()
      await new Promise((resolve) => duplex.once('close', resolve))
    }
  })

  test('a waiting read keeps its stream alive', async () => {
    let received
    const arrived = new Promise((resolve) => { received = resolve })
    const writer = (() => {
      const { readable, writable } = addon.pipe()
      // Only the stream itself leads to this reader.
      readable.getReader().read().then(({ value }) => received(value))
      return writable.getWriter()
    })()
    for (let i = 0; i < 10; i++) {
      gc()
      await new Promise((resolve) => setImmediate(resolve))
    }
    await writer.write('late')
    assert.equal(await arrived, 'late')
    await writer.close()
  })

  test('abandoned pipes are released', async () => {
    await collectUntil(() => addon.liveSinks() === 0)
    const before = addon.liveSinks()
    await (async () => {
      for (let i = 0; i < 10; i++) {
        const { readable, writable } = addon.pipe()
        const writer = writable.getWriter()
        await writer.write('a')
        await writer.close()
        assert.deepEqual(await readAll(readable), ['a'])
      }
      // Never read: nothing runs on the pool for these.
      for (let i = 0; i < 10; i++) addon.pipe()
      // A read was waiting; cancelling it wakes it up.
      for (let i = 0; i < 10; i++) {
        const reader = addon.pipe().readable.getReader()
        const waiting = reader.read()
        await reader.cancel(new Error('stop'))
        await waiting
      }
    })()
    assert.ok(await collectUntil(() => addon.liveSinks() <= before), `live=${addon.liveSinks()} before=${before}`)
    // The pool is free again.
    assert.equal(await addon.fibAsync(10), 55)
  })
})

describe('concurrent Duplex whose steps wait without a thread (napi.Poll)', () => {
  test('reads and writes wait for each other', async () => {
    const { readable, writable } = addon.channel(1)
    const reader = readable.getReader()
    const writer = writable.getWriter()
    // The read returns .pending and is woken by the write.
    const first = reader.read()
    await eventually(() => addon.channelStats().waitingReads >= 1, 'the read is parked')
    await writer.write('a')
    assert.deepEqual(await first, { value: 'a', done: false })
    // A write to the full channel is parked until a read makes room.
    await writer.write('b')
    const blocked = writer.write('c')
    await eventually(() => addon.channelStats().waitingWrites >= 1, 'the write is parked')
    assert.deepEqual(await reader.read(), { value: 'b', done: false })
    await blocked
    assert.deepEqual(await reader.read(), { value: 'c', done: false })
    // close (on the pool) wakes a parked read, which then ends.
    const last = reader.read()
    await writer.close()
    assert.deepEqual(await last, { value: undefined, done: true })
  })

  test('more waiting channels than pool threads all progress', async () => {
    // Node.js runs 4 pool threads unless told otherwise; with steps that
    // blocked, the fifth waiting read would never run.
    const count = 32
    const channels = Array.from({ length: count }, () => addon.channel(1))
    const before = addon.channelStats().waitingReads
    const reads = channels.map((c) => c.readable.getReader().read())
    await eventually(() => addon.channelStats().waitingReads - before === count, 'every read is parked')
    assert.equal(await addon.fibAsync(15), 610, 'the pool is free while they wait')
    const writers = channels.map((c) => c.writable.getWriter())
    await Promise.all(writers.map((writer, i) => writer.write(`m${i}`)))
    assert.deepEqual((await Promise.all(reads)).map((r) => r.value), channels.map((_, i) => `m${i}`))
    await Promise.all(writers.map((writer) => writer.close()))
  })

  test('the same with a pool of two threads, in a process of its own', { timeout: 60_000 }, () => {
    const script = fileURLToPath(new URL('./many_waiting.mjs', import.meta.url))
    const args = runtime === 'deno' ? ['run', '--allow-all', script, '8'] : [script, '8']
    const result = spawnSync(process.execPath, args, {
      encoding: 'utf8',
      env: { ...process.env, UV_THREADPOOL_SIZE: '2' },
    })
    assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`)
    const report = JSON.parse(result.stdout.trim().split('\n').pop())
    assert.equal(report.fibWhileReading, 6765)
    assert.equal(report.fibWhileWriting, 6765)
    assert.deepEqual(report.received, Array.from({ length: 8 }, (_, i) => `r${i}`))
    assert.deepEqual(report.drained, Array.from({ length: 8 }, (_, i) => [`a${i}`, `b${i}`]).flat())
    assert.ok(report.ended)
    // The same for async iterators and sinks.
    assert.equal(report.fibWhileIterating, 6765)
    assert.deepEqual(report.fed, Array.from({ length: 8 }, (_, i) => `f${i}`))
    assert.equal(report.fibWhileSinking, 6765)
    assert.deepEqual(report.flushed, Array.from({ length: 8 }, (_, i) => [`x${i}`, `y${i}`]).flat())
    // (And it exited by itself: nothing stayed parked.)
  })

  test('backpressure, half-close and pipeline', async () => {
    {
      const { readable, writable } = addon.channel(4, 2)
      const writer = writable.getWriter()
      const writes = Array.from({ length: 7 }, (_, i) => writer.write(`${i}`))
      await Promise.all(writes.slice(0, 6))
      assert.ok(writer.desiredSize <= 0, `desiredSize ${writer.desiredSize}`)
      const reader = readable.getReader()
      const values = []
      for (let i = 0; i < 7; i++) values.push((await reader.read()).value)
      await writes[6]
      assert.deepEqual(values, ['0', '1', '2', '3', '4', '5', '6'])
      await writer.close()
      assert.deepEqual(await reader.read(), { value: undefined, done: true })
    }
    {
      // The readable side ends on its own; writes still go through.
      const { readable, writable } = addon.channel()
      const writer = writable.getWriter()
      await writer.write('a')
      await writer.write('end')
      assert.deepEqual(await readAll(readable), ['a'])
      await writer.write('more')
      await writer.close()
    }
    const lines = []
    await pipeline(
      Readable.from(Array.from({ length: 50 }, (_, i) => `line ${i}`)),
      Duplex.fromWeb(addon.channel(2), { objectMode: true }),
      async function* (source) {
        for await (const line of source) lines.push(line)
      },
    )
    assert.deepEqual(lines, Array.from({ length: 50 }, (_, i) => `line ${i}`))
  })

  test('errors, abort and cancel end parked steps', async () => {
    const abortsBefore = addon.channelStats().aborts
    {
      // An error from the write side ends the parked read.
      const { readable, writable } = addon.channel()
      const writer = writable.getWriter()
      const reader = readable.getReader()
      const waiting = reader.read()
      await eventually(() => addon.channelStats().waitingReads >= 1, 'the read is parked')
      await assert.rejects(writer.write('refused'), { code: 'Refused' })
      await assert.rejects(waiting, { code: 'Refused' })
    }
    {
      // An error from the read side ends the parked write.
      const { readable, writable } = addon.channel(1)
      const writer = writable.getWriter()
      const reader = readable.getReader()
      await writer.write('boom')
      const waiting = writer.write('next')
      await eventually(() => addon.channelStats().waitingWrites >= 1, 'the write is parked')
      await assert.rejects(reader.read(), { code: 'Boom' })
      await assert.rejects(waiting, { code: 'Boom' })
    }
    {
      // Aborting the writable ends a parked read.
      const { readable, writable } = addon.channel()
      const waiting = readable.getReader().read()
      await eventually(() => addon.channelStats().waitingReads >= 1, 'the read is parked')
      await writable.getWriter().abort(new Error('gone'))
      await assert.rejects(waiting, /gone/)
    }
    {
      // Cancelling the readable ends a parked write, with the reason.
      const { readable, writable } = addon.channel(1)
      const writer = writable.getWriter()
      await writer.write('a')
      const waiting = writer.write('b')
      await eventually(() => addon.channelStats().waitingWrites >= 1, 'the write is parked')
      const reason = new Error('enough')
      const rejected = assert.rejects(waiting, (err) => err === reason)
      await readable.cancel(reason)
      await rejected
      await assert.rejects(writer.write('c'), (err) => err === reason)
    }
    {
      // The same while the write is still running: whether it returns
      // .pending or fails because abort ran, it reports the reason.
      for (let i = 0; i < 20; i++) {
        const { readable, writable } = addon.channel(1)
        const writer = writable.getWriter()
        await writer.write('a')
        const waiting = writer.write('b')
        const reason = new Error(`enough ${i}`)
        const rejected = assert.rejects(waiting, (err) => err === reason)
        await readable.cancel(reason)
        await rejected
      }
    }
    {
      // Aborting the writable ends a parked write, with the reason.
      const { readable, writable } = addon.channel(1)
      const writer = writable.getWriter()
      const reader = readable.getReader()
      await writer.write('a')
      const waiting = writer.write('b')
      await eventually(() => addon.channelStats().waitingWrites >= 1, 'the write is parked')
      const reason = new Error('stop')
      const rejected = assert.rejects(waiting, (err) => err === reason)
      await writer.abort(reason)
      await rejected
      await assert.rejects(reader.read(), (err) => err === reason)
    }
    assert.equal(addon.channelStats().aborts - abortsBefore, 25, 'abort runs on every teardown')
    assert.deepEqual([addon.channelStats().waitingReads, addon.channelStats().waitingWrites], [0, 0])
  })

  test('a parked read keeps its stream alive', async () => {
    let received
    const arrived = new Promise((resolve) => { received = resolve })
    const writer = (() => {
      const { readable, writable } = addon.channel()
      // Only the stream itself leads to this reader.
      readable.getReader().read().then(({ value }) => received(value))
      return writable.getWriter()
    })()
    await eventually(() => addon.channelStats().waitingReads >= 1, 'the read is parked')
    for (let i = 0; i < 10; i++) {
      gc()
      await new Promise((resolve) => setImmediate(resolve))
    }
    await writer.write('late')
    assert.equal(await arrived, 'late')
    await writer.close()
  })

  test('abandoned channels are released', async () => {
    await collectUntil(() => addon.liveSinks() === 0)
    const before = addon.liveSinks()
    await (async () => {
      for (let i = 0; i < 10; i++) {
        const { readable, writable } = addon.channel()
        const writer = writable.getWriter()
        await writer.write('a')
        await writer.close()
        assert.deepEqual(await readAll(readable), ['a'])
      }
      // Never read or written.
      for (let i = 0; i < 10; i++) addon.channel()
      // A read was parked; cancelling it ends it.
      for (let i = 0; i < 10; i++) {
        const reader = addon.channel().readable.getReader()
        const waiting = reader.read()
        await eventually(() => addon.channelStats().waitingReads >= 1, 'the read is parked')
        await reader.cancel(new Error('stop'))
        await waiting
      }
      // Woken from the JS thread after its writer went away: the wake
      // that is still on its way must not outlive the channel's memory.
      for (let i = 0; i < 10; i++) {
        const { readable, writable } = addon.channel()
        const reading = readable.getReader().read()
        await eventually(() => addon.channelStats().waitingReads >= 1, 'the read is parked')
        const writer = writable.getWriter()
        await writer.write('x')
        await reading
        await writer.close()
      }
    })()
    assert.ok(await collectUntil(() => addon.liveSinks() <= before), `live=${addon.liveSinks()} before=${before}`)
    assert.equal(await addon.fibAsync(10), 55)
  })
})

describe('AsyncIterator whose steps wait without a thread (napi.Poll)', () => {
  test('a step waits for a push, from JS or from another thread', async () => {
    const feed = new addon.Feed()
    const it = feed.reader()
    assert.throws(() => feed.reader(), { code: 'AlreadyReading' })
    const base = addon.feedWaitingReads()
    const first = it.next()
    await eventually(() => addon.feedWaitingReads() === base + 1, 'the read is parked')
    feed.push('a')
    assert.deepEqual(await first, { value: 'a', done: false })
    const second = it.next()
    await eventually(() => addon.feedWaitingReads() === base + 1, 'the read is parked')
    feed.pushFromThread('b')
    assert.deepEqual(await second, { value: 'b', done: false })
    // Pushed before the read: no waiting at all.
    feed.push('c')
    feed.push('d')
    const third = it.next()
    feed.end()
    assert.deepEqual(await third, { value: 'c', done: false })
    const rest = []
    for await (const message of it) rest.push(message)
    assert.deepEqual(rest, ['d'])
    assert.equal(addon.feedWaitingReads(), base)
    // The reader ran its deinit at the end (1.15), giving the feed back.
    assert.deepEqual(await feed.reader().next(), { value: undefined, done: true })
  })

  test('read-ahead parks, an error comes in order', async () => {
    const feed = new addon.Feed()
    const it = feed.reader(4)
    const base = addon.feedWaitingReads()
    feed.push('a')
    assert.deepEqual(await it.next(), { value: 'a', done: false })
    // The producer runs ahead and parks on the empty feed.
    await eventually(() => addon.feedWaitingReads() === base + 1, 'the read-ahead step is parked')
    feed.push('b')
    feed.push('c')
    assert.deepEqual(await it.next(), { value: 'b', done: false })
    assert.deepEqual(await it.next(), { value: 'c', done: false })
    feed.push('d')
    feed.fail()
    assert.deepEqual(await it.next(), { value: 'd', done: false })
    await assert.rejects(it.next(), { code: 'FeedFailed' })
    assert.deepEqual(await it.next(), { value: undefined, done: true })
  })

  test('more waiting iterators than pool threads all progress', async () => {
    const count = 32
    const feeds = Array.from({ length: count }, () => new addon.Feed())
    const iterators = feeds.map((feed) => feed.reader())
    const base = addon.feedWaitingReads()
    const reads = iterators.map((it) => it.next())
    await eventually(() => addon.feedWaitingReads() - base === count, 'every read is parked')
    assert.equal(await addon.fibAsync(15), 610, 'the pool is free while they wait')
    // (A few wakes from threads of their own: on threaded wasm each is a
    // Web Worker.)
    feeds.forEach((feed, i) => (i % 8 ? feed.push(`m${i}`) : feed.pushFromThread(`m${i}`)))
    assert.deepEqual((await Promise.all(reads)).map((r) => r.value), feeds.map((_, i) => `m${i}`))
    for (const feed of feeds) feed.end()
    assert.ok((await Promise.all(iterators.map((it) => it.next()))).every((r) => r.done))
  })

  test('return() ends a parked step', async () => {
    {
      const feed = new addon.Feed()
      const it = feed.reader()
      const waiting = it.next()
      await eventually(() => addon.feedWaitingReads() >= 1, 'the read is parked')
      assert.deepEqual(await it.return(), { value: undefined, done: true })
      assert.deepEqual(await waiting, { value: undefined, done: true })
      assert.deepEqual(await it.next(), { value: undefined, done: true })
      // Nothing runs the step again.
      feed.push('late')
      for (let i = 0; i < 10; i++) await turn()
      assert.deepEqual(await it.next(), { value: undefined, done: true })
    }
    {
      // `break` out of for await, with a read-ahead step parked.
      const feed = new addon.Feed()
      const it = feed.reader(2)
      feed.push('x')
      feed.push('stop')
      const seen = []
      for await (const message of it) {
        seen.push(message)
        if (message === 'stop') {
          await eventually(() => addon.feedWaitingReads() >= 1, 'the read-ahead step is parked')
          break
        }
      }
      assert.deepEqual(seen, ['x', 'stop'])
      assert.deepEqual(await it.next(), { value: undefined, done: true })
    }
    {
      // Readable.from(it).destroy() while a read is parked.
      const feed = new addon.Feed()
      const it = feed.reader()
      const readable = Readable.from(it)
      readable.on('data', () => {})
      await eventually(() => addon.feedWaitingReads() >= 1, 'the read is parked')
      readable.destroy()
      await new Promise((resolve) => readable.once('close', resolve))
      assert.deepEqual(await it.next(), { value: undefined, done: true })
    }
    if (typeof ReadableStream.from === 'function') {
      // ReadableStream.from(it), cancelled while a read is parked.
      const feed = new addon.Feed()
      const it = feed.reader()
      const reader = ReadableStream.from(it).getReader()
      const waiting = reader.read()
      await eventually(() => addon.feedWaitingReads() >= 1, 'the read is parked')
      await reader.cancel(new Error('enough'))
      assert.deepEqual(await waiting, { value: undefined, done: true })
      assert.deepEqual(await it.next(), { value: undefined, done: true })
    }
  })

  test('a parked read keeps its iterator alive', async () => {
    const feed = new addon.Feed()
    let received
    const arrived = new Promise((resolve) => { received = resolve })
    ;(() => {
      // Only the pending step leads to this iterator.
      feed.reader().next().then(({ value }) => received(value))
    })()
    await eventually(() => addon.feedWaitingReads() >= 1, 'the read is parked')
    for (let i = 0; i < 10; i++) {
      gc()
      await new Promise((resolve) => setImmediate(resolve))
    }
    feed.push('late')
    assert.equal(await arrived, 'late')
  })

  test('abandoned iterators are released', async () => {
    await collectUntil(() => addon.liveAsyncIterators() === 0)
    const before = addon.liveAsyncIterators()
    await (async () => {
      // Never read.
      for (let i = 0; i < 10; i++) new addon.Feed().reader()
      // Read to the end.
      for (let i = 0; i < 10; i++) {
        const feed = new addon.Feed()
        const it = feed.reader()
        feed.push('a')
        feed.end()
        for await (const message of it) assert.equal(message, 'a')
      }
      // A parked read, ended by return().
      for (let i = 0; i < 10; i++) {
        const it = new addon.Feed().reader()
        const waiting = it.next()
        await eventually(() => addon.feedWaitingReads() >= 1, 'the read is parked')
        await it.return()
        await waiting
      }
      // A parked read-ahead step that nobody waits for: collecting the
      // iterator ends it.
      for (let i = 0; i < 10; i++) {
        const feed = new addon.Feed()
        const it = feed.reader(1)
        feed.push('a')
        assert.deepEqual(await it.next(), { value: 'a', done: false })
        await eventually(() => addon.feedWaitingReads() >= 1, 'the read-ahead step is parked')
      }
    })()
    assert.ok(await collectUntil(() => addon.liveAsyncIterators() <= before && addon.feedWaitingReads() === 0),
      `live=${addon.liveAsyncIterators()} before=${before} waiting=${addon.feedWaitingReads()}`)
    assert.equal(await addon.fibAsync(10), 55)
  })
})

describe('Sink whose steps wait without a thread (napi.Poll)', () => {
  test('writes wait for room, close waits for the flush', async () => {
    const outbox = new addon.Outbox(1)
    const base = addon.outboxStats()
    const writer = outbox.sink().getWriter()
    await writer.write('a')
    const blocked = writer.write('b')
    await eventually(() => addon.outboxStats().waitingWrites === base.waitingWrites + 1, 'the write is parked')
    assert.equal(outbox.take(), 'a')
    await blocked
    const closing = writer.close()
    await eventually(() => addon.outboxStats().waitingCloses === base.waitingCloses + 1, 'the close is parked')
    assert.equal(outbox.closed(), false)
    assert.equal(outbox.take(), 'b')
    await closing
    assert.equal(outbox.closed(), true)
    assert.equal(outbox.take(), null)
  })

  test('stream.pipeline into a sink that waits', async () => {
    const outbox = new addon.Outbox(2)
    const taken = []
    const draining = (async () => {
      while (!outbox.closed()) {
        const message = outbox.take()
        if (message === null) await turn()
        else taken.push(message)
      }
    })()
    const messages = Array.from({ length: 50 }, (_, i) => `m${i}`)
    await pipeline(Readable.from(messages), outbox.sink())
    await draining
    assert.deepEqual(taken, messages)
  })

  test('more waiting sinks than pool threads all progress', async () => {
    const count = 32
    const outboxes = Array.from({ length: count }, () => new addon.Outbox(1))
    const writers = outboxes.map((outbox) => outbox.sink().getWriter())
    await Promise.all(writers.map((writer, i) => writer.write(`a${i}`)))
    const base = addon.outboxStats().waitingWrites
    const writes = writers.map((writer, i) => writer.write(`b${i}`))
    await eventually(() => addon.outboxStats().waitingWrites - base === count, 'every write is parked')
    assert.equal(await addon.fibAsync(15), 610, 'the pool is free while they wait')
    assert.deepEqual(outboxes.map((outbox) => outbox.take()), outboxes.map((_, i) => `a${i}`))
    await Promise.all(writes)
    const closes = writers.map((writer) => writer.close())
    assert.deepEqual(outboxes.map((outbox) => outbox.take()), outboxes.map((_, i) => `b${i}`))
    await Promise.all(closes)
  })

  test('errors and abort end parked steps, with the reason', async () => {
    const abortsBefore = addon.outboxStats().aborts
    {
      const writer = new addon.Outbox().sink().getWriter()
      await assert.rejects(writer.write('refused'), { code: 'Refused' })
      await assert.rejects(writer.closed, { code: 'Refused' })
    }
    {
      // A parked write, and the writer aborts: the write reports why, then
      // the sink's abort runs.
      const outbox = new addon.Outbox(1)
      const writer = outbox.sink().getWriter()
      await writer.write('a')
      const waiting = writer.write('b')
      await eventually(() => addon.outboxStats().waitingWrites >= 1, 'the write is parked')
      const reason = new Error('stop')
      const rejected = assert.rejects(waiting, (err) => err === reason)
      await writer.abort(reason)
      await rejected
      await assert.rejects(writer.closed, (err) => err === reason)
    }
    {
      // A parked close (a flush), and the writer aborts.
      const outbox = new addon.Outbox(1)
      const writer = outbox.sink().getWriter()
      await writer.write('a')
      const closing = writer.close()
      await eventually(() => addon.outboxStats().waitingCloses >= 1, 'the close is parked')
      const reason = new Error('give up')
      const rejected = assert.rejects(closing, (err) => err === reason)
      // (A close that fails rejects the pending abort with its error, and
      // the streams call the sink's abort no more.)
      await assert.rejects(writer.abort(reason), (err) => err === reason)
      await rejected
      assert.equal(outbox.closed(), false)
    }
    {
      // The same while the write still runs, many times over: it reports
      // the reason whether it returns .pending or fails on the abort.
      for (let i = 0; i < 20; i++) {
        const outbox = new addon.Outbox(1)
        const writer = outbox.sink().getWriter()
        await writer.write('a')
        const waiting = writer.write('b')
        const reason = new Error(`stop ${i}`)
        const rejected = assert.rejects(waiting, (err) => err === reason)
        await writer.abort(reason)
        await rejected
      }
    }
    {
      // A Node.js Writable over the sink, destroyed while a write is parked.
      const outbox = new addon.Outbox(1)
      const node = Writable.fromWeb(outbox.sink(), { objectMode: true })
      node.on('error', () => {})
      node.write('a')
      node.write('b')
      await eventually(() => addon.outboxStats().waitingWrites >= 1, 'the write is parked')
      node.destroy(new Error('stop'))
      await new Promise((resolve) => node.once('close', resolve))
    }
    await eventually(() => addon.outboxStats().aborts - abortsBefore === 22, `aborts ${addon.outboxStats().aborts - abortsBefore}`)
    await eventually(() => addon.outboxStats().waitingWrites === 0, 'no write waits')
  })

  test('a parked write keeps its sink alive', async () => {
    const outbox = new addon.Outbox(1)
    const written = (() => {
      const writer = outbox.sink().getWriter()
      writer.write('a')
      // Only the pending step leads to this writer.
      return writer.write('b').then(() => 'written')
    })()
    await eventually(() => addon.outboxStats().waitingWrites >= 1, 'the write is parked')
    for (let i = 0; i < 10; i++) {
      gc()
      await new Promise((resolve) => setImmediate(resolve))
    }
    assert.equal(outbox.take(), 'a')
    assert.equal(await written, 'written')
    assert.equal(outbox.take(), 'b')
  })

  test('abandoned sinks are released', async () => {
    await collectUntil(() => addon.liveSinks() === 0)
    const before = addon.liveSinks()
    await (async () => {
      const outbox = new addon.Outbox(1)
      // Never written.
      for (let i = 0; i < 10; i++) outbox.sink()
      // Written and closed, after waiting.
      for (let i = 0; i < 10; i++) {
        const writer = outbox.sink().getWriter()
        await writer.write('a')
        const second = writer.write('b')
        await eventually(() => addon.outboxStats().waitingWrites >= 1, 'the write is parked')
        outbox.take()
        await second
        const closing = writer.close()
        await eventually(() => addon.outboxStats().waitingCloses >= 1, 'the close is parked')
        outbox.take()
        await closing
      }
      // A parked write, aborted.
      for (let i = 0; i < 10; i++) {
        const writer = new addon.Outbox(1).sink().getWriter()
        await writer.write('a')
        const waiting = writer.write('b')
        await eventually(() => addon.outboxStats().waitingWrites >= 1, 'the write is parked')
        const settled = waiting.catch(() => {})
        await writer.abort(new Error('stop'))
        await settled
      }
    })()
    assert.ok(await collectUntil(() => addon.liveSinks() <= before), `live=${addon.liveSinks()} before=${before}`)
    assert.equal(await addon.fibAsync(10), 55)
  })
})
