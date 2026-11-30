# Threads on WebAssembly

Build an addon for `wasm32-wasi` **with the `atomics` and `bulk_memory` CPU
features** and `napi.addAddon` produces a threaded module: shared memory,
[wasi-threads](https://github.com/WebAssembly/wasi-threads), no libc.

```sh
zig build                      # build.zig sets the target and features
node --test                    # needs @emnapi/core, @emnapi/runtime, @emnapi/wasi-threads
```

From another project: `zig build -Dtarget=wasm32-wasi -Dcpu=baseline+atomics+bulk_memory`
or `napi-zig build --target wasm32-wasi-threads`.

What works, with the same source as a native build:

| | How it runs here |
| --- | --- |
| `napi.Async(T)` | one wasm thread per task; completion is delivered to the JS thread through a thread-safe function. `cancelOn(signal)` and `CancelToken` work. |
| `napi.ThreadsafeFunction` | callable from any wasm thread |
| `napi.spawnDetached(f, args)` | fire-and-forget threads (see below) |
| `std.Thread.spawn(napi.thread_config, f, args)` + `join()` | threads you manage yourself |

`load.cjs` and `worker.cjs` are a complete loader: the first creates the
shared memory and starts a `worker_threads` worker (running the second) for
every wasm thread.

## Things to know

- **Do not `detach()` a thread.** A detached wasi thread frees its own
  stack while running on its creator's stack. Use `napi.spawnDetached`
  (which joins finished threads lazily) or `join()`.
- **No thread pool.** emnapi's pool is a C library built on pthreads, which
  Zig's bundled wasi-libc only stubs out. Every `Async` task therefore gets
  its own thread - fine for coarse work, wasteful for thousands of tiny
  tasks. Each wasm thread is a JS worker with its own module instance.
- **Memory bounds are fixed at link time** (`wasm_initial_memory`,
  `wasm_max_memory` in `addAddon`, 32 MiB / 1 GiB by default); the loader
  must create the shared memory with matching bounds.
- The standard library has no allocator for threaded wasm, so napi-zig
  ships one (`src/core/wasm_heap.zig`) and installs it as the page allocator.
- Tested on Node.js with emnapi 1.x. Browsers additionally need
  cross-origin isolation for `SharedArrayBuffer`; that is not tested here.
