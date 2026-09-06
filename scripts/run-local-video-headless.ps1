param(
  [Parameter(Mandatory = $true)][string]$VideoPath,
  [string]$LogDir = "C:\Users\cursoruser\trackai-data\logs"
)

$ErrorActionPreference = "Stop"
$runtime = "C:\Users\cursoruser\projects\trackaislam\windows-runtime\dist"
$python = Join-Path $runtime "python\python.exe"
$script = "C:\Users\cursoruser\projects\trackaislam\scripts\run_local_video.py"
$video = (Resolve-Path $VideoPath).Path
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$logRoot = Join-Path $LogDir "headless-$stamp"
New-Item -ItemType Directory -Force -Path $logRoot | Out-Null
$stdout = Join-Path $logRoot "stdout.log"
$stderr = Join-Path $logRoot "stderr.log"
$meta = Join-Path $logRoot "job.json"

@{
  video = $video
  started_at = (Get-Date).ToUniversalTime().ToString("o")
  pid = $null
  log_dir = $logRoot
} | ConvertTo-Json | Set-Content $meta -Encoding UTF8

$workerScript = Join-Path (Split-Path $PSScriptRoot -Parent) "scripts\start-local-worker.ps1"
try {
  $health = Invoke-RestMethod "http://127.0.0.1:18765/health" -TimeoutSec 3
  if (-not $health.ok) { throw "Worker unhealthy" }
} catch {
  & $workerScript | Out-File (Join-Path $logRoot "worker-start.log") -Encoding UTF8
}

$proc = Start-Process -FilePath $python -ArgumentList @(
  $script, $video
) -WindowStyle Hidden -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr

@{
  video = $video
  started_at = (Get-Date).ToUniversalTime().ToString("o")
  pid = $proc.Id
  log_dir = $logRoot
} | ConvertTo-Json | Set-Content $meta -Encoding UTF8

Write-Output "Headless job started. PID=$($proc.Id) Logs=$logRoot"
