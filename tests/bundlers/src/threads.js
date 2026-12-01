// The page of the threaded app: the addon runs in a module worker (the
// page's main thread may not block), which reports back.
import { report } from './checks.js'

report(
  () =>
    new Promise((resolve, reject) => {
      const worker = new Worker(new URL('./threads-worker.js', import.meta.url), { type: 'module' })
      worker.onmessage = (event) => resolve(event.data)
      worker.onerror = (event) => reject(new Error(`worker: ${event.message || 'failed to load'}`))
    }),
)
