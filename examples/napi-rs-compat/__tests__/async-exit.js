// Copied from napi-rs (https://github.com/napi-rs/napi-rs), file
// examples/napi/__tests__/async-exit.js at commit dae6320222b0713312a8ad410554eae5ccad81f8.
// MIT License, Copyright (c) 2020-present LongYinan: see NOTICE.md in this directory.
import assert from 'node:assert'

import { fetch } from '../index.cjs'

const res = await fetch(process.env.ASYNC_EXIT_URL, {
  headers: {
    Accept: 'application/json',
  },
})

assert(res instanceof Response)

console.info(
  `[${import.meta.filename.split('/').pop()}] All assertions passed.`,
)
