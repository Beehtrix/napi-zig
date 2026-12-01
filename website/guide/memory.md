# Allocators & memory

napi-zig never allocates behind your back in your code: a function that
needs memory says so by taking an allocator. Which allocator to use
depends on how long the memory must live.

## The per-call arena

A `std.mem.Allocator` parameter is
[injected](/guide/functions#injected-parameters): it receives an arena
that belongs to the current call and is released after the result has
been converted to JS. Allocate results from it and never free them:

```zig
pub fn greet(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    if (name.len == 0) return error.EmptyName;
    return std.fmt.allocPrint(alloc, "Hello, {s}!", .{name});
}
```

The arguments themselves (decoded strings, slices, structs) live in the
same arena. Small calls do not even touch the heap: the arena first serves
allocations from a 1 KiB buffer on the native stack.

Handles are not memory you manage, but they cost some: every element of
an array converted to or from JS takes one, and the engine keeps what it
refers to until its scope closes. napi-zig converts arrays longer than
1024 elements a chunk at a time, each in a handle scope of its own, so a
million-element argument or result takes no more handle memory than a
thousand-element one. (Elements that are themselves JS handles -
`napi.Value`, `napi.Function`, ... - keep theirs for the whole call.)

For a [`napi.Async`](/guide/async) task the arena is handed over to the
task and lives until the promise settles - across every run of a work
function that polls - so arguments stay valid on the pool thread and the
work function can allocate its result from it.

## Long-lived memory: `napi.allocator`

Memory that must outlive the call - class fields, iterator and stream
state, data handed to JS with `OwnedBuffer` or `ExternalString` - comes from
`napi.allocator`, the allocator napi-zig uses internally, and is freed in a
`deinit`:

```zig
pub const Animal = struct {
    name: []u8,
    legs: u32,

    pub fn init(name: []const u8, legs: u32) !Animal {
        return .{ .name = try napi.allocator.dupe(u8, name), .legs = legs };
    }

    pub fn deinit(self: *Animal) void {
        napi.allocator.free(self.name);
    }
};
```

`napi.allocator` is thread-safe (it is `std.heap.smp_allocator` natively),
so steps on the thread pool may use it too.

## Replacing the internal allocator

Declare `napi_allocator` in the root file to replace what napi-zig uses
internally - for example to count allocations in tests, as
`examples/async` does:

```zig
/// napi-zig's allocator (task arenas, wakers, stream state...), counting
/// its live allocations so that the tests can check that nothing leaks.
pub const napi_allocator: std.mem.Allocator = .{ .ptr = undefined, .vtable = &CountingAllocator.vtable };
```

## Who frees what

| Thing | Lives until |
| --- | --- |
| per-call arena (`Allocator` parameter, decoded strings and slices) | the result has been converted; for `Async(T)`, the promise settles |
| `napi.Value`, `napi.Function`, `Buffer.data` (borrowed JS memory) | the current native call returns |
| class instance (`*T`) | its JS object is collected (`deinit` runs) |
| `napi.External(T)` value | the external is collected (`T.deinit` runs); in the result of an `Async` task aborted after its work ran: when the task settles (1.13) |
| `AsyncIterator` / `Sink` / `Duplex` / `ReadableStream` state | its JS objects are collected and no step is in flight (`deinit` runs on the JS thread) |
| `ThreadsafeFunction` | every holder called `release()` |
| `napi.Captured` | handed back to JS, or `deinit()` |
| `napi.Ref` | `deinit(env)` |
| data bound with `napi.bind` | its env shuts down (`D.deinit` runs once) |
| `napi.OwnedBuffer` / `napi.ExternalString` data | the JS value is collected (freed with the allocator you gave) |

Rules that follow from this:

- Never store an arena allocation in something that outlives the call (a
  class field, a global, an iterator): copy it with `napi.allocator`.
- Never keep a `napi.Value` or a buffer view past the call. Keep a
  `napi.Ref`, `napi.Reference(T)`, `napi.WeakRef` or `napi.Captured`
  instead, or copy the bytes.
- Finalizers (`deinit`) run on the JS thread, at a time chosen by the GC.
  Do not rely on them for anything that must happen promptly - give the
  class an explicit `close()` and make `deinit` the safety net.

## Debugging leaks and crashes

Build with `-Doptimize=safe` (or debug) while developing: Zig's safety
checks catch out-of-bounds access, use of undefined values and integer
overflow, with stack traces. Release builds of the CLI default to `fast`.
