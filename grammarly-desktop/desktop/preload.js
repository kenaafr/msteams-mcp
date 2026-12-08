const { contextBridge, ipcRenderer, clipboard } = require('electron');

contextBridge.exposeInMainWorld('writingAssistant', {
  reviewText: (text, tone) => ipcRenderer.invoke('review-text', { text, tone }),
  onReviewStatus: (callback) => {
    const listener = (_event, message) => callback(message);
    ipcRenderer.on('review-status', listener);
    return () => ipcRenderer.removeListener('review-status', listener);
  },
  getSettings: () => ipcRenderer.invoke('get-settings'),
  saveSettings: (settings) => ipcRenderer.invoke('save-settings', settings),
  openApiKeyPage: () => ipcRenderer.invoke('open-api-key-page'),
  createDesktopShortcut: () => ipcRenderer.invoke('create-desktop-shortcut'),
  pasteBackToOriginal: (text) => ipcRenderer.invoke('paste-back-to-original', text),
  cancelCapture: () => ipcRenderer.invoke('cancel-capture'),
  onCapturedText: (callback) => {
    const listener = (_event, payload) => callback(payload);
    ipcRenderer.on('captured-text', listener);
    return () => ipcRenderer.removeListener('captured-text', listener);
  },
  onCaptureStatus: (callback) => {
    const listener = (_event, payload) => callback(payload);
    ipcRenderer.on('capture-status', listener);
    return () => ipcRenderer.removeListener('capture-status', listener);
  },
  onPasteBackComplete: (callback) => {
    const listener = () => callback();
    ipcRenderer.on('paste-back-complete', listener);
    return () => ipcRenderer.removeListener('paste-back-complete', listener);
  },
  pasteFromClipboard: () => clipboard.readText(),
  copyToClipboard: (text) => clipboard.writeText(text)
});
