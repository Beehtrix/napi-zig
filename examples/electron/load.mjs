// Locates the built addon: the path handed over by the repository's test
// runner, or the output of a standalone `zig build` in this directory.
import { createRequire } from 'node:module'
import { fileURLToPath } from 'node:url'

export const addonPath = process.env.NAPI_ZIG_ADDON ?? fileURLToPath(new URL('./zig-out/electron.node', import.meta.url))
export const dtsPath = process.env.NAPI_ZIG_DTS ?? fileURLToPath(new URL('./zig-out/index.d.ts', import.meta.url))

export const addon = createRequire(import.meta.url)(addonPath)

// The JS runtime the tests run in (the suites also run under Bun and Deno).
export const runtime = globalThis.Bun ? 'bun' : globalThis.Deno ? 'deno' : 'node'
