import { readFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'

/**
 * Reads the addon configuration from package.json:
 *
 *   "napi": { "name": "my-addon", "targets": ["linux-x64-gnu", ...] }
 *
 * `name` is the addon name given to `addAddon` in build.zig (the build
 * produces `<name>.node`); it defaults to the unscoped package name.
 */
export function loadProject(dir) {
  const packagePath = join(dir, 'package.json')
  if (!existsSync(packagePath)) throw new Error(`no package.json in ${dir}`)
  const pkg = JSON.parse(readFileSync(packagePath, 'utf8'))
  const config = pkg.napi ?? {}
  const addonName = config.name ?? String(pkg.name ?? '').replace(/^@[^/]+\//, '')
  if (!addonName) throw new Error('package.json needs a "name" or a "napi.name"')
  return {
    dir,
    packagePath,
    pkg,
    addonName,
    targets: config.targets ?? [],
    dts: config.dts ?? 'index.d.ts',
    // Memory bounds of the threaded wasm build, if build.zig changes them:
    // { initialMemory, maxMemory } in bytes.
    wasm: config.wasm ?? {},
  }
}
