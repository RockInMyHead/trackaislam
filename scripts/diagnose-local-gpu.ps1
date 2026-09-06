param(
  [string]$AppName = "TrackAI Local RTX 4060 Ti"
)

$ErrorActionPreference = "Continue"
Write-Host "=== TrackAI Local GPU diagnostic ===" -ForegroundColor Cyan

$roots = @(
  (Join-Path ${env:ProgramFiles} "$AppName\resources\local-gpu"),
  (Join-Path ${env:ProgramFiles(x86)} "$AppName\resources\local-gpu"),
  (Join-Path $env:LOCALAPPDATA "Programs\$AppName\resources\local-gpu")
)

$runtimeRoot = $roots | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $runtimeRoot) {
  Write-Host "FAIL: local-gpu runtime folder not found." -ForegroundColor Red
  Write-Host "Checked:"
  $roots | ForEach-Object { Write-Host "  $_" }
  Write-Host ""
  Write-Host "Fix: reinstall as Administrator, free >= 12 GiB on system drive, temporarily disable antivirus during install."
  exit 1
}

Write-Host "Runtime root: $runtimeRoot" -ForegroundColor Green
$checks = @(
  "runtime-manifest.json",
  "python\python.exe",
  "worker.py",
  "R3\ckpt\r3_long.safetensors",
  "backend\r3_worker_wrapper.py"
)
foreach ($rel in $checks) {
  $path = Join-Path $runtimeRoot $rel
  if (Test-Path $path) {
    $size = (Get-Item $path).Length
    Write-Host "OK  $rel ($size bytes)"
  } else {
    Write-Host "MISSING  $rel" -ForegroundColor Red
  }
}

try {
  $manifest = Get-Content (Join-Path $runtimeRoot "runtime-manifest.json") -Raw -Encoding UTF8 | ConvertFrom-Json
  Write-Host ""
  Write-Host "Manifest profile: $($manifest.gpu_profile)"
  Write-Host "Manifest complete: $($manifest.complete)"
  Write-Host "Minimum VRAM MiB: $($manifest.minimum_vram_mb)"
  Write-Host "GPU name pattern: $($manifest.gpu_name_pattern)"
} catch {
  Write-Host "FAIL: cannot read runtime-manifest.json" -ForegroundColor Red
}

Write-Host ""
Write-Host "GPU detection:"
try {
  nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader
} catch {
  Write-Host "FAIL: nvidia-smi not available" -ForegroundColor Red
}

Write-Host ""
Write-Host "Done."
