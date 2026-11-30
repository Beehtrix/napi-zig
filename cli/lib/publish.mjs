import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { loadProject } from './project.mjs'
import { binaryName, findTarget } from './targets.mjs'
import { platformPackageName } from './artifacts.mjs'
import { run } from './exec.mjs'

export function npmExe() {
  return process.env.NAPI_ZIG_NPM ?? (process.platform === 'win32' ? 'npm.cmd' : 'npm')
}

/**
 * Checks that everything `publish` would upload is in place and consistent.
 * Returns the directories to publish, platform packages first: the main
 * package must not become installable before its binaries are.
 */
export function publishPlan(project) {
  const { pkg, addonName } = project
  if (pkg.private) throw new Error('package.json has "private": true')
  const npmDir = join(project.dir, 'npm')
  if (!existsSync(npmDir)) throw new Error('no npm/ directory: run "napi-zig artifacts" first')

  const problems = []
  const dirs = []
  for (const id of readdirSync(npmDir).sort()) {
    const dir = join(npmDir, id)
    const manifestPath = join(dir, 'package.json')
    if (!existsSync(manifestPath)) continue
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'))
    const binary = binaryName(addonName, findTarget(id))
    const expectedName = platformPackageName(pkg, id)
    if (manifest.name !== expectedName) problems.push(`npm/${id}: name is ${manifest.name}, expected ${expectedName}`)
    if (manifest.version !== pkg.version) {
      problems.push(`npm/${id}: version ${manifest.version} does not match ${pkg.version} (re-run "napi-zig artifacts")`)
    }
    if (!existsSync(join(dir, binary))) problems.push(`npm/${id}: ${binary} is missing (build it, then re-run "napi-zig artifacts")`)
    if (pkg.optionalDependencies?.[expectedName] !== pkg.version) {
      problems.push(`package.json: optionalDependencies["${expectedName}"] should be "${pkg.version}"`)
    }
    dirs.push(dir)
  }
  if (!dirs.length) problems.push('npm/ contains no platform packages')
  for (const file of [pkg.main, pkg.types].filter(Boolean)) {
    if (!existsSync(join(project.dir, file))) problems.push(`${file} (referenced by package.json) does not exist`)
  }
  if (problems.length) throw new Error(`not ready to publish:\n  - ${problems.join('\n  - ')}`)
  return [...dirs, project.dir]
}

/**
 * Publishes the platform packages and then the main package with
 * `npm publish`. With `dryRun`, npm packs and reports but uploads nothing.
 */
export function publish(options) {
  const project = loadProject(resolve(options.cwd ?? '.'))
  const dirs = publishPlan(project)

  const args = ['publish', '--access', options.access ?? 'public']
  if (options.tag) args.push('--tag', options.tag)
  if (options.otp) args.push('--otp', options.otp)
  if (options.provenance) args.push('--provenance')
  if (options.dryRun) args.push('--dry-run')

  for (const dir of dirs) {
    console.log(`napi-zig: ${options.dryRun ? '[dry run] ' : ''}npm ${args.join(' ')}  (in ${dir})`)
    run(npmExe(), args, { cwd: dir })
  }
  console.log(
    options.dryRun
      ? `napi-zig: dry run complete, ${dirs.length} packages checked, nothing was uploaded`
      : `napi-zig: published ${dirs.length} packages`,
  )
  return dirs
}
