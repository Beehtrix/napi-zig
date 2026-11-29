// Locates the built example addon: either the paths handed over by
// `run.mjs`, or the output of a standalone `zig build` in examples/basic.
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))

export const addonPath = process.env.NAPI_ZIG_ADDON ?? join(here, '..', 'zig-out', 'basic.node')
export const dtsPath = process.env.NAPI_ZIG_DTS ?? join(here, '..', 'zig-out', 'index.d.ts')

export const addon = createRequire(import.meta.url)(addonPath)
