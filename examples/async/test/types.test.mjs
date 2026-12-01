import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dtsPath } from '../load.mjs'
import { typecheck } from '../../../tests/typecheck.mjs'

test('index.d.ts is generated with names and docs from the source', () => {
  const dts = readFileSync(dtsPath, 'utf8')
  assert.match(dts, /export declare function fibAsync\(n: number\): Promise<number>/)
  assert.match(dts, /export declare function spin\(iterations: number \| bigint, signal\?: AbortSignal \| null\): Promise<number>/)
  assert.match(dts, /export declare function countdown\(from: number, progress: \(arg0: number, arg1: string\) => void\): void/)
  // An async generator class (1.12): its ret hook takes a string, not the
  // final value, so it has the protocol's members without `implements`.
  assert.match(dts, /export declare class Inbox \{/)
  assert.match(dts, /  next\(prefix\?: string\): Promise<IteratorResult<string, number \| undefined>>\n/)
  assert.match(dts, /  return\(reason\?: string\): Promise<IteratorResult<string, number \| undefined>>\n/)
  assert.match(dts, /  throw\(thrown\?: unknown\): Promise<IteratorResult<string, number \| undefined>>\n/)
  assert.match(dts, /  \[Symbol\.asyncIterator\]\(\): this\n/)
})

test('index.d.ts type-checks real usage', async (t) => {
  const usage = fileURLToPath(new URL('../types/usage.ts', import.meta.url))
  const diagnostics = await typecheck(usage, 'async', dtsPath)
  if (diagnostics === null) return t.skip('typescript is not installed (npm install at the repository root)')
  assert.deepEqual(diagnostics, [])
})
