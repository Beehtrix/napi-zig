import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dtsPath } from '../load.mjs'
import { typecheck } from '../../../tests/typecheck.mjs'

test('index.d.ts is generated with names and docs from the source', () => {
  const dts = readFileSync(dtsPath, 'utf8')
  assert.match(dts, /constructor\(start: number \| bigint, name\?: string \| null\)/)
  assert.match(dts, /readonly name: string/)
  assert.match(dts, /static withStep\(start: number \| bigint, step: number \| bigint\): Counter/)
  assert.match(dts, /export declare class Dog extends Animal \{/)
  assert.match(dts, /readonly isFreezing: boolean/)
  assert.doesNotMatch(dts, /_allocator/)
  assert.match(dts, /static precision: number/)
  assert.match(dts, /static readonly absoluteZero: number/)
  // Concrete classes, and the interface their type function has in common.
  assert.match(dts, /export interface Stack<T> \{\n {2}push\(item: T\): void\n/)
  assert.match(dts, /  pop\(\): T \| null\n/)
  assert.match(dts, /  takeAll\(other: Stack<T>\): void\n\}/)
  assert.match(dts, /export declare class NumberStack implements Stack<number> \{/)
  assert.match(dts, /export declare class StringStack implements Stack<string> \{/)
  assert.match(dts, /  push\(item: string\): void/)
  assert.match(dts, /export declare const FloatStack: typeof NumberStack/)
  // Generator classes (1.12).
  assert.match(dts, /export declare class Fib implements Iterator<number, string \| undefined, number> \{/)
  assert.match(dts, /  next\(skip\?: number\): IteratorResult<number, string \| undefined>\n/)
  assert.match(dts, /  return\(reason\?: string\): IteratorResult<number, string \| undefined>\n/)
  assert.match(dts, /  throw\(thrown\?: unknown\): IteratorResult<number, string \| undefined>\n/)
  assert.match(dts, /  \[Symbol\.iterator\]\(\): this\n/)
  assert.match(dts, /export declare class Letters implements Iterator<string, undefined, undefined> \{/)
  assert.match(dts, /  throw\(e\?: unknown\): IteratorResult<string, undefined>\n/)
  assert.doesNotMatch(dts, /  ret\(/)
})

test('index.d.ts type-checks real usage', async (t) => {
  const usage = fileURLToPath(new URL('../types/usage.ts', import.meta.url))
  const diagnostics = await typecheck(usage, 'class', dtsPath)
  if (diagnostics === null) return t.skip('typescript is not installed (npm install at the repository root)')
  assert.deepEqual(diagnostics, [])
})
