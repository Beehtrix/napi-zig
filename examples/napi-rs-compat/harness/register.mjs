// `node --import ./harness/register.mjs <spec>`: maps the test-only
// dependencies of napi-rs's test files (ava, sinon, rxjs, core-js) to the
// small local stand-ins in this directory, so that the copied files run
// unchanged and offline.
import { register } from 'node:module'

register('./hooks.mjs', import.meta.url)
