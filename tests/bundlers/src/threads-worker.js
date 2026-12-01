// The threaded package through its browser entry, in a worker, as an app
// built with Vite or webpack imports it: the bundler copies the .wasm and
// bundles the thread worker the entry starts with
// `new Worker(new URL('./x.browser-worker.mjs', import.meta.url), { type: 'module' })`.
import addon from 'napi-zig-fixture-threads'
import { checkThreads, post } from './checks.js'

post(() => checkThreads(addon))
