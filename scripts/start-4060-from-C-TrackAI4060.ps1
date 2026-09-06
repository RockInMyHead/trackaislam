# Start TrackAI Mode 3 worker from C:\TrackAI4060 (any Windows user).
param(
  [string]$RuntimeDir = "C:\TrackAI4060\runtime",
  [string]$DataDir = "C:\TrackAI4060\data",
  [string]$StagingHost = "95.163.213.143",
  [string]$StagingUser = "ubuntu",
  [string]$StagingKey = "C:\TrackAI4060\.ssh\trackai-staging.pem",
  [int]$LocalPort = 8003,
  [int]$RemotePort = 18004
)

$ErrorActionPreference = "Stop"
$py = Join-Path $RuntimeDir "python\python.exe"
$api = Join-Path $RuntimeDir "remote_gpu_api.py"

if (-not (Test-Path $py)) { throw "Python missing: $py" }
if (-not (Test-Path $api)) { throw "remote_gpu_api.py missing: $api" }

New-Item -ItemType Directory -Force -Path $DataDir | Out-Null

$workerBat = Join-Path $DataDir "start-worker.bat"
$tunnelBat = Join-Path $DataDir "start-tunnel.bat"

@"
@echo off
set TRACKAI_RUNTIME_DIR=$RuntimeDir
set TRACKAI_LOCAL_DATA_DIR=$DataDir
set TRACKAI_REMOTE_WORKER_PORT=$LocalPort
"$py" "$api"
"@ | Set-Content -Path $workerBat -Encoding ASCII

@"
@echo off
ssh.exe -i "$StagingKey" -o StrictHostKeyChecking=no -o ServerAliveInterval=30 -o ExitOnForwardFailure=yes -N -R ${RemotePort}:127.0.0.1:${LocalPort} ${StagingUser}@${StagingHost}
"@ | Set-Content -Path $tunnelBat -Encoding ASCII

Write-Host "Starting remote GPU API on 127.0.0.1:$LocalPort ..."
Get-Process python -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep 1

cmd.exe /c "start `"TrackAI4060Worker`" /MIN `"$workerBat`""
Start-Sleep 12

$health = Invoke-RestMethod "http://127.0.0.1:$LocalPort/api/health" -TimeoutSec 25 -UseBasicParsing
Write-Host ("Health: " + ($health | ConvertTo-Json -Compress))

if (-not (Test-Path $StagingKey)) {
  Write-Host "WARNING: no staging key at $StagingKey — worker local only"
  exit 0
}

Write-Host "Opening reverse tunnel ${StagingHost}:${RemotePort} -> 127.0.0.1:${LocalPort}"
cmd.exe /c "start `"TrackAI4060Tunnel`" /MIN `"$tunnelBat`""
Start-Sleep 4
Write-Host "Done. Mode 3 ready."
