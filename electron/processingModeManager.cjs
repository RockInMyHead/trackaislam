const fs = require('fs');
const path = require('path');

const MODE_DEFINITIONS = {
  mode1: {
    id: 'mode1',
    label: 'Режим 1',
    processingMode: 'online',
    serverUrl: process.env.TRACKAI_MODE1_SERVER_URL || 'http://95.163.213.143',
    gpuProfile: '3090',
  },
  mode2: {
    id: 'mode2',
    label: 'Режим 2',
    processingMode: 'local_gpu',
    serverUrl: null,
    gpuProfile: 'rtx4060ti-16gb',
  },
  mode3: {
    id: 'mode3',
    label: 'Режим 3',
    processingMode: 'online',
    serverUrl: process.env.TRACKAI_MODE3_SERVER_URL || process.env.TRACKAI_MODE1_SERVER_URL || 'http://95.163.213.143',
    gpuProfile: '4060ti-remote',
  },
};

function createProcessingModeManager(options = {}) {
  const {
    app,
    localOnly = false,
    hasLocalGpu = true,
  } = options;
  const defaultModeId = localOnly && hasLocalGpu ? 'mode2' : 'mode1';
  let selectedModeId = defaultModeId;

  const configPath = () => path.join(app.getPath('userData'), 'processing-mode.json');

  function load() {
    try {
      const parsed = JSON.parse(fs.readFileSync(configPath(), 'utf8'));
      if (parsed?.selectedModeId && MODE_DEFINITIONS[parsed.selectedModeId]) {
        selectedModeId = parsed.selectedModeId;
      }
      if (!hasLocalGpu && selectedModeId === 'mode2') {
        selectedModeId = 'mode1';
        save();
      }
    } catch {
      selectedModeId = defaultModeId;
    }
  }

  function save() {
    try {
      fs.writeFileSync(configPath(), JSON.stringify({ selectedModeId }, null, 2), 'utf8');
    } catch {
      // ignore persistence errors
    }
  }

  function getDefinition(modeId = selectedModeId) {
    return MODE_DEFINITIONS[modeId] || MODE_DEFINITIONS[defaultModeId];
  }

  function listModes() {
    return Object.values(MODE_DEFINITIONS).map(({ id, label }) => ({ id, label }));
  }

  function getSelectedModeId() {
    return selectedModeId;
  }

  function setMode(modeId) {
    if (!MODE_DEFINITIONS[modeId]) {
      throw new Error(`Unknown processing mode: ${modeId}`);
    }
    selectedModeId = modeId;
    save();
    return getDefinition(modeId);
  }

  function getActiveServerUrl() {
    const def = getDefinition();
    return def.serverUrl || MODE_DEFINITIONS.mode1.serverUrl;
  }

  function getActiveGpuProfile() {
    return getDefinition().gpuProfile || '3090';
  }

  function usesRemoteProcessing() {
    return getDefinition().processingMode === 'online';
  }

  function allowsNetwork() {
    return usesRemoteProcessing();
  }

  function getInternalProcessingMode() {
    return getDefinition().processingMode;
  }

  load();

  return {
    MODE_DEFINITIONS,
    listModes,
    getDefinition,
    getSelectedModeId,
    setMode,
    getActiveServerUrl,
    getActiveGpuProfile,
    usesRemoteProcessing,
    allowsNetwork,
    getInternalProcessingMode,
  };
}

module.exports = {
  MODE_DEFINITIONS,
  createProcessingModeManager,
};
