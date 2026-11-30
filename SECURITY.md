# Security policy

## Supported versions

Security fixes are made for the latest minor release of napi-zig and of
`@hunghg255/napi-zig-cli`.

| Version | Supported |
| --- | --- |
| 1.x (latest minor) | yes |
| older | no |

## Reporting a vulnerability

Please **do not open a public issue** for a security problem.

Report it privately through GitHub: on the repository page, open
**Security -> Report a vulnerability**
(<https://github.com/hunghg255/napi-zig/security/advisories/new>). Include:

- what the problem is and what an attacker could do with it;
- the napi-zig, Zig and Node.js versions and the platform;
- a minimal addon (`src/lib.zig`) and the JavaScript that triggers it.

You can expect an acknowledgement within a week. Once the report is
confirmed, a fix is prepared privately, released, and then disclosed in the
changelog with credit to the reporter (unless you prefer otherwise).

## What counts

napi-zig sits between untrusted JavaScript values and native memory, so the
framework aims to make these impossible from JS, for addons that use only
the documented, safe API:

- memory corruption or out-of-bounds access caused by argument values
  (wrong types, foreign objects passed as class instances, extreme lengths);
- use-after-free of class instances, iterators, references or task state;
- crashes (as opposed to JS exceptions) from malformed input.

Not in scope: bugs in an addon's own Zig code, misuse of `napi.sys` / raw
Node-API, of memory the documentation says is borrowed (e.g. keeping
`Buffer.data` after the call), or problems in Zig, Node.js or emnapi
themselves - though we are glad to hear about those and will help route them.
