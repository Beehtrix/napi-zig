#!/usr/bin/env node
import { parseArgs } from 'node:util'
import { readFileSync } from 'node:fs'
import { build } from '../lib/build.mjs'
import { artifacts } from '../lib/artifacts.mjs'
import { newProject } from '../lib/new.mjs'
import { TARGETS, hostTargetId } from '../lib/targets.mjs'

const HELP = `napi-zig - build Node.js addons written in Zig

Usage:
  napi-zig new <name> [--napi-path <dir>] [--napi-url <url>]
      Scaffold a new addon project in ./<name>.

  napi-zig build [--target <id>]... [--all] [--debug] [--out-dir <dir>] [-- <zig build args>]
      Run zig build and write <name>.<target>.node (+ index.d.ts) next to
      package.json. Defaults to the host platform, optimized.
        --target <id>   build for a platform (repeatable); see "targets"
        --all           build every target listed in package.json "napi.targets"
        --debug         same as --optimize debug
        --optimize <m>  debug | safe | fast (default) | small
        --portable      pass an explicit target even for the host platform
        --glibc <ver>   minimum glibc for *-gnu targets (default 2.28)

  napi-zig artifacts [--target <id>]...
      Create npm/<target>/ packages for the built binaries and list them as
      optionalDependencies in package.json.

  napi-zig targets
      List the supported targets.
`

function main() {
  const argv = process.argv.slice(2)
  const separator = argv.indexOf('--')
  const zigArgs = separator === -1 ? [] : argv.slice(separator + 1)
  const { values, positionals } = parseArgs({
    args: separator === -1 ? argv : argv.slice(0, separator),
    allowPositionals: true,
    options: {
      target: { type: 'string', multiple: true, short: 't' },
      all: { type: 'boolean' },
      debug: { type: 'boolean' },
      optimize: { type: 'string' },
      portable: { type: 'boolean' },
      glibc: { type: 'string' },
      'out-dir': { type: 'string' },
      cwd: { type: 'string' },
      'napi-path': { type: 'string' },
      'napi-url': { type: 'string' },
      help: { type: 'boolean', short: 'h' },
      version: { type: 'boolean', short: 'v' },
    },
  })

  const [command, ...rest] = positionals
  if (values.version) {
    const pkg = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'))
    console.log(pkg.version)
    return
  }
  if (values.help || !command || command === 'help') {
    console.log(HELP)
    return
  }

  switch (command) {
    case 'new':
      newProject({ name: rest[0], cwd: values.cwd, napiPath: values['napi-path'], napiUrl: values['napi-url'] })
      break
    case 'build':
      build({
        cwd: values.cwd,
        targets: values.target,
        all: values.all,
        optimize: values.optimize ?? (values.debug ? 'debug' : 'fast'),
        portable: values.portable,
        glibc: values.glibc,
        outDir: values['out-dir'],
        zigArgs,
      })
      break
    case 'artifacts':
      artifacts({ cwd: values.cwd, targets: values.target })
      break
    case 'targets':
      for (const target of TARGETS) {
        console.log(`${target.id.padEnd(18)} ${target.zig}${target.id === hostTargetId() ? '  (host)' : ''}`)
      }
      break
    default:
      throw new Error(`unknown command '${command}'. Run 'napi-zig help'.`)
  }
}

try {
  main()
} catch (err) {
  console.error(`napi-zig: error: ${err.message}`)
  process.exitCode = 1
}
