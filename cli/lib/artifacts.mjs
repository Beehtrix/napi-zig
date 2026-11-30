import { copyFileSync, existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { loadProject } from './project.mjs'
import { binaryName, findTarget } from './targets.mjs'

/** The npm package that carries the binary of one target. */
export function platformPackageName(pkg, id) {
  return `${pkg.name}-${id}`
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
      description: `${pkg.name} prebuilt binary for ${id}`,
      ...(target.os ? { os: [target.os] } : {}),
      ...(target.cpu ? { cpu: target.cpu } : {}),
      ...(target.libc ? { libc: [target.libc] } : {}),
      main: binary,
      files: [binary],
      license: pkg.license,
      repository: pkg.repository,
      ...(pkg.publishConfig ? { publishConfig: pkg.publishConfig } : {}),
    }
    writeFileSync(join(dir, 'package.json'), JSON.stringify(platformPackage, null, 2) + '\n')

    const source = join(project.dir, binary)
    if (existsSync(source)) copyFileSync(source, join(dir, binary))
    else missing.push(binary)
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
