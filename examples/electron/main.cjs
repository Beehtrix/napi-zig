// Electron main process: `npm install electron && zig build && npx electron .`
//
// The addon is loaded exactly like in Node.js. What makes it work here on
// Windows is `.host_binding = .dynamic` in build.zig: the binary does not
// import from `node.exe`, which does not exist inside electron.exe.
const { app } = require('electron')
const addon = require('./zig-out/electron.node')

app.whenReady().then(() => {
  console.log('binding mode:', addon.bindingMode())
  console.log('host:', addon.hostInfo(), 'electron', process.versions.electron)
  console.log('2 + 3 =', addon.add(2, 3))
  app.quit()
})
