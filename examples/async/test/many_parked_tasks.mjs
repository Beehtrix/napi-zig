// Child process of poll_async.test.mjs ('with a pool of two threads'): run
// with a tiny thread pool (UV_THREADPOOL_SIZE=2 under Node.js), it parks
// `count` tasks of each kind - `Async` work functions that return
// `napi.Poll` - checks that the pool still runs other work meanwhile,
// opens, aborts and self-wakes them, and finally leaves one task parked
// that only an unreferenced timer opens: the process must stay alive for
// it, and then exit on its own. Prints one JSON line.
import { addon } from '../load.mjs'

const count = Number(process.argv[2] ?? 8)
const turn = () => new Promise((resolve) => setTimeout(resolve, 1))
async function until(condition) {
  while (!condition()) await turn()
}

for (const id of [0, 1, 2]) addon.latchReset(id)
const opened = Array.from({ length: count }, () => addon.latchWait(0))
const texts = Array.from({ length: count }, (_, i) => addon.latchText(1, `p${i}:`))
const controller = new AbortController()
const aborted = Array.from({ length: count }, () => addon.latchWait(2, controller.signal))
await until(() => addon.latchWaiting(0) === count && addon.latchWaiting(1) === count && addon.latchWaiting(2) === count)
const fibWhileParked = await addon.fibAsync(20)
const selfWoken = await Promise.all(Array.from({ length: count }, () => addon.selfWakeAsync(10)))
addon.latchOpenFromThread(0, 1)
addon.latchOpen(1, 2)
const abortedSettled = Promise.allSettled(aborted)
controller.abort()
const report = {
  fibWhileParked,
  opened: await Promise.all(opened),
  texts: await Promise.all(texts),
  aborted: (await abortedSettled).map((r) => r.reason?.name),
  selfWoken,
}

addon.latchReset(3)
addon.latchWait(3).then((value) => {
  report.keptAlive = value
  console.log(JSON.stringify(report))
})
setTimeout(() => addon.latchOpen(3, 3), 50).unref()
