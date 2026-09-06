# TrackAI Local — RTX 4060 8 GB

Windows-сборка для полностью локального анализа на **NVIDIA GeForce RTX 4060 8 GB**.
Без серверного fallback, без LingBot и без admin mirror.

## Требования

- Windows 10/11 x64
- NVIDIA GeForce RTX 4060 8 GB (≥7500 MiB VRAM)
- NVIDIA Driver 560.76 или новее
- вес `r3_long.safetensors` и исходники R3

## Профиль inference (8 GB)

| Параметр | Значение |
|----------|----------|
| CUDA | 12.6 |
| Размер входа | 288 px |
| FPS | 6 |
| Max keyframes | 48 |

## Сборка runtime

```powershell
powershell -ExecutionPolicy Bypass -File scripts/build-windows-gpu-runtime.ps1 `
  -R3Source C:\src\R3 `
  -R3LongWeight C:\models\r3_long.safetensors
```

## Сборка установщика

```powershell
npm ci
npm run build:desktop:win:4060
```

Результат: `release/TrackAI-Local-RTX4060-Setup-<version>.exe`.

## Быстрый тест worker без Electron

```powershell
$env:TRACKAI_RUNTIME_DIR = "C:\Users\cursoruser\projects\trackaislam\windows-runtime\dist"
$env:TRACKAI_LOCAL_DATA_DIR = "C:\Users\cursoruser\trackai-data"
New-Item -ItemType Directory -Force -Path $env:TRACKAI_LOCAL_DATA_DIR | Out-Null
cd $env:TRACKAI_RUNTIME_DIR
..\python\python.exe -m uvicorn worker:app --host 127.0.0.1 --port 18765
```

Проверка: `curl http://127.0.0.1:18765/health`
