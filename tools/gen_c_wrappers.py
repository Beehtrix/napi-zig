#!/usr/bin/env python3
"""Regenerates the call wrappers in src/sys/sys.zig from its signature table.

src/sys/sys.zig declares every Node-API function once, by hand, as a function type
inside `pub const sig = struct { ... }`. Each needs a matching `pub inline fn`
that forwards to the host (a link-time import, or a runtime-resolved pointer
when the addon is built with dynamic host binding). Zig cannot generate
declarations at comptime, so this script writes them:

    python3 tools/gen_c_wrappers.py

`zig build test` fails if the generated block is out of date.
"""
import re
import sys
from pathlib import Path

PATH = Path(__file__).resolve().parent.parent / "src" / "sys" / "sys.zig"
BEGIN = "// BEGIN GENERATED WRAPPERS (tools/gen_c_wrappers.py)\n"
END = "// END GENERATED WRAPPERS\n"
SIG = re.compile(r"^    pub const (\w+) = fn \((.*)\) callconv\(\.c\) (.+);$")


def split_params(params: str) -> list[str]:
    parts, depth, current = [], 0, ""
    for ch in params:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append(current.strip())
            current = ""
        else:
            current += ch
    if current.strip():
        parts.append(current.strip())
    return parts


def generate(source: str) -> str:
    wrappers = []
    for line in source.splitlines():
        match = SIG.match(line)
        if not match:
            continue
        name, params, ret = match.groups()
        names = [p.split(":", 1)[0].strip() for p in split_params(params)]
        call = f'host("{name}")({", ".join(names)})'
        body = f"{call};" if ret == "noreturn" else f"return {call};"
        wrappers.append(f"pub inline fn {name}({params}) {ret} {{\n    {body}\n}}\n")
    return "\n".join(wrappers)


def main() -> int:
    source = PATH.read_text()
    head, rest = source.split(BEGIN)
    _, tail = rest.split(END)
    updated = head + BEGIN + generate(head) + END + tail
    if "--check" in sys.argv:
        if updated != source:
            print("src/sys/sys.zig: generated wrappers are out of date; run tools/gen_c_wrappers.py", file=sys.stderr)
            return 1
        return 0
    PATH.write_text(updated)
    return 0


if __name__ == "__main__":
    sys.exit(main())
