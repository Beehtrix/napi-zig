import { spawnSync } from 'node:child_process'

/** Runs a command, streaming its output; throws if it fails. */
export function run(command, args, options = {}) {
  const result = spawnSync(command, args, { stdio: 'inherit', ...options })
  if (result.error) {
    if (result.error.code === 'ENOENT') throw new Error(`'${command}' was not found in PATH`)
    throw result.error
  }
  if (result.status !== 0) throw new Error(`${command} ${args.join(' ')} exited with code ${result.status}`)
}

export function zigExe() {
  return process.env.NAPI_ZIG_ZIG ?? 'zig'
}
