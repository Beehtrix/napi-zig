# Electron / renamed hosts

A normal Windows addon imports the Node-API functions from an executable
named `node.exe`. Inside Electron the host is `electron.exe`, so that import
cannot be satisfied. node-gyp works around this with a delay-load hook;
napi-zig instead offers **dynamic host binding**:

```zig
const addon = napi.addAddon(b, .{
    // ...
    .host_binding = .dynamic,
});
```

(or `napi-zig build --dynamic-host` with the CLI). The addon then imports
nothing from the host. When it is loaded it looks every Node-API function up
in the running process - the executable itself first, then any loaded module
that exports them (`node.dll`, `libnode.dll`, or whatever an embedder calls
it). The same mechanism is used on Linux and macOS (`dlsym`), so the whole
test suite of this repository also runs in this mode.

```sh
zig build                  # zig-out/electron.node
node --test                # works under plain Node.js too
npm install electron && npx electron .
```

`test/` also loads the addon from a copy of the Node.js binary under another
name, which is the situation Electron creates.

## Tested in a real Electron

`app/` is a small Electron program that loads the addon in the **main
process**, in a **renderer** (with Node integration) and in a **utility
process**, and reports what each one saw. CI runs it on Linux, macOS and
Windows:

```sh
npm install --no-save electron        # at the repository root
zig build test-electron               # Linux without a display: xvfb-run -a zig build test-electron
```

A renderer can only `require` a native addon with `nodeIntegration: true`
and `contextIsolation: false, sandbox: false`; the usual, safer setup is to
load the addon in the main or a utility process and talk to it over IPC.
