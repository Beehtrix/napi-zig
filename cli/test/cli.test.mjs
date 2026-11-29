import { test, describe, before, after } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { fingerprint, zigName } from '../lib/new.mjs'
import { optimizeMode } from '../lib/build.mjs'
import { TARGETS, findTarget, hostTargetId, zigTriple } from '../lib/targets.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const cli = resolve(here, '..', 'bin', 'napi-zig.mjs')
const repo = resolve(here, '..', '..')

function napiZig(args, cwd) {
  const result = spawnSync(process.execPath, [cli, ...args], { cwd, encoding: 'utf8' })
  return { ...result, output: `${result.stdout}${result.stderr}` }
}

describe('helpers', () => {
  test('zigName', () => {
    assert.equal(zigName('my-addon'), 'my_addon')
    assert.equal(zigName('@scope/my.addon'), 'my_addon')
    assert.equal(zigName('7zip'), '_7zip')
  })

  test('fingerprint embeds the CRC-32 of the name', () => {
    // 0xa8f95e31 is the checksum zig expects for a package named "napi".
    assert.match(fingerprint('napi'), /^0xa8f95e31[0-9a-f]{8}$/)
  })

  test('optimize modes accept both spellings', () => {
    assert.equal(optimizeMode(), 'fast')
    assert.equal(optimizeMode('small'), 'small')
    assert.equal(optimizeMode('ReleaseSafe'), 'safe')
    assert.throws(() => optimizeMode('turbo'), /unknown optimize mode/)
  })

  test('targets', () => {
    assert.ok(TARGETS.some((t) => t.id === hostTargetId()), `host ${hostTargetId()} should be a known target`)
    assert.equal(zigTriple(findTarget('linux-x64-gnu')), 'x86_64-linux-gnu.2.28')
    assert.equal(zigTriple(findTarget('darwin-arm64')), 'aarch64-macos')
    assert.throws(() => findTarget('plan9-x64'), /unknown target/)
  })
})

describe('napi-zig', () => {
  let tmp
  let project

  before(() => {
    tmp = mkdtempSync(join(tmpdir(), 'napi-zig-cli-'))
    project = join(tmp, 'hello-zig')
  })
  after(() => rmSync(tmp, { recursive: true, force: true }))

  test('help and unknown commands', () => {
    assert.match(napiZig(['help'], tmp).stdout, /napi-zig build/)
    const bad = napiZig(['frobnicate'], tmp)
    assert.equal(bad.status, 1)
    assert.match(bad.stderr, /unknown command/)
  })

  test('new scaffolds a project', () => {
    const result = napiZig(['new', '@acme/hello-zig', '--napi-path', repo], tmp)
    assert.equal(result.status, 0, result.output)
    for (const file of ['package.json', 'build.zig', 'build.zig.zon', 'src/lib.zig', 'index.js', '.gitignore', 'test/index.test.js']) {
      assert.ok(existsSync(join(project, file)), `${file} should exist`)
    }
    const pkg = JSON.parse(readFileSync(join(project, 'package.json'), 'utf8'))
    assert.equal(pkg.name, '@acme/hello-zig')
    assert.equal(pkg.napi.name, 'hello-zig')
    assert.match(readFileSync(join(project, 'build.zig.zon'), 'utf8'), /\.name = \.hello_zig,/)
    assert.equal(napiZig(['new', '@acme/hello-zig'], tmp).status, 1, 'refuses to overwrite')
    assert.equal(napiZig(['new', 'Not A Name'], tmp).status, 1)
  })

  test('build produces a loadable addon and declarations for the host', { timeout: 300_000 }, () => {
    const result = napiZig(['build', '--debug'], project)
    assert.equal(result.status, 0, result.output)
    assert.ok(existsSync(join(project, `hello-zig.${hostTargetId()}.node`)))
    const dts = readFileSync(join(project, 'index.d.ts'), 'utf8')
    assert.match(dts, /export declare function sum\(a: number, b: number\): number/)
    assert.match(dts, /export declare class Counter/)

    const tests = spawnSync(process.execPath, ['--test'], { cwd: project, encoding: 'utf8' })
    assert.equal(tests.status, 0, `${tests.stdout}${tests.stderr}`)
  })

  test('build cross-compiles', { timeout: 300_000 }, () => {
    const result = napiZig(['build', '--target', 'win32-x64', '--target', 'darwin-arm64', '--optimize', 'ReleaseSmall'], project)
    assert.equal(result.status, 0, result.output)
    const dll = readFileSync(join(project, 'hello-zig.win32-x64.node'))
    assert.equal(dll.subarray(0, 2).toString('latin1'), 'MZ')
    const dylib = readFileSync(join(project, 'hello-zig.darwin-arm64.node'))
    assert.equal(dylib.readUInt32LE(0), 0xfeedfacf)
    assert.equal(napiZig(['build', '--target', 'plan9-x64'], project).status, 1)
  })

  test('artifacts lays out per-platform npm packages', () => {
    const host = hostTargetId()
    const result = napiZig(['artifacts', '--target', host, '--target', 'win32-x64', '--target', 'linux-arm64-musl'], project)
    assert.equal(result.status, 0, result.output)
    assert.match(result.stderr, /hello-zig\.linux-arm64-musl\.node has not been built yet/)

    const platformPkg = JSON.parse(readFileSync(join(project, 'npm', 'win32-x64', 'package.json'), 'utf8'))
    assert.deepEqual(
      { name: platformPkg.name, os: platformPkg.os, cpu: platformPkg.cpu, main: platformPkg.main },
      { name: '@acme/hello-zig-win32-x64', os: ['win32'], cpu: ['x64'], main: 'hello-zig.win32-x64.node' },
    )
    assert.deepEqual(JSON.parse(readFileSync(join(project, 'npm', 'linux-arm64-musl', 'package.json'), 'utf8')).libc, ['musl'])
    assert.ok(existsSync(join(project, 'npm', host, `hello-zig.${host}.node`)))

    const pkg = JSON.parse(readFileSync(join(project, 'package.json'), 'utf8'))
    assert.equal(pkg.optionalDependencies[`@acme/hello-zig-${host}`], '0.1.0')
    assert.equal(pkg.optionalDependencies['@acme/hello-zig-win32-x64'], '0.1.0')
  })
})
