# @hunghg255/napi-zig-cli

Command line companion for [napi-zig](..): scaffold, build and package
Node.js addons written in Zig. No dependencies; it drives `zig build`.

```
napi-zig new <name> [--napi-path <dir>]   scaffold a project (with a CI workflow)
napi-zig build [--target <id>]... [--all] build <name>.<target>.node + index.d.ts
napi-zig artifacts                        create npm/<target>/ packages
napi-zig publish [--dry-run]              npm publish the platform packages, then the main one
napi-zig targets                          list supported targets
```

`build` cross-compiles out of the box - Zig ships the libc headers and
linkers for every target, so `napi-zig build --all` on one machine produces
the binaries for Linux (glibc and musl), macOS (also as one universal file)
and Windows, plus WebAssembly (`wasm32-wasi`, `wasm32-wasi-threads`).

Project configuration lives in `package.json`:

```json
{
  "napi": {
    "name": "my-addon",
    "targets": ["linux-x64-gnu", "linux-arm64-gnu", "darwin-arm64", "win32-x64"]
  }
}
```

`artifacts` writes one package per target under `npm/<target>/`, listed as
`optionalDependencies` of the main package, and the generated `index.js`
loads the one that fits the machine. The WebAssembly targets are packaged
too: `npm/wasm32-wasi/` holds `<name>.wasm32-wasi.wasm` and the loader
`<name>.wasm32-wasi.cjs` (its `main`), depends on `@emnapi/core` and
`@emnapi/runtime`, and installs on every platform; `wasm32-wasi-threads`
adds a worker script and `@emnapi/wasi-threads`. `index.js` tries the native
binary for the platform first, then `wasm32-wasi-threads`, then
`wasm32-wasi`. If `build.zig` changes the threaded module's memory bounds
(`wasm_initial_memory` / `wasm_max_memory`), give the loader the same ones:
`"napi": { "wasm": { "initialMemory": ..., "maxMemory": ... } }` (bytes).

The `zig` executable is taken from `PATH` (override with `NAPI_ZIG_ZIG`).
