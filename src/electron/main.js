// Kuroko's Electron app: empty on purpose. Kuroko drives this main process
// from Julia through the Node inspector (`--inspect`), and opens its windows
// with `new electron.BrowserWindow(...)`; the pages it drives over CDP.
const electron = require('electron');
globalThis.electron = electron;

// Windows come and go with the tests: the last one closing must not end the app.
electron.app.on('window-all-closed', () => {});

// Nothing a page does may put a window on the screen or wait for a person:
// a link to a new tab or `window.open` gets a hidden window, and a download
// goes to the temp folder instead of asking where to save it.
electron.app.on('web-contents-created', (e, wc) => {
    wc.setWindowOpenHandler(() => ({action: 'allow', overrideBrowserWindowOptions: {
        show: false, webPreferences: {offscreen: true, backgroundThrottling: false, disableDialogs: true}}}));
});
electron.app.whenReady().then(() => {
    electron.session.defaultSession.on('will-download', (e, item) =>
        item.setSavePath(require('path').join(electron.app.getPath('temp'), item.getFilename())));
});
