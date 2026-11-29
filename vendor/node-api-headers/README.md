# node-api-headers 1.9.0

Unmodified copy of `include/` and `def/` from the
[node-api-headers](https://www.npmjs.com/package/node-api-headers) npm package
(MIT, see `LICENSE`).

- `include/` is reference material: napi-zig declares the C ABI by hand in
  `src/c.zig` and does not compile these headers.
- `def/node.def` is generated: the union of `js_native_api.def` and
  `node_api.def`, used to create the Windows import library for `node.exe`.

To update: `npm pack node-api-headers`, copy `include/` and `def/`, then
regenerate `def/node.def`:

    { echo "NAME NODE.EXE"; echo "EXPORTS"; \
      cat def/js_native_api.def def/node_api.def | grep -v "^NAME\|^EXPORTS" | grep . | sort -u; } > def/node.def
