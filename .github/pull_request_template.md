## What and why

<!-- What does this change, and what problem does it solve? Link the issue if there is one. -->

## How it was tested

<!-- Commands you ran and on which platform(s). Say what you could NOT test locally (e.g. Windows, macOS). -->

- [ ] `zig build test`
- [ ] `cd cli && npm test` (if the CLI or its template changed)
- [ ] `zig fmt --check build.zig build src examples tests bench cli/template`
- [ ] `python3 tools/gen_c_wrappers.py --check` (if `src/sys/sys.zig` changed)

## Checklist

- [ ] New behaviour has a test in the matching `examples/<name>/test/` (and `types/usage.ts` if it affects the generated `.d.ts`)
- [ ] Public API changes are reflected in `docs/API.md`, the type mapping tables and `CHANGELOG.md`
- [ ] Commits are focused and their messages explain the reasoning
