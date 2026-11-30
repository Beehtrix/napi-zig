import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dtsPath } from '../load.mjs'
import { typecheck } from '../../../tests/typecheck.mjs'

test('index.d.ts is generated with names and docs from the source', () => {
  const dts = readFileSync(dtsPath, 'utf8')
  assert.match(dts, /export declare function xorBuffer\(input: Buffer, key: number\): Buffer/)
  assert.match(dts, /export declare function range\(n: number\): Uint32Array/)
})

test('index.d.ts type-checks real usage', async (t) => {
  const usage = fileURLToPath(new URL('../types/usage.ts', import.meta.url))
  const diagnostics = await typecheck(usage, 'buffer-example', dtsPath)
  if (diagnostics === null) return t.skip('typescript is not installed (npm install at the repository root)')
  assert.deepEqual(diagnostics, [])
})
