const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

function detectNvidiaGpu() {
  if (process.platform !== 'win32') return false;
  try {
    execFileSync('nvidia-smi', ['--query-gpu=name', '--format=csv,noheader'], {
      windowsHide: true,
      timeout: 4000,
      stdio: ['ignore', 'pipe', 'ignore'],
    });
    return true;
  } catch {
    return false;
  }
}

function configurePortableDataDir(app) {
  if (!app.isPackaged || process.platform !== 'win32') return null;
  const dataDir = process.env.TRACKAI_USER_DATA_DIR
    || path.join(path.dirname(process.execPath), 'TrackAIData');
  try {
    fs.mkdirSync(dataDir, { recursive: true });
    app.setPath('userData', dataDir);
    return dataDir;
  } catch {
    return null;
  }
}

function configureSoftwareRendering(app) {
  const forceGpu = process.env.TRACKAI_ENABLE_GPU === '1';
  if (forceGpu) return { softwareRendering: false, reason: 'env_override' };

  app.disableHardwareAcceleration();
  app.commandLine.appendSwitch('disable-gpu');
  app.commandLine.appendSwitch('disable-gpu-sandbox');
  app.commandLine.appendSwitch('no-sandbox');
  app.commandLine.appendSwitch('disable-features', 'Vulkan');

  return { softwareRendering: true, reason: 'default_no_gpu_safe' };
}

function bootstrapDesktopGraphics(app) {
  const dataDir = configurePortableDataDir(app);
  const rendering = configureSoftwareRendering(app);
  const hasNvidiaGpu = detectNvidiaGpu();
  return {
    dataDir,
    hasNvidiaGpu,
    ...rendering,
  };
}

module.exports = {
  bootstrapDesktopGraphics,
  detectNvidiaGpu,
  configurePortableDataDir,
  configureSoftwareRendering,
};
