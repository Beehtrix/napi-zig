import { copyFileSync, existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { loadProject } from './project.mjs'
import { binaryName, findTarget } from './targets.mjs'
import { EMNAPI_DEPENDENCIES, EMNAPI_THREADS_DEPENDENCIES, wasmLoaderFiles, wasmPackageEntries } from './wasm.mjs'

/** The npm package that carries the binary of one target. */
export function platformPackageName(pkg, id) {
  return `${pkg.name}-${id}`
}

/** The files of a target's package: the binary, then a wasm loader. */
export function packageFiles(project, target) {
  const binary = binaryName(project.addonName, target)
  return target.wasm ? [binary, ...Object.keys(wasmLoaderFiles(project, target))] : [binary]
}

/**
 * Lays out one npm package per platform under `npm/<target>/`, the way
 * prebuilt native addons are usually published:
 *
 *   npm/linux-x64-gnu/package.json   { os: ["linux"], cpu: ["x64"], libc: ["glibc"] }
 *   npm/linux-x64-gnu/<name>.linux-x64-gnu.node
 *
 * and lists them as optionalDependencies of the main package, so that
 * `npm install` downloads only the binary matching the user's machine.
 *
 * A WebAssembly target's package fits every machine (no `os` or `cpu`):
 * it holds the `.wasm`, the Node.js loader that is its `main` and its
 * "node" export, the browser loader (an ES module) that is its "browser"
 * export (and, threaded, the worker script of each), and depends on
 * emnapi. The generated index.js falls back to it where no native package
 * fits; the generated browser.mjs imports it.
 *
 *   npm/wasm32-wasi/package.json     { main: "<name>.wasm32-wasi.cjs", exports: { node, browser, ... },
 *                                      dependencies: { "@emnapi/core", ... } }
 *   npm/wasm32-wasi/<name>.wasm32-wasi.wasm
 *   npm/wasm32-wasi/<name>.wasm32-wasi.cjs
 *   npm/wasm32-wasi/<name>.wasm32-wasi.browser.mjs
 */
export function artifacts(options) {
  const project = loadProject(resolve(options.cwd ?? '.'))
  const { pkg, addonName } = project
  const targets = options.targets?.length ? options.targets : project.targets
  if (!targets.length) throw new Error('no targets: pass --target or set "napi.targets" in package.json')

  const created = []
  const missing = []
  for (const id of targets) {
    const target = findTarget(id)
    const binary = binaryName(addonName, target)
    const dir = join(project.dir, 'npm', id)
    mkdirSync(dir, { recursive: true })

    const platformPackage = {
      name: platformPackageName(pkg, id),
      version: pkg.version,
      description: `${pkg.name} prebuilt ${target.wasm ? 'WebAssembly build' : 'binary'} for ${id}`,
      ...(target.os ? { os: [target.os] } : {}),
      ...(target.cpu ? { cpu: target.cpu } : {}),
      ...(target.libc ? { libc: [target.libc] } : {}),
      ...(target.wasm ? wasmPackageEntries(addonName, target) : { main: binary }),
      files: packageFiles(project, target),
      ...(target.wasm ? { dependencies: target.threads ? EMNAPI_THREADS_DEPENDENCIES : EMNAPI_DEPENDENCIES } : {}),
      license: pkg.license,
      repository: pkg.repository,
      ...(pkg.publishConfig ? { publishConfig: pkg.publishConfig } : {}),
    }
    writeFileSync(join(dir, 'package.json'), JSON.stringify(platformPackage, null, 2) + '\n')

    const source = join(project.dir, binary)
    if (existsSync(source)) copyFileSync(source, join(dir, binary))
    else missing.push(binary)
    // (Generated afresh: they only depend on the project.)
    if (target.wasm) {
      for (const [name, text] of Object.entries(wasmLoaderFiles(project, target))) writeFileSync(join(dir, name), text)
    }
    created.push(dir)
  }

  pkg.optionalDependencies = {
    ...pkg.optionalDependencies,
    ...Object.fromEntries(targets.map((id) => [platformPackageName(pkg, id), pkg.version])),
  }
  writeFileSync(project.packagePath, JSON.stringify(pkg, null, 2) + '\n')

  for (const dir of created) console.log(`napi-zig: prepared ${dir}`)
  for (const binary of missing) console.warn(`napi-zig: warning: ${binary} has not been built yet`)
  return { created, missing }
}
