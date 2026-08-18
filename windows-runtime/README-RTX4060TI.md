# TrackAI Local — RTX 4060 Ti 16 GB

Отдельная Windows-сборка выполняет анализ полностью локально. Она не
переключается на серверную RTX 3090, не запускает LingBot и не отправляет
видео или результаты в admin mirror.

## Требования

- Windows 10/11 x64;
- NVIDIA GeForce RTX 4060 Ti 16 GB;
- NVIDIA Driver 560.76 или новее (560.94 поддерживается);
- вес `r3_long.safetensors` и исходники R3 для подготовки runtime.

## Сборка runtime на Windows

```powershell
powershell -ExecutionPolicy Bypass -File scripts/build-windows-gpu-runtime.ps1 `
  -R3Source C:\src\R3 `
  -R3LongWeight C:\models\r3_long.safetensors
```

## Сборка установщика

```powershell
npm ci
npm run build:desktop:win:4060ti
```

Результат: `release/TrackAI-Local-RTX4060Ti-Setup-<version>.exe`.

После push ветки `agent/rtx4060ti-fully-local` GitHub Actions также
автоматически скачивает проверенные исходники/вес R3 и публикует установщик в
Artifacts запуска `Build full Windows desktop`.

Профиль использует CUDA 12.6, размер входа 336 px, 6 кадров/с и не более 72
keyframes. При отсутствии подходящей видеокарты или runtime приложение
показывает ошибку; сетевого fallback в этой сборке нет.
