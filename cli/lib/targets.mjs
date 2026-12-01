// The platforms an addon can be built for. `id` is the suffix used in file
// and package names (`<name>.<id>.node`, `<package>-<id>`); `zig` is the
// target triple handed to `zig build -Dtarget=`; `os`, `cpu` and `libc` are
// the npm package fields, spelled as Node.js reports `process.platform`,
// `process.arch` and its libc. `note` is shown by `napi-zig targets`.
import { existsSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

// Node.js 18+ requires glibc 2.28, so there is no point in targeting less.
export const DEFAULT_GLIBC = '2.28'

// The Android API level android-* targets are built for: what Node.js
// (Termux) needs. Their libc (Bionic) comes from the Android NDK.
export const ANDROID_API = 24

export const TARGETS = [
  { id: 'linux-x64-gnu', os: 'linux', cpu: ['x64'], libc: 'glibc', zig: 'x86_64-linux-gnu' },
  { id: 'linux-arm64-gnu', os: 'linux', cpu: ['arm64'], libc: 'glibc', zig: 'aarch64-linux-gnu' },
  { id: 'linux-x64-musl', os: 'linux', cpu: ['x64'], libc: 'musl', zig: 'x86_64-linux-musl' },
  { id: 'linux-arm64-musl', os: 'linux', cpu: ['arm64'], libc: 'musl', zig: 'aarch64-linux-musl' },
  // 32-bit ARM (ARMv7 with hardware floating point: Raspberry Pi OS 32-bit,
  // Node.js's linux-armv7l builds).
  { id: 'linux-arm-gnueabihf', os: 'linux', cpu: ['arm'], libc: 'glibc', zig: 'arm-linux-gnueabihf' },
  // (Node.js for riscv64 comes from distributions and unofficial builds.)
  { id: 'linux-riscv64-gnu', os: 'linux', cpu: ['riscv64'], libc: 'glibc', zig: 'riscv64-linux-gnu', note: 'unofficial Node.js builds' },
  { id: 'darwin-x64', os: 'darwin', cpu: ['x64'], zig: 'x86_64-macos' },
  { id: 'darwin-arm64', os: 'darwin', cpu: ['arm64'], zig: 'aarch64-macos' },
  // One file for both Mac architectures, made by merging the two above.
  { id: 'darwin-universal', os: 'darwin', cpu: ['x64', 'arm64'], merge: ['darwin-x64', 'darwin-arm64'] },
  { id: 'win32-x64', os: 'win32', cpu: ['x64'], zig: 'x86_64-windows-gnu' },
  { id: 'win32-arm64', os: 'win32', cpu: ['arm64'], zig: 'aarch64-windows-gnu' },
  // 32-bit Windows: the last Node.js with official x86 builds is 22.
  { id: 'win32-ia32', os: 'win32', cpu: ['ia32'], zig: 'x86-windows-gnu', note: 'Node.js <= 22' },
  { id: 'freebsd-x64', os: 'freebsd', cpu: ['x64'], zig: 'x86_64-freebsd' },
  // Zig ships no Android libc: the build takes Bionic from the Android NDK
  // (ANDROID_NDK_HOME), through a `zig build --libc` file.
  {
    id: 'android-arm64',
    os: 'android',
    cpu: ['arm64'],
    zig: `aarch64-linux-android.${ANDROID_API}`,
    ndk: 'aarch64-linux-android',
    note: 'needs the Android NDK',
  },
  // WebAssembly, loaded through emnapi on any platform: the fallback of the
  // generated index.js where no native binary fits. Single-threaded...
  { id: 'wasm32-wasi', zig: 'wasm32-wasi', ext: 'wasm', wasm: true },
  // ...and with threads (shared memory + wasi-threads): Async,
  // ThreadsafeFunction and streams work.
  {
    id: 'wasm32-wasi-threads',
    zig: 'wasm32-wasi',
    zigArgs: ['-Dcpu=baseline+atomics+bulk_memory'],
    ext: 'wasm',
    wasm: true,
    threads: true,
  },
]

export function findTarget(id) {
  const target = TARGETS.find((t) => t.id === id)
  if (!target) {
    throw new Error(`unknown target '${id}'. Known targets: ${TARGETS.map((t) => t.id).join(', ')}`)
  }
  return target
}

/** `<name>.<target>.node` (or `.wasm`). */
export function binaryName(addonName, target) {
  return `${addonName}.${target.id}.${target.ext ?? 'node'}`
}

/** The zig triple, with the glibc version pinned for gnu targets. */
export function zigTriple(target, glibc = DEFAULT_GLIBC) {
  return target.libc === 'glibc' ? `${target.zig}.${glibc}` : target.zig
}

function isMusl() {
  if (process.platform !== 'linux') return false
  const report = process.report?.getReport?.()
  return !report?.header?.glibcVersionRuntime
}

/**
 * The target id for a platform, architecture and (on Linux) libc, as the
 * generated index.js computes it: `linux-<arch>-gnu` / `-musl`, except for
 * 32-bit ARM, whose ABI is part of the name (`linux-arm-gnueabihf`).
 */
export function targetId(platform, arch, musl = false) {
  if (platform !== 'linux') return `${platform}-${arch}`
  if (arch === 'arm') return `linux-arm-${musl ? 'musleabihf' : 'gnueabihf'}`
  return `linux-${arch}-${musl ? 'musl' : 'gnu'}`
}

/** The target id of the running Node.js process. */
export function hostTargetId() {
  return targetId(process.platform, process.arch, isMusl())
}

/**
 * The Android NDK to take Bionic from: ANDROID_NDK_HOME, ANDROID_NDK_ROOT,
 * ANDROID_NDK_LATEST_HOME (set on GitHub's Ubuntu runners) or ANDROID_NDK.
 */
export function androidNdk(env = process.env) {
  for (const name of ['ANDROID_NDK_HOME', 'ANDROID_NDK_ROOT', 'ANDROID_NDK_LATEST_HOME', 'ANDROID_NDK']) {
    if (env[name]) return env[name]
  }
  return null
}

/**
 * The text of a `zig build --libc` file that points zig at the NDK's
 * sysroot for an Android target (headers, and the crt objects and stub
 * libraries of `ANDROID_API`).
 */
export function androidLibcFile(ndk, target, hostPlatform = process.platform) {
  const prebuilt = join(ndk, 'toolchains', 'llvm', 'prebuilt')
  // (The NDK has darwin-x86_64 on Apple silicon too.)
  const hostTag = { linux: 'linux-x86_64', darwin: 'darwin-x86_64', win32: 'windows-x86_64' }[hostPlatform]
  let host = hostTag && existsSync(join(prebuilt, hostTag)) ? hostTag : null
  if (!host && existsSync(prebuilt)) host = readdirSync(prebuilt)[0] ?? null
  if (!host) throw new Error(`${ndk} does not look like an Android NDK (no ${prebuilt}${hostTag ? `/${hostTag}` : ''})`)
  const sysroot = join(prebuilt, host, 'sysroot')
  const crt = join(sysroot, 'usr', 'lib', target.ndk, String(ANDROID_API))
  if (!existsSync(crt)) throw new Error(`the Android NDK at ${ndk} has no API ${ANDROID_API} libraries for ${target.ndk} (${crt})`)
  return [
    `include_dir=${join(sysroot, 'usr', 'include')}`,
    `sys_include_dir=${join(sysroot, 'usr', 'include', target.ndk)}`,
    `crt_dir=${crt}`,
    // (crtbegin_so.o sits with the libraries. Zig wants every field.)
    `cc_dir=${crt}`,
    'msvc_lib_dir=',
    'kernel32_lib_dir=',
    'darwin_sdk_dir=',
    '',
  ].join('\n')
}
