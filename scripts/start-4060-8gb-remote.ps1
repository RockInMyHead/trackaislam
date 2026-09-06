# Register + start TrackAI 4060 worker/tunnel via Task Scheduler (survives SSH disconnect).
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
if (-not (Test-Path $api)) {
  $api = Join-Path (Split-Path $RuntimeDir -Parent) "remote_gpu_api.py"
}
if (-not (Test-Path $py)) { throw "Python missing: $py" }
if (-not (Test-Path $api)) { throw "remote_gpu_api.py not found" }
if (-not (Test-Path $StagingKey)) { throw "Staging key missing: $StagingKey" }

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

# Stop previous instances best-effort
Get-Process python -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-Process ssh -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep 1

foreach ($name in @("TrackAI4060Worker", "TrackAI4060Tunnel")) {
  cmd /c "schtasks /Delete /TN $name /F >nul 2>&1" | Out-Null
}

schtasks /Create /TN TrackAI4060Worker /TR "`"$workerBat`"" /SC ONCE /ST 00:00 /F | Out-String | Write-Host
schtasks /Create /TN TrackAI4060Tunnel /TR "`"$tunnelBat`"" /SC ONCE /ST 00:00 /F | Out-String | Write-Host

schtasks /Run /TN TrackAI4060Worker | Out-String | Write-Host
Start-Sleep 12
schtasks /Run /TN TrackAI4060Tunnel | Out-String | Write-Host
Start-Sleep 4

$health = Invoke-RestMethod "http://127.0.0.1:$LocalPort/api/health" -TimeoutSec 20
Write-Host ("Health: " + ($health | ConvertTo-Json -Compress))
Write-Host "Tasks started. Mode 3 via staging:${RemotePort}"
