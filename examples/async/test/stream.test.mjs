import { test, describe } from 'node:test'
import assert from 'node:assert/strict'
import { Duplex, Readable, Writable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { addon, gc } from '../load.mjs'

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
