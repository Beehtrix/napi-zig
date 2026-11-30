// Locates the built module: the path handed over by the repository's test
// runner, or the output of `zig build -Dtarget=wasm32-wasi` in this directory.
import { fileURLToPath } from 'node:url'

export const addonPath = process.env.NAPI_ZIG_ADDON ?? fileURLToPath(new URL('./zig-out/wasm.wasm', import.meta.url))
