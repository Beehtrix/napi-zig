// Universal (fat) Mach-O files: what `lipo -create` produces, written
// directly so that universal binaries can be made on any host OS.
//
// Layout (all header fields big-endian):
//   fat_header { magic = 0xcafebabe, nfat_arch }
//   fat_arch[] { cputype, cpusubtype, offset, size, align }
//   ...each thin image at its page-aligned offset

const FAT_MAGIC = 0xcafebabe
const MH_MAGIC_64 = 0xfeedfacf
// 16 KiB: the page size of arm64 macOS, and a valid alignment for x86_64 too.
const ALIGN_LOG2 = 14

const CPU_NAMES = new Map([
  [0x01000007, 'x86_64'],
  [0x0100000c, 'arm64'],
])

/** Reads the architecture of a thin 64-bit Mach-O image. */
export function machoArch(image) {
  if (image.length < 32 || image.readUInt32LE(0) !== MH_MAGIC_64) {
    throw new Error('not a thin 64-bit Mach-O file')
  }
  const cputype = image.readUInt32LE(4)
  const cpusubtype = image.readUInt32LE(8)
  return { cputype, cpusubtype, name: CPU_NAMES.get(cputype) ?? `cpu 0x${cputype.toString(16)}` }
}

/** Merges thin Mach-O images (one per architecture) into a universal file. */
export function createUniversal(images) {
  if (images.length < 2) throw new Error('a universal binary needs at least two architectures')
  const archs = images.map(machoArch)
  const names = archs.map((a) => a.name)
  if (new Set(names).size !== names.length) throw new Error(`duplicate architecture in universal binary: ${names.join(', ')}`)

  const align = 1 << ALIGN_LOG2
  const headerSize = 8 + 20 * images.length
  let offset = Math.ceil(headerSize / align) * align
  const offsets = images.map((image) => {
    const start = offset
    offset = Math.ceil((offset + image.length) / align) * align
    return start
  })
  const last = images.length - 1
  const out = Buffer.alloc(offsets[last] + images[last].length)

  out.writeUInt32BE(FAT_MAGIC, 0)
  out.writeUInt32BE(images.length, 4)
  images.forEach((image, i) => {
    const entry = 8 + 20 * i
    out.writeUInt32BE(archs[i].cputype, entry)
    out.writeUInt32BE(archs[i].cpusubtype, entry + 4)
    out.writeUInt32BE(offsets[i], entry + 8)
    out.writeUInt32BE(image.length, entry + 12)
    out.writeUInt32BE(ALIGN_LOG2, entry + 16)
    image.copy(out, offsets[i])
  })
  return out
}

/** Lists the slices of a universal file: [{ name, offset, size }]. */
export function readUniversal(file) {
  if (file.readUInt32BE(0) !== FAT_MAGIC) throw new Error('not a universal Mach-O file')
  const count = file.readUInt32BE(4)
  return Array.from({ length: count }, (_, i) => {
    const entry = 8 + 20 * i
    const cputype = file.readUInt32BE(entry)
    return {
      name: CPU_NAMES.get(cputype) ?? `cpu 0x${cputype.toString(16)}`,
      offset: file.readUInt32BE(entry + 8),
      size: file.readUInt32BE(entry + 12),
    }
  })
}
