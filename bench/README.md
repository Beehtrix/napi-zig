# Benchmarks

The same seven workloads implemented four ways:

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
| `add(1, 2)` - call overhead | 1243.9M | 29.6M | 35.8M | 32.3M |
| `greet('napi-zig')` - string in, string out | 180.4M | 13.1M | 8.2M | 8.7M |
| `midpoint(a, b)` - objects in, object out | 179.6M | 2.8M | 3.1M | 2.4M |
| `sumArray(1000 numbers)` - array conversion | 1.5M | 36.7k | 38.7k | 34.0k |
| `sumBuffer(64 B)` - zero-copy binary data | 15.8M | 22.1M | 27.4M | 11.5M |
| `sumBuffer(64 KiB)` - a tight loop over bytes | 16.5k | 90.6k | 373.7k | 158.6k |
| `fib(25)` - CPU-bound | 1.4k | 3.8k | 4.9k | 4.5k |
| `counter.inc()` - method call on a class instance | 156.7M | 18.0M | 19.6M | 18.0M |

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
- **`sumBuffer(64 KiB)` measures the compiler, not the binding.** Zig 0.17.1
  does not auto-vectorize this scalar loop, while clang and rustc do. Writing
  the loop with `@Vector` closes the gap; it is left as a plain loop here to
  show what straightforward code gets.

Per-call work the binding does that the C baseline does not: argument type
and range checks with descriptive errors, a type-safe `this`, and an
allocator scoped to the call.
