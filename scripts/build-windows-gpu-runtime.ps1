param(
  [Parameter(Mandatory=$true)][string]$R3Source,
  [Parameter(Mandatory=$true)][string]$R3LongWeight,
  [string]$Output = "windows-runtime/dist",
  [string]$PythonVersion = "3.11.9"
)
$ErrorActionPreference = "Stop"
$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$outputPath = Join-Path $root $Output
$pythonZip = Join-Path $env:TEMP "python-$PythonVersion-embed-amd64.zip"
$getPip = Join-Path $env:TEMP "get-pip.py"
$vcRedist = Join-Path $env:TEMP "vc_redist.x64.exe"
function Invoke-WebRequestWithRetry {
  param(
    [Parameter(Mandatory = $true)][string]$Uri,
    [Parameter(Mandatory = $true)][string]$OutFile,
    [int]$MaxAttempts = 5
  )
  for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
    try {
      Invoke-WebRequest $Uri -OutFile $OutFile
      return
    } catch {
      if ($attempt -eq $MaxAttempts) { throw }
      Start-Sleep -Seconds (5 * $attempt)
    }
  }
}
if (Test-Path $outputPath) { Remove-Item -Recurse -Force $outputPath }
New-Item -ItemType Directory -Force `
  $outputPath, `
  (Join-Path $outputPath "python"), `
  (Join-Path $outputPath "R3\ckpt"), `
  (Join-Path $outputPath "backend"), `
  (Join-Path $outputPath "prerequisites") | Out-Null
Invoke-WebRequestWithRetry "https://www.python.org/ftp/python/$PythonVersion/python-$PythonVersion-embed-amd64.zip" $pythonZip
Invoke-WebRequestWithRetry "https://aka.ms/vs/17/release/vc_redist.x64.exe" $vcRedist
Copy-Item $vcRedist (Join-Path $outputPath "prerequisites\vc_redist.x64.exe")
Expand-Archive $pythonZip -DestinationPath (Join-Path $outputPath "python")
$pth = Get-ChildItem (Join-Path $outputPath "python") -Filter "python*._pth" | Select-Object -First 1
$pthLines = @(Get-Content $pth.FullName) | ForEach-Object { $_ -replace '^#import site$', 'import site' }
foreach ($extraPath in @('..\backend', '..\R3')) {
  if ($pthLines -notcontains $extraPath) { $pthLines += $extraPath }
}
$pthLines | Set-Content $pth.FullName
Invoke-WebRequestWithRetry "https://bootstrap.pypa.io/get-pip.py" $getPip
$python = Join-Path $outputPath "python\python.exe"
function Invoke-RuntimePython {
  param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Args)
  $previousPreference = $ErrorActionPreference
  $ErrorActionPreference = "Continue"
  try {
    & $python @Args
    if ($LASTEXITCODE -ne 0) {
      throw ("python command failed with exit code {0}: {1}" -f $LASTEXITCODE, ($Args -join ' '))
    }
  } finally {
    $ErrorActionPreference = $previousPreference
  }
}
Invoke-RuntimePython $getPip --no-warn-script-location
Invoke-RuntimePython -m pip install --no-cache-dir torch==2.10.0 torchvision==0.25.0 --index-url https://download.pytorch.org/whl/cu126
Invoke-RuntimePython -m pip install --no-cache-dir xformers==0.0.35 --index-url https://download.pytorch.org/whl/cu126
Invoke-RuntimePython -m pip install --no-cache-dir -r (Join-Path $root "windows-runtime\requirements-windows.txt") --extra-index-url https://download.pytorch.org/whl/cu126
robocopy $R3Source (Join-Path $outputPath "R3") /E /XD .git ckpt outputs __pycache__ | Out-Null
if ($LASTEXITCODE -gt 7) { throw "R3 copy failed: $LASTEXITCODE" }
Copy-Item $R3LongWeight (Join-Path $outputPath "R3\ckpt\r3_long.safetensors")
Copy-Item (Join-Path $root "windows-runtime\worker.py") (Join-Path $outputPath "worker.py")
Copy-Item (Join-Path $root "windows-runtime\remote_gpu_api.py") (Join-Path $outputPath "remote_gpu_api.py")
robocopy (Join-Path $root "backend") (Join-Path $outputPath "backend") /E /XD tests tools __pycache__ gpu_worker_data outputs videos | Out-Null
if ($LASTEXITCODE -gt 7) { throw "Backend copy failed: $LASTEXITCODE" }
$manifest = Get-Content (Join-Path $root "windows-runtime\runtime-manifest.template.json") | ConvertFrom-Json
$manifest.complete = $true
$manifest | Add-Member -NotePropertyName built_at -NotePropertyValue (Get-Date).ToUniversalTime().ToString("o")
$manifest | Add-Member -NotePropertyName weight_sha256 -NotePropertyValue (Get-FileHash (Join-Path $outputPath "R3\ckpt\r3_long.safetensors") -Algorithm SHA256).Hash.ToLower()
$manifest | Add-Member -NotePropertyName bundled_prerequisites -NotePropertyValue @(
  @{
    name = "Microsoft Visual C++ Redistributable x64"
    file = "prerequisites/vc_redist.x64.exe"
    source = "https://aka.ms/vs/17/release/vc_redist.x64.exe"
  }
)
$manifest | Add-Member -NotePropertyName external_prerequisites -NotePropertyValue @(
  @{
    name = "NVIDIA display driver"
    reason = "Required by CUDA. It must match the installed NVIDIA GPU and be installed as a Windows system driver."
    minimum_windows_driver = $manifest.minimum_nvidia_driver_windows
    url = "https://www.nvidia.com/Download/index.aspx"
  }
)
$manifest | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $outputPath "runtime-manifest.json") -Encoding utf8NoBOM
& $python -c "import torch, fastapi, cv2, xformers; assert torch.__version__.startswith('2.10.0'); assert torch.version.cuda; print(torch.__version__, torch.version.cuda, xformers.__version__)"
Write-Host "Windows GPU runtime ready: $outputPath"
