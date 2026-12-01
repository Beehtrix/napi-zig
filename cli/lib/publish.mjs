import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { loadProject } from './project.mjs'
import { binaryName, findTarget } from './targets.mjs'
import { packageFiles, platformPackageName, staleTargets } from './artifacts.mjs'
import { run } from './exec.mjs'

/**
 * How to start npm with `args`, as `[command, argv, spawnOptions]`.
 *
 * Node cannot spawn `npm.cmd` (or a script file) directly on Windows, so a
 * JavaScript entry point (`NAPI_ZIG_NPM=path/to/npm-cli.js`, or the npm that
 * ships next to the running node) is started with this node; only as a last
 * resort does Windows go through the shell, with every argument quoted.
 */
export function npmCommand(args) {
  const isScript = (file) => /\.[cm]?js$/i.test(file)
  const override = process.env.NAPI_ZIG_NPM
  if (override) {
    return isScript(override) ? [process.execPath, [override, ...args], {}] : [override, args, {}]
  }
  if (process.platform !== 'win32') return ['npm', args, {}]
  const bundled = join(dirname(process.execPath), 'node_modules', 'npm', 'bin', 'npm-cli.js')
  if (existsSync(bundled)) return [process.execPath, [bundled, ...args], {}]
  for (const arg of args) {
    if (/["%^&|<>!\r\n]/.test(arg)) throw new Error(`cannot pass ${JSON.stringify(arg)} to npm.cmd safely`)
  }
  return ['npm.cmd', args.map((arg) => `"${arg}"`), { shell: true }]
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
  for (const id of staleTargets(project)) {
    problems.push(`npm/${id}: ${id} is not in "napi.targets" (remove it with "napi-zig artifacts --clean", or add it)`)
  }
  for (const id of readdirSync(npmDir).sort()) {
    const dir = join(npmDir, id)
    const manifestPath = join(dir, 'package.json')
    if (!existsSync(manifestPath)) continue
    const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'))
    const target = findTarget(id)
    const binary = binaryName(addonName, target)
    const expectedName = platformPackageName(pkg, id)
    if (manifest.name !== expectedName) problems.push(`npm/${id}: name is ${manifest.name}, expected ${expectedName}`)
    if (manifest.version !== pkg.version) {
      problems.push(`npm/${id}: version ${manifest.version} does not match ${pkg.version} (re-run "napi-zig artifacts")`)
    }
    for (const file of packageFiles(project, target)) {
      if (!existsSync(join(dir, file))) {
        problems.push(`npm/${id}: ${file} is missing (${file === binary ? 'build it, then ' : ''}re-run "napi-zig artifacts")`)
      }
    }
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
    const [command, argv, spawnOptions] = npmCommand(args)
    run(command, argv, { ...spawnOptions, cwd: dir })
  }
  console.log(
    options.dryRun
      ? `napi-zig: dry run complete, ${dirs.length} packages checked, nothing was uploaded`
      : `napi-zig: published ${dirs.length} packages`,
  )
  return dirs
}
