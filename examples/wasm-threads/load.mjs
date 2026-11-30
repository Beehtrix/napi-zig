// Locates the built module: the path handed over by the repository's test
// runner, or the output of a standalone `zig build` in this directory.
import { fileURLToPath } from 'node:url'

export const addonPath = process.env.NAPI_ZIG_ADDON ?? fileURLToPath(new URL('./zig-out/wasm-threads.wasm', import.meta.url))
