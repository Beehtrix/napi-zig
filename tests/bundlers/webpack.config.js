// webpack 5: the packages' browser entries as they are. webpack copies the
// .wasm (`new URL('./x.wasm', import.meta.url)` is an asset module) and
// bundles the thread worker (`new Worker(new URL(...))`); top-level await
// is on by default.
//
// (tests/bundlers/run.mjs: `webpack --output-path <dir>`, then writes the
// pages that load single.js and threads.js.)
export default {
  mode: 'production',
  context: import.meta.dirname,
  entry: { single: './src/single.js', threads: './src/threads.js' },
  output: { filename: '[name].js', clean: true },
  stats: 'errors-warnings',
  performance: { hints: false },
}
