# Benchmarks

The same workloads implemented four ways:

- `zig/lib.zig` - napi-zig (plain Zig functions, bindings derived at comptime)
- `c/addon.c` - hand-written C against Node-API, compiled with `zig cc`: the
  floor for any binding layer
- `rs/` - napi-rs 2.16 (`#[napi]` macros), `--release` with LTO
- plain JavaScript, in `run.mjs`

```sh
(cd bench/rs && cargo build --release)   # optional: include napi-rs
zig build bench
```

## Results

Node.js v22.23.5, linux-x64, Zig 0.17.1, rustc 1.97. Operations per second,
best of 7 batches; higher is better. Numbers vary by a few percent between
runs - read them as ratios, not absolutes.

| Workload | plain JS | napi-zig | C (Node-API) | napi-rs |
| --- | ---: | ---: | ---: | ---: |
| `add(1, 2)` - call overhead | 1148.0M | 28.2M | 33.9M | 30.3M |
| `greet('napi-zig')` - string in, string out | 166.2M | 12.3M | 7.1M | 8.2M |
| `midpoint(a, b)` - objects in, object out | 163.0M | 2.5M | 2.7M | 2.1M |
| `sumArray(1000 numbers)` - array conversion | 1.5M | 33.9k | 35.5k | 31.6k |
| `sumBuffer(64 B)` - zero-copy binary data | 13.9M | 23.2M | 25.8M | 10.6M |
| `sumBuffer(64 KiB)` - a tight loop over bytes | 15.2k | 584.5k | 383.5k | 162.4k |
| `sumBufferScalar(64 KiB)` - the same loop without `@Vector` (napi-zig only) | - | 90.5k | - | - |
| `fib(25)` - CPU-bound | 1.4k | 4.5k | 4.7k | 4.4k |
| `counter.inc()` - method call on a class instance | 160.8M | 17.9M | 19.3M | 19.3M |

## Reading them

- **Crossing the boundary is the cost.** For trivial work (`add`, `greet`,
  `midpoint`, a method call) plain JS is one to two orders of magnitude
  faster than *any* native addon: V8 inlines JS, while a Node-API call is
  tens of nanoseconds. Go native for work that is heavy per call
  (`fib`, large buffers), not for small helpers.
- **napi-zig is within about 20% of hand-written C** on call overhead and
  conversions, and on par with napi-rs. The remaining gap on `add` is the
  integer validation napi-zig does (it rejects `1.5` and out-of-range values
  where `napi_get_value_int32` silently truncates).
- **Strings are faster than the C baseline** because short strings are read
  with one Node-API call into a stack buffer, and the per-call allocator
  serves small allocations from the native stack instead of `malloc`.
- **Large buffers: write hot loops with `@Vector`.** The binding hands
  Zig a zero-copy slice with a single Node-API call, so a 64 KiB buffer is
  all loop. Zig 0.17.1 does not auto-vectorize the obvious scalar loop
  (`sumBufferScalar`, 90k ops/s), while clang and rustc do. The benchmark's
  `sumBuffer` is the same loop written with `@Vector` (ten lines, see
  `zig/lib.zig`): 6.5x faster than the scalar version and 1.5x faster than
  the auto-vectorized C. `examples/buffer` has the same function with tests.

Per-call work the binding does that the C baseline does not: argument type
and range checks with descriptive errors, a type-safe `this`, and an
allocator scoped to the call.
