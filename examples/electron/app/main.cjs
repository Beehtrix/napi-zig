// Electron end-to-end check, run by `tests/electron.mjs`:
//
//     electron app/main.cjs <path/to/electron.node>
//
// Loads the addon (built with dynamic host binding) in the three kinds of
// Electron process that can run native code - main, a renderer with Node
// integration, and a utility process - and prints one JSON line with what
// each of them saw. Exit code 0 only if all three could call into it.
'use strict'

const { app, BrowserWindow, ipcMain, utilityProcess } = require('electron')
const path = require('node:path')

const addonPath = path.resolve(process.argv[process.argv.length - 1])

function probe(addon) {
  return {
    bindingMode: addon.bindingMode(),
    hostSource: addon.hostSource(),
    sum: addon.add(40, 2),
    node: addon.hostInfo().major,
    napiVersion: addon.hostInfo().napiVersion,
  }
}

function fromRenderer() {
  return new Promise((resolve, reject) => {
    const window = new BrowserWindow({
      show: false,
      webPreferences: { nodeIntegration: true, contextIsolation: false, sandbox: false },
    })
    ipcMain.once('probe-result', (_event, result) => resolve(result))
    ipcMain.once('probe-error', (_event, message) => reject(new Error(`renderer: ${message}`)))
    window.webContents.on('render-process-gone', (_event, details) => reject(new Error(`renderer gone: ${details.reason}`)))
    window.loadFile(path.join(__dirname, 'renderer.html'), { query: { addon: addonPath } })
  })
}

function fromUtilityProcess() {
  return new Promise((resolve, reject) => {
    const child = utilityProcess.fork(path.join(__dirname, 'utility.cjs'), [addonPath])
    child.once('message', (message) => (message.error ? reject(new Error(`utility: ${message.error}`)) : resolve(message)))
    child.once('exit', (code) => reject(new Error(`utility process exited with code ${code} before answering`)))
  })
}

const timeout = setTimeout(() => {
  console.error('timed out')
  app.exit(2)
}, 60_000)

app.whenReady().then(async () => {
  try {
    const result = {
      electron: process.versions.electron,
      main: probe(require(addonPath)),
      renderer: await fromRenderer(),
      utility: await fromUtilityProcess(),
    }
    console.log(`NAPI_ZIG_RESULT ${JSON.stringify(result)}`)
    clearTimeout(timeout)
    app.exit(0)
  } catch (err) {
    console.error(err && err.stack ? err.stack : err)
    app.exit(1)
  }
})
