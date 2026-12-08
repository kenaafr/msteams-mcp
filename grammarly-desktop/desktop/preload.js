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
  pasteFromClipboard: () => clipboard.readText(),
  copyToClipboard: (text) => clipboard.writeText(text)
});
