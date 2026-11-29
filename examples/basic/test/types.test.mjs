import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { dtsPath } from './load.mjs'

const here = dirname(fileURLToPath(import.meta.url))

test('index.d.ts is generated with names and docs from the source', () => {
  const dts = readFileSync(dtsPath, 'utf8')
  assert.match(dts, /\/\*\* Adds two 32-bit integers\. \*\/\nexport declare function sum\(a: number, b: number\): number/)
  assert.match(dts, /export declare function greet\(name: string\): string/, 'injected parameters are not part of the signature')
  assert.match(dts, /export declare function fibAsync\(n: number\): Promise<number>/)
  assert.match(dts, /export type Color = 'red' \| 'green' \| 'blue'/)
  assert.match(dts, /export interface Rect \{\n {2}topLeft: Point\n {2}bottomRight: Point\n {2}fillColor\?: Color\n\}/)
  assert.match(dts, /constructor\(start: number, name\?: string \| null\)/)
  assert.match(dts, /readonly name: string/)
  assert.match(dts, /static withStep\(start: number, step: number\): Counter/)
  assert.doesNotMatch(dts, /_allocator/)
})

const ts = await import('typescript').then((m) => m.default, () => null)

test('index.d.ts type-checks real usage', { skip: ts ? false : 'typescript is not installed (npm install in examples/basic)' }, () => {
  const program = ts.createProgram([join(here, 'usage.ts')], {
    strict: true,
    noEmit: true,
    target: ts.ScriptTarget.ES2022,
    module: ts.ModuleKind.NodeNext,
    moduleResolution: ts.ModuleResolutionKind.NodeNext,
    types: ['node'],
    typeRoots: [join(here, '..', 'node_modules', '@types')],
    baseUrl: here,
    paths: { basic: [dtsPath] },
  })
  const diagnostics = ts.getPreEmitDiagnostics(program).map((d) => {
    const where = d.file ? `${d.file.fileName}:${d.file.getLineAndCharacterOfPosition(d.start).line + 1} ` : ''
    return where + ts.flattenDiagnosticMessageText(d.messageText, '\n')
  })
  assert.deepEqual(diagnostics, [])
})
