const { contextBridge, ipcRenderer, clipboard } = require('electron');

contextBridge.exposeInMainWorld('writingAssistant', {
  reviewText: (text, tone) => ipcRenderer.invoke('review-text', { text, tone }),
  getSettings: () => ipcRenderer.invoke('get-settings'),
  saveSettings: (settings) => ipcRenderer.invoke('save-settings', settings),
  openApiKeyPage: () => ipcRenderer.invoke('open-api-key-page'),
  pasteFromClipboard: () => clipboard.readText(),
  copyToClipboard: (text) => clipboard.writeText(text)
});
