async function fetchJson(url, options = {}, timeoutMs = 15000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(url, { ...options, signal: controller.signal });
    const text = await response.text();
    let body = null;
    try {
      body = text ? JSON.parse(text) : null;
    } catch {
      body = { raw: text.slice(0, 400) };
    }
    return { ok: response.ok, status: response.status, body };
  } finally {
    clearTimeout(timer);
  }
}

function check(label, ok, message, details = {}) {
  return { id: label, ok: Boolean(ok), message: String(message || ''), details };
}

async function runDesktopDiagnostics(options = {}) {
  const {
    serverUrl,
    gpuProfile,
    allowsNetwork,
    desktopInfo = {},
  } = options;
  const checks = [];
  const startedAt = Date.now();

  checks.push(check(
    'desktop',
    true,
    `TrackAI Desktop ${desktopInfo.version || 'unknown'} (${desktopInfo.platform || process.platform})`,
    {
      softwareRendering: desktopInfo.softwareRendering,
      hasLocalGpu: desktopInfo.hasLocalGpu,
      selectedModeId: desktopInfo.selectedModeId,
    },
  ));

  if (!allowsNetwork) {
    checks.push(check('server', false, 'Сетевой режим выключен — доступен только локальный Mode 2'));
    return { ok: false, checks, elapsedMs: Date.now() - startedAt };
  }

  const headers = {
    'X-TrackAI-Client': 'desktop',
    'X-TrackAI-GPU-Profile': gpuProfile || '3090',
  };

  const health = await fetchJson(`${serverUrl}/api/health`, { headers });
  checks.push(check(
    'server',
    health.ok && health.body?.status === 'healthy',
    health.ok ? 'Staging API отвечает' : `Staging API недоступен (HTTP ${health.status})`,
    { status: health.status, service: health.body?.service },
  ));

  const diagnostics = await fetchJson(`${serverUrl}/api/desktop-diagnostics`, { headers }, 30000);
  if (diagnostics.ok && diagnostics.body?.checks) {
    for (const [key, value] of Object.entries(diagnostics.body.checks)) {
      if (!value || typeof value !== 'object') continue;
      checks.push(check(
        key,
        value.ok,
        value.message || (value.ok ? 'OK' : 'Ошибка'),
        value.details || {},
      ));
    }
  } else {
    checks.push(check(
      'pipeline',
      false,
      diagnostics.ok
        ? 'Диагностика pipeline не вернула checks'
        : `Pipeline diagnostics недоступны (HTTP ${diagnostics.status})`,
      { status: diagnostics.status, body: diagnostics.body },
    ));
  }

  const ok = checks.every((item) => item.ok);
  return {
    ok,
    checks,
    serverUrl,
    gpuProfile,
    elapsedMs: Date.now() - startedAt,
  };
}

module.exports = {
  runDesktopDiagnostics,
};
