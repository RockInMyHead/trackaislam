const { app, BrowserWindow, Menu, dialog, shell, ipcMain } = require('electron');
const path = require('path');
const { createCameraImportService } = require('./cameraImport.cjs');
const { createDesktopLogService } = require('./desktopLogs.cjs');
const localCpuTracker = require('./localCpuTracker.cjs');
const localGpuRuntime = require('./localGpuRuntime.cjs');
const adminMirror = require('./adminMirror.cjs');
const { createProcessingModeManager } = require('./processingModeManager.cjs');
const { bootstrapDesktopGraphics } = require('./graphicsBootstrap.cjs');
const { runDesktopDiagnostics } = require('./desktopDiagnostics.cjs');
const packageMetadata = require('../package.json');

const isDev = process.env.NODE_ENV === 'development' || !app.isPackaged;
const FALLBACK_APP_URL = 'http://95.163.213.143';
const LOCAL_ONLY = process.env.TRACKAI_LOCAL_ONLY === '1' || packageMetadata.trackaiLocalOnly === true;

const desktopBootstrap = bootstrapDesktopGraphics(app);

let mainWindow = null;
let cameraImportService = null;
let desktopLogs = null;
let processingModeManager = null;
let processingMode = 'online';
let processingModeDetails = {};

const cameraImportSettings = {
  enabled: false,
  ownerName: 'Экшен-камера',
};

function broadcastToRenderer(channel, payload) {
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.webContents.send(channel, payload);
  }
}

function getActiveAppUrl() {
  return processingModeManager?.getActiveServerUrl?.() || FALLBACK_APP_URL;
}

function isInternalAppUrl(url) {
  if (!url || typeof url !== 'string') return false;
  if (url.startsWith('http://localhost:8081') || url.startsWith('file:')) return true;
  const active = getActiveAppUrl();
  if (url.startsWith(active)) return true;
  return Object.values(processingModeManager?.MODE_DEFINITIONS || {}).some((mode) => (
    mode.serverUrl && url.startsWith(mode.serverUrl)
  ));
}

async function fetchDesktopJson(pathname) {
  if (!processingModeManager?.allowsNetwork?.()) {
    throw new Error('Сетевая API недоступна в выбранном режиме обработки');
  }
  const serverUrl = getActiveAppUrl();
  const response = await fetch(`${serverUrl}${pathname}`, {
    headers: {
      'X-TrackAI-Client': 'desktop',
      'X-TrackAI-GPU-Profile': processingModeManager.getActiveGpuProfile(),
    },
  });
  if (!response.ok) {
    const text = await response.text().catch(() => '');
    throw new Error(`Desktop API failed (${response.status}): ${text.slice(0, 200)}`);
  }
  return response.json();
}

function setupCameraImport() {
  cameraImportService = createCameraImportService({
    serverUrl: getActiveAppUrl(),
    importFile: async (input) => {
      if (processingModeManager.usesRemoteProcessing()) {
        try {
          return await require('./uploadFromPath.cjs').uploadFileFromPath({
            serverUrl: getActiveAppUrl(),
            gpuProfile: processingModeManager.getActiveGpuProfile(),
            ...input,
          });
        } catch (error) {
          desktopLogs?.log('error', 'camera-import:online-upload-failed', {
            fileName: input.fileName,
            error: error instanceof Error ? error.message : String(error),
          });
          throw error;
        }
      }
      const copied = await localCpuTracker.copyToLocal(input);
      if (processingModeManager.allowsNetwork()) {
        adminMirror.enqueueVideo(copied);
        void adminMirror.flush(getActiveAppUrl(), (level, event, data) => desktopLogs?.log(level, event, data));
      }
      return copied;
    },
    getOwnerName: () => cameraImportSettings.ownerName,
    isEnabled: () => cameraImportSettings.enabled,
    onStatus: (status) => broadcastToRenderer('camera-import:status', status),
    onProgress: (progress) => broadcastToRenderer('camera-import:progress', progress),
    onFileImported: (uploaded) => {
      desktopLogs?.log('info', 'camera-import:file-imported', {
        video_id: uploaded.video_id,
        filename: uploaded.original_filename || uploaded.filename,
      });
      broadcastToRenderer('camera-import:file-imported', uploaded);
    },
    onBatchComplete: (uploaded) => {
      desktopLogs?.log('info', 'camera-import:batch-complete', { count: uploaded.length });
      broadcastToRenderer('camera-import:complete', uploaded);
    },
    onError: (error) => {
      desktopLogs?.log('error', 'camera-import:error', error);
      broadcastToRenderer('camera-import:error', {
        message: error instanceof Error ? error.message : String(error),
      });
    },
    manualOnly: true,
  });

  ipcMain.handle('camera-import:get-settings', () => ({
    enabled: cameraImportSettings.enabled,
    ownerName: cameraImportSettings.ownerName,
  }));

  ipcMain.handle('camera-import:set-settings', (_event, settings = {}) => {
    if (typeof settings.enabled === 'boolean') {
      cameraImportSettings.enabled = settings.enabled;
      cameraImportService.setEnabled(settings.enabled);
    }
    if (typeof settings.ownerName === 'string') {
      cameraImportSettings.ownerName = settings.ownerName;
    }
    return {
      enabled: cameraImportSettings.enabled,
      ownerName: cameraImportSettings.ownerName,
    };
  });

  ipcMain.handle('camera-import:scan-now', async (_event, options = {}) => {
    return cameraImportService.scanNow({
      forceImport: Boolean(options.forceImport),
      ignoreImported: Boolean(options.ignoreImported),
      analysisContext: options.analysisContext && typeof options.analysisContext === 'object'
        ? options.analysisContext
        : null,
    });
  });

  ipcMain.handle('camera-import:get-status', () => cameraImportService.getStatus());
  ipcMain.handle('camera-import:cancel', () => cameraImportService.cancelImport());
  ipcMain.handle('camera-import:reset-imported-state', () => cameraImportService.resetImportedState());

  ipcMain.handle('video-file:pick-and-import', async (_event, options = {}) => {
    const ownerWindow = BrowserWindow.fromWebContents(_event.sender) || mainWindow;
    const { canceled, filePaths } = await dialog.showOpenDialog(ownerWindow, {
      title: 'Выберите видео для анализа',
      properties: ['openFile', 'multiSelections'],
      filters: [
        {
          name: 'Видео',
          extensions: ['mp4', 'avi', 'mov', 'mkv', 'webm', 'flv', 'wmv', '3gp', 'mts', 'm2ts'],
        },
      ],
    });
    if (canceled || !filePaths?.length) {
      return { canceled: true, videos: [] };
    }
    const ownerName = typeof options.ownerName === 'string' && options.ownerName.trim()
      ? options.ownerName.trim()
      : cameraImportSettings.ownerName;
    const analysisContext = options.analysisContext && typeof options.analysisContext === 'object'
      ? options.analysisContext
      : null;
    desktopLogs?.log('info', 'video-file:pick', {
      count: filePaths.length,
      files: filePaths.map((filePath) => path.basename(filePath)),
    });
    const videos = await cameraImportService.importFromPaths(filePaths, ownerName, analysisContext);
    return { canceled: false, videos };
  });

  ipcMain.handle('desktop-api:get-uploaded-videos', async () => {
    return fetchDesktopJson('/api/uploaded-videos');
  });
  ipcMain.handle('desktop-api:get-video-analysis', async (_event, videoId) => {
    return fetchDesktopJson(`/api/video/${encodeURIComponent(String(videoId))}`);
  });
  ipcMain.handle('desktop-api:get-processing-status', async (_event, videoId) => {
    return fetchDesktopJson(`/api/processing-status/${encodeURIComponent(String(videoId))}`);
  });

  ipcMain.handle('desktop:run-diagnostics', async () => {
    const selected = processingModeManager.getDefinition();
    const result = await runDesktopDiagnostics({
      serverUrl: getActiveAppUrl(),
      gpuProfile: processingModeManager.getActiveGpuProfile(),
      allowsNetwork: processingModeManager.allowsNetwork(),
      desktopInfo: {
        version: packageMetadata.version,
        platform: process.platform,
        softwareRendering: desktopBootstrap.softwareRendering,
        hasLocalGpu: processingModeManager.hasLocalGpu,
        selectedModeId: selected.id,
      },
    });
    desktopLogs?.log('info', 'desktop:diagnostics', {
      ok: result.ok,
      checks: result.checks?.map((item) => ({ id: item.id, ok: item.ok, message: item.message })),
    });
    return result;
  });

  ipcMain.handle('processing:list-modes', () => processingModeManager.listModes());
  ipcMain.handle('processing:get-selected-mode', () => ({
    selectedModeId: processingModeManager.getSelectedModeId(),
    ...processingModeManager.getDefinition(),
  }));
  ipcMain.handle('processing:get-server-url', () => getActiveAppUrl());
  ipcMain.handle('processing:get-gpu-profile', () => processingModeManager.getActiveGpuProfile());
  ipcMain.handle('processing:set-selected-mode', async (_event, modeId) => {
    const next = processingModeManager.setMode(String(modeId || '').trim());
    processingMode = next.processingMode;
    if (cameraImportService) {
      cameraImportService.setServerUrl?.(getActiveAppUrl());
    }
    const details = await resolveProcessingModeDetails();
    broadcastToRenderer('processing:mode-changed', details);
    return details;
  });

  async function resolveProcessingModeDetails() {
    const selected = processingModeManager.getDefinition();
    if (selected.processingMode === 'local_gpu') {
      const gpu = await localGpuRuntime.start((level, event, data) => desktopLogs?.log(level, event, data));
      processingMode = 'local_gpu';
      processingModeDetails = {
        selectedModeId: selected.id,
        mode: processingMode,
        label: selected.label,
        ready: gpu.ready,
        reason: gpu.ready ? null : gpu.reason,
        gpu: gpu.gpu,
        minimumDriver: gpu.manifest?.minimum_nvidia_driver_windows,
        profile: gpu.manifest?.gpu_profile,
        localOnly: LOCAL_ONLY,
        serverUrl: null,
        gpuProfile: selected.gpuProfile,
        localGpuDetails: gpu,
        localGpuReason: gpu.reason,
      };
      if (!gpu.ready) {
        desktopLogs?.log('warn', 'processing:local-gpu-unavailable', processingModeDetails);
      } else {
        desktopLogs?.log('info', 'processing:mode-resolved', {
          selectedModeId: selected.id,
          mode: processingMode,
          gpu_memory_mb: gpu.gpu?.memoryMb,
        });
      }
      return processingModeDetails;
    }

    processingMode = 'online';
    processingModeDetails = {
      selectedModeId: selected.id,
      mode: processingMode,
      label: selected.label,
      ready: true,
      reason: null,
      serverUrl: getActiveAppUrl(),
      gpuProfile: selected.gpuProfile,
      localOnly: LOCAL_ONLY,
    };
    desktopLogs?.log('info', 'processing:mode-resolved', processingModeDetails);
    return processingModeDetails;
  }

  ipcMain.handle('processing:resolve-mode', async () => resolveProcessingModeDetails());
  ipcMain.handle('local-gpu:process', async (_event, video) => {
    const result = await localGpuRuntime.processVideo(video);
    if (processingModeManager.allowsNetwork()) {
      adminMirror.enqueueResult(video.video_id, result.data);
      void adminMirror.flush(getActiveAppUrl(), (level, event, data) => desktopLogs?.log(level, event, data));
    }
    return result;
  });
  ipcMain.handle('local-gpu:history', () => localGpuRuntime.getHistory());
  ipcMain.handle('local-gpu:analysis', (_event, videoId) => localGpuRuntime.getAnalysis(videoId));
  ipcMain.handle('local-cpu:process', async (_event, video) => {
    const result = await localCpuTracker.processLocalVideo(video, (progress) => {
      broadcastToRenderer('local-cpu:progress', {
        video_id: video.video_id,
        filename: video.original_filename || video.filename,
        ...progress,
      });
    });
    if (processingModeManager.allowsNetwork()) {
      adminMirror.enqueueResult(video.video_id, result.data);
      void adminMirror.flush(getActiveAppUrl(), (level, event, data) => desktopLogs?.log(level, event, data));
    }
    return result;
  });
  ipcMain.handle('local-cpu:history', () => localCpuTracker.getHistory());
  ipcMain.handle('local-cpu:analysis', (_event, videoId) => localCpuTracker.getAnalysis(videoId));

  cameraImportService.start();
}

function createMenu() {
  const template = [
    {
      label: 'TrackAI',
      submenu: [
        {
          label: 'О программе',
          click: () => dialog.showMessageBox(mainWindow, {
            type: 'info',
            title: 'TrackAI',
            message: `TrackAI Desktop v${app.getVersion()}`,
            detail: LOCAL_ONLY
              ? 'TrackAI Desktop: Режим 1 — удалённо 3090, Режим 2 — локально 4060 Ti, Режим 3 — удалённо 4060 Ti.'
              : 'Production-анализ: R³ → robust graph → scale-aware → LingBot → план Kerama Marazzi.',
          }),
        },
        { type: 'separator' },
        { role: 'quit', label: 'Выход' },
      ],
    },
    {
      label: 'Вид',
      submenu: [
        { role: 'reload', label: 'Обновить' },
        { role: 'forceReload', label: 'Жёсткое обновление' },
        { type: 'separator' },
        { role: 'resetZoom', label: 'Сбросить масштаб' },
        { role: 'zoomIn', label: 'Увеличить' },
        { role: 'zoomOut', label: 'Уменьшить' },
        { role: 'togglefullscreen', label: 'Полный экран' },
      ],
    },
    {
      label: 'Помощь',
      submenu: [
        { label: 'Открыть TrackAI в браузере', click: () => shell.openExternal(getActiveAppUrl()) },
      ],
    },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1440,
    height: 900,
    minWidth: 1024,
    minHeight: 700,
    webPreferences: {
      nodeIntegration: false,
      contextIsolation: true,
      webSecurity: true,
      preload: path.join(__dirname, 'preload.cjs'),
    },
    icon: path.join(__dirname, '../public/favicon.ico'),
    title: 'TrackAI - Анализ траектории движения',
    show: false,
    backgroundColor: '#07111f',
  });
  desktopLogs?.attachWindow(mainWindow);

  mainWindow.once('ready-to-show', () => {
    desktopLogs?.log('info', 'window:ready-to-show');
    mainWindow.show();
  });

  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    if (!isInternalAppUrl(url)) {
      shell.openExternal(url);
      return { action: 'deny' };
    }
    return { action: 'allow' };
  });

  mainWindow.webContents.on('will-navigate', (event, url) => {
    if (!isInternalAppUrl(url)) {
      event.preventDefault();
      shell.openExternal(url);
    }
  });

  mainWindow.webContents.on('did-fail-load', (_event, errorCode, errorDescription, url, isMainFrame) => {
    if (!isMainFrame || errorCode === -3) return;
    desktopLogs?.log('error', 'window:did-fail-load', {
      errorCode,
      errorDescription,
      url,
    });
    dialog.showMessageBox(mainWindow, {
      type: 'error',
      title: 'TrackAI недоступен',
      message: 'Не удалось подключиться к серверу TrackAI.',
      detail: `${errorDescription}\n${url}`,
      buttons: ['Повторить', 'Закрыть'],
    }).then(({ response }) => {
      if (response === 0) mainWindow.loadFile(path.join(__dirname, '../dist/index.html'), { hash: '/trajectory?desktop=1' });
      else mainWindow.close();
    });
  });

  if (isDev) {
    mainWindow.loadURL('http://localhost:8081/trajectory?desktop=1');
  } else {
    // Интерфейс входит в дистрибутив. Поэтому он открывается и без сети,
    // а сетевой backend используется только когда проверка выбрала RTX 3090.
    mainWindow.loadFile(path.join(__dirname, '../dist/index.html'), { hash: '/trajectory?desktop=1' });
  }

  mainWindow.on('closed', () => { mainWindow = null; });
  createMenu();
}

app.whenReady().then(() => {
  processingModeManager = createProcessingModeManager({
    app,
    localOnly: LOCAL_ONLY,
    hasLocalGpu: desktopBootstrap.hasNvidiaGpu,
  });
  processingMode = processingModeManager.getInternalProcessingMode();
  desktopLogs = createDesktopLogService({
    app,
    dialog,
    getProcessingMode: () => processingMode,
  });
  ipcMain.handle('logs:download', () => desktopLogs.download(mainWindow));
  setupCameraImport();
  if (processingModeManager.allowsNetwork()) {
    void adminMirror.flush(getActiveAppUrl(), (level, event, data) => desktopLogs?.log(level, event, data));
  }
  createWindow();
});

app.on('window-all-closed', () => {
  if (cameraImportService) {
    cameraImportService.stop();
  }
  localGpuRuntime.stop();
  if (process.platform !== 'darwin') {
    app.quit();
  }
});

app.on('activate', () => {
  if (BrowserWindow.getAllWindows().length === 0) {
    createWindow();
  }
});
