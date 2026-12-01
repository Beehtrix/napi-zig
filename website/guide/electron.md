# Electron

napi-zig addons are ordinary Node-API addons, so Electron loads them in the
main process, in renderers with Node integration, and in utility processes.
CI runs [`examples/electron`](https://github.com/hunghg255/napi-zig/tree/main/examples/electron)
in a real Electron on Linux, macOS and Windows, with both host bindings.

## Host binding

A Node-API addon must find the `napi_*` functions in the process that loads
it. napi-zig has two ways, chosen with `host_binding` in `addAddon`:

| | `.import` (default) | `.dynamic` |
| --- | --- | --- |
| How | functions are imported by name and bound by the OS loader | functions are looked up in the running process when the addon loads |
| Windows | **delay-loaded** (from 1.4): nothing is imported from `node.exe`; each function is resolved on first use from the executable (`node.exe`, `electron.exe`, `bun.exe`, ...) or `node.dll` / `libnode.dll` - the effect of node-gyp's delay-load hook | executable, then `node.dll` / `libnode.dll`, then every loaded module |
| Missing function | fails when called, naming it | fails when called, naming it |

Both work in Electron. Dynamic binding is the choice for unusual embedders
(a host that exports Node-API from a module with another name):

```zig
const addon = napi.addAddon(b, .{
    .name = "electron",
    .root_source_file = b.path("src/lib.zig"),
    .target = b.standardTargetOptions(.{}),
    .optimize = b.standardOptimizeOption(.{}),
    .napi = b.dependency("napi", .{}),
    // Resolve Node-API in the running process instead of importing it
    // from an executable named `node.exe`.
    .host_binding = .dynamic,
});
```

With the CLI: `napi-zig build --dynamic-host`. Projects made by
`napi-zig new` also accept `zig build -Ddynamic-host`.

## Loading the addon

```js
// main process (or a utility process)
const addon = require('my-addon')
```

A renderer can only `require` a native addon with
`nodeIntegration: true`, `contextIsolation: false` and `sandbox: false`. The
usual, safer setup is to load the addon in the main or a utility process and
talk to it over IPC.

No rebuild for Electron's Node.js version is needed: Node-API is
ABI-stable, so the same binary works in Node.js and every Electron release
that supports the Node-API version it declares (8 by default).

## Testing it like CI does

```sh
npm install --no-save electron      # at the repository root
zig build test-electron             # Linux without a display: xvfb-run -a zig build test-electron
```

`examples/electron/app` loads the addon in the main process, a renderer and a
utility process and reports what each one saw; the example's own tests also
load it from a renamed copy of the `node` binary, which is the situation
Electron creates.
