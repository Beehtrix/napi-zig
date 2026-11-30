// Child process of stream.test.mjs ('more waiting channels than pool
// threads'): run with a tiny thread pool (UV_THREADPOOL_SIZE=2 under
// Node.js), it parks `count` reads and then `count` writes of
// `addon.channel()` at once, checks that the pool still runs other work
// meanwhile, lets them all complete, and exits on its own - which it can
// only do once nothing is parked any more. Prints one JSON line.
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
console.log(JSON.stringify({ fibWhileReading, fibWhileWriting, received, drained, ended: ends.every((r) => r.done) }))
