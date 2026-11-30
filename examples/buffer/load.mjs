// Locates the built addon: the path handed over by the repository's test
// runner, or the output of a standalone `zig build` in this directory.
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'

export const addonPath = process.env.NAPI_ZIG_ADDON ?? fileURLToPath(new URL('./zig-out/buffer.node', import.meta.url))
export const dtsPath = process.env.NAPI_ZIG_DTS ?? fileURLToPath(new URL('./zig-out/index.d.ts', import.meta.url))

// A WebAssembly build (the repository also runs this suite against
// wasm32-wasi and wasm32-wasi-threads builds) is loaded through emnapi, by
// the loader of the wasm examples (NAPI_ZIG_WASM_LOADER: a path relative
// to this file, or absolute).
export const wasm = addonPath.endsWith('.wasm')
const require = createRequire(import.meta.url)
export const wasmLoaderPath = wasm ? require.resolve(process.env.NAPI_ZIG_WASM_LOADER ?? '../wasm/load.cjs') : null
export const addon = wasm ? require(wasmLoaderPath)(addonPath) : require(addonPath)
