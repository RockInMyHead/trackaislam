$runtime = "C:\Users\cursoruser\projects\trackaislam\windows-runtime\dist"
$data = "C:\Users\cursoruser\trackai-data"
$python = Join-Path $runtime "python\python.exe"
$env:TRACKAI_RUNTIME_DIR = $runtime
$env:TRACKAI_LOCAL_DATA_DIR = $data
New-Item -ItemType Directory -Force -Path $data | Out-Null
Start-Process -FilePath $python -WorkingDirectory $runtime -ArgumentList @(
  "-m", "uvicorn", "worker:app",
  "--app-dir", $runtime,
  "--host", "127.0.0.1",
  "--port", "18765",
  "--no-access-log"
) -WindowStyle Hidden
Start-Sleep -Seconds 12
Invoke-RestMethod "http://127.0.0.1:18765/health" | ConvertTo-Json -Depth 5
