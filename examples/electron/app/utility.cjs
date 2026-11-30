// Runs in an Electron utility process (a Node.js-like child of the main process).
'use strict'

try {
  const addon = require(process.argv[process.argv.length - 1])
  process.parentPort.postMessage({
    bindingMode: addon.bindingMode(),
    hostSource: addon.hostSource(),
    sum: addon.add(40, 2),
    node: addon.hostInfo().major,
    napiVersion: addon.hostInfo().napiVersion,
  })
} catch (err) {
  process.parentPort.postMessage({ error: String((err && err.stack) || err) })
}
