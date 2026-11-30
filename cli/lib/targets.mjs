// The platforms an addon can be built for. `id` is the suffix used in file
// and package names (`<name>.<id>.node`, `<package>-<id>`); `zig` is the
// target triple handed to `zig build -Dtarget=`.

// Node.js 18+ requires glibc 2.28, so there is no point in targeting less.
export const DEFAULT_GLIBC = '2.28'

export const TARGETS = [
  { id: 'linux-x64-gnu', os: 'linux', cpu: ['x64'], libc: 'glibc', zig: 'x86_64-linux-gnu' },
  { id: 'linux-arm64-gnu', os: 'linux', cpu: ['arm64'], libc: 'glibc', zig: 'aarch64-linux-gnu' },
  { id: 'linux-x64-musl', os: 'linux', cpu: ['x64'], libc: 'musl', zig: 'x86_64-linux-musl' },
  { id: 'linux-arm64-musl', os: 'linux', cpu: ['arm64'], libc: 'musl', zig: 'aarch64-linux-musl' },
  { id: 'darwin-x64', os: 'darwin', cpu: ['x64'], zig: 'x86_64-macos' },
  { id: 'darwin-arm64', os: 'darwin', cpu: ['arm64'], zig: 'aarch64-macos' },
  // One file for both Mac architectures, made by merging the two above.
  { id: 'darwin-universal', os: 'darwin', cpu: ['x64', 'arm64'], merge: ['darwin-x64', 'darwin-arm64'] },
  { id: 'win32-x64', os: 'win32', cpu: ['x64'], zig: 'x86_64-windows-gnu' },
  { id: 'win32-arm64', os: 'win32', cpu: ['arm64'], zig: 'aarch64-windows-gnu' },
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

/** The target id of the running Node.js process. */
export function hostTargetId() {
  const { platform, arch } = process
  if (platform === 'linux') return `linux-${arch}-${isMusl() ? 'musl' : 'gnu'}`
  return `${platform}-${arch}`
}
