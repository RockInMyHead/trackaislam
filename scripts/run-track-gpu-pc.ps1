$ErrorActionPreference = 'Stop'
$py = 'C:\Users\cursoruser\projects\trackaislam\windows-runtime\dist\python\python.exe'
$runtime = 'C:\Users\cursoruser\projects\trackaislam\windows-runtime\dist'
$data = 'C:\Users\cursoruser\trackai-data'
$err = Join-Path $data 'worker-err.log'
$video = Join-Path $data 'tests\r3-indoor-smoke.mp4'

Get-Process python -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep 2
$env:TRACKAI_RUNTIME_DIR = $runtime
$env:TRACKAI_LOCAL_DATA_DIR = $data
$workerCmd = "set TRACKAI_RUNTIME_DIR=$runtime&& set TRACKAI_LOCAL_DATA_DIR=$data&& `"$py`" -m uvicorn worker:app --app-dir `"$runtime`" --host 127.0.0.1 --port 18765"
Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', $workerCmd) -RedirectStandardError $err -WindowStyle Hidden

for ($i = 0; $i -lt 40; $i++) {
  Start-Sleep 2
  try {
    $health = Invoke-RestMethod 'http://127.0.0.1:18765/health' -TimeoutSec 5
    if ($health.ok) { break }
  } catch {}
}
Write-Host 'HEALTH:' ($health | ConvertTo-Json -Compress)

$id = 'test4060_' + (Get-Date -Format 'yyyyMMddHHmmss')
Write-Host "PROCESS $id"
$sw = [Diagnostics.Stopwatch]::StartNew()
$resp = Invoke-WebRequest -Uri "http://127.0.0.1:18765/process/$id" -Method POST -InFile $video -ContentType 'application/octet-stream' -TimeoutSec 900 -UseBasicParsing
$sw.Stop()
Write-Host "OK HTTP $($resp.StatusCode) elapsed=$([math]::Round($sw.Elapsed.TotalSeconds, 1))s"
$result = $resp.Content | ConvertFrom-Json
Write-Host "status=$($result.status)"
if ($result.data.trajectory) { Write-Host "trajectory_points=$($result.data.trajectory.Count)" }
if ($result.data.plan_trajectory) { Write-Host "plan_trajectory_points=$($result.data.plan_trajectory.Count)" }
if ($result.data.map_trajectory) { Write-Host "map_trajectory_points=$($result.data.map_trajectory.Count)" }
if ($result.error) { Write-Host "error=$($result.error)" }
Write-Host 'WORKER LOG TAIL:'
if (Test-Path $err) { Get-Content $err -Tail 20 }
