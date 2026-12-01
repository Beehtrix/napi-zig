// The single-threaded package through its browser entry, as an app built
// with Vite or webpack imports it: the bundler copies the .wasm the entry
// points at with `new URL('./x.wasm', import.meta.url)`.
import addon, { load } from 'napi-zig-fixture-single'
import { checkSingle, report } from './checks.js'

report(async () => checkSingle(addon, await load()))
