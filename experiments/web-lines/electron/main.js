// One window with the test page, as an app made with Electron shows it: electron . <address>
const { app, BrowserWindow } = require("electron");
const path = require("node:path");
const os = require("node:os");

app.setPath("userData", path.join(os.tmpdir(), "pim-electron-" + process.pid));
app.whenReady().then(() => {
  new BrowserWindow({ x: 60, y: 60, width: 1000, height: 760 }).loadURL(process.argv[2]);
});
app.on("window-all-closed", () => app.quit());
