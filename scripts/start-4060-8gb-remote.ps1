# Start TrackAI remote worker (RTX 4060 8GB) + reverse tunnel to staging.
# Run on the Windows PC that has the RTX 4060 8GB.

param(
  [string]$RuntimeDir = "C:\Users\cursoruser\projects\trackaislam\windows-runtime\dist",
  [string]$DataDir = "C:\Users\cursoruser\trackai-data-remote",
  [string]$StagingHost = "95.163.213.143",
  [string]$StagingUser = "ubuntu",
  [string]$StagingKey = "$env:USERPROFILE\.ssh\trackai-staging.pem",
  [int]$LocalPort = 8003,
  [int]$RemotePort = 18004
)

$ErrorActionPreference = "Stop"
$py = Join-Path $RuntimeDir "python\python.exe"
$api = Join-Path $RuntimeDir "remote_gpu_api.py"

if (-not (Test-Path $py)) { throw "Python missing: $py" }
if (-not (Test-Path $api)) {
  # Fall back to repo source next to dist.
  $api = Join-Path (Split-Path $RuntimeDir -Parent) "remote_gpu_api.py"
}
if (-not (Test-Path $api)) { throw "remote_gpu_api.py not found" }

New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
$env:TRACKAI_RUNTIME_DIR = $RuntimeDir
$env:TRACKAI_LOCAL_DATA_DIR = $DataDir
$env:TRACKAI_REMOTE_WORKER_PORT = "$LocalPort"

Write-Host "Starting remote GPU API on 127.0.0.1:$LocalPort ..."
Get-Process python -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep 1
Start-Process -FilePath $py -ArgumentList @($api) -WindowStyle Hidden
Start-Sleep 8

$health = Invoke-RestMethod "http://127.0.0.1:$LocalPort/api/health" -TimeoutSec 20
Write-Host ("Health: " + ($health | ConvertTo-Json -Compress))
if (-not $health.ok -and $health.status -ne "healthy") {
  throw "Worker health check failed"
}

if (-not (Test-Path $StagingKey)) {
  Write-Host "WARNING: staging key not found at $StagingKey"
  Write-Host "Worker is local-only. Copy PEM to that path and re-run for tunnel."
  exit 0
}

Write-Host "Opening reverse tunnel $StagingHost:$RemotePort -> 127.0.0.1:$LocalPort"
# Kill previous tunnel if any
Get-CimInstance Win32_Process -Filter "Name='ssh.exe'" |
  Where-Object { $_.CommandLine -match "$RemotePort:127.0.0.1:$LocalPort" } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

Start-Process -FilePath "ssh.exe" -ArgumentList @(
  "-i", $StagingKey,
  "-o", "StrictHostKeyChecking=no",
  "-o", "ServerAliveInterval=30",
  "-o", "ExitOnForwardFailure=yes",
  "-N",
  "-R", "${RemotePort}:127.0.0.1:${LocalPort}",
  "${StagingUser}@${StagingHost}"
) -WindowStyle Hidden

Write-Host "Done. Mode 3 should route to this 4060 8GB via staging:$RemotePort"
