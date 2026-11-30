// Child process of stream.test.mjs ('more waiting channels than pool
// threads'): run with a tiny thread pool (UV_THREADPOOL_SIZE=2 under
// Node.js), it parks `count` reads and then `count` writes of
// `addon.channel()` at once, then `count` reads of async iterators
// (`Feed`) and `count` writes and closes of sinks (`Outbox`), checks that
// the pool still runs other work meanwhile, lets them all complete, and
// exits on its own - which it can only do once nothing is parked any
// more. Prints one JSON line.
import { addon } from '../load.mjs'

const count = Number(process.argv[2] ?? 8)
const turn = () => new Promise((resolve) => setTimeout(resolve, 1))
async function until(condition) {
  while (!condition()) await turn()
}

const channels = Array.from({ length: count }, () => addon.channel(1))
const readers = channels.map((c) => c.readable.getReader())
const writers = channels.map((c) => c.writable.getWriter())

// Every read waits for a message; none holds a pool thread...
const reads = readers.map((reader) => reader.read())
await until(() => addon.channelStats().waitingReads === count)
// ...so the pool still runs other work while they wait.
const fibWhileReading = await addon.fibAsync(20)
await Promise.all(writers.map((writer, i) => writer.write(`r${i}`)))
const received = (await Promise.all(reads)).map((r) => r.value)

// The same for writes waiting for room (each channel holds one message).
await Promise.all(writers.map((writer, i) => writer.write(`a${i}`)))
const writes = writers.map((writer, i) => writer.write(`b${i}`))
await until(() => addon.channelStats().waitingWrites === count)
const fibWhileWriting = await addon.fibAsync(20)
const drained = []
for (const reader of readers) drained.push((await reader.read()).value, (await reader.read()).value)
await Promise.all(writes)

await Promise.all(writers.map((writer) => writer.close()))
const ends = await Promise.all(readers.map((reader) => reader.read()))

// Async iterators whose next() waits for a push.
const feeds = Array.from({ length: count }, () => new addon.Feed())
const iterators = feeds.map((feed) => feed.reader())
const nexts = iterators.map((it) => it.next())
await until(() => addon.feedWaitingReads() === count)
const fibWhileIterating = await addon.fibAsync(20)
// (From the JS thread: under Bun, a threaded wasm build's process that
// started a thread per push - each a Web Worker - can crash as it exits.)
feeds.forEach((feed, i) => feed.push(`f${i}`))
const fed = (await Promise.all(nexts)).map((r) => r.value)
for (const feed of feeds) feed.end()
await Promise.all(iterators.map((it) => it.next()))

// Sinks whose writes wait for room, then whose closes wait for a flush.
const outboxes = Array.from({ length: count }, () => new addon.Outbox(1))
const sinkWriters = outboxes.map((outbox) => outbox.sink().getWriter())
await Promise.all(sinkWriters.map((writer, i) => writer.write(`x${i}`)))
const sinkWrites = sinkWriters.map((writer, i) => writer.write(`y${i}`))
await until(() => addon.outboxStats().waitingWrites === count)
const fibWhileSinking = await addon.fibAsync(20)
const flushed = []
const closes = []
for (const [i, outbox] of outboxes.entries()) {
  flushed.push(outbox.take())
  await sinkWrites[i]
  closes.push(sinkWriters[i].close())
}
await until(() => addon.outboxStats().waitingCloses === count)
for (const outbox of outboxes) flushed.push(outbox.take())
await Promise.all(closes)
flushed.sort((a, b) => a.slice(1) - b.slice(1) || a.localeCompare(b))

console.log(JSON.stringify({
  fibWhileReading,
  fibWhileWriting,
  received,
  drained,
  ended: ends.every((r) => r.done),
  fibWhileIterating,
  fed,
  fibWhileSinking,
  flushed,
}))
