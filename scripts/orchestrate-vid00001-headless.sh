#!/usr/bin/env bash
set -euo pipefail

# Headless VID00001 (3.3 GiB) pipeline: server -> GPU PC -> hidden R3 worker.
# Nothing opens on the GPU PC monitor (Hidden windows + CREATE_NO_WINDOW in worker).

GPU_HOST="${GPU_HOST:-gpu-pc}"
SERVER="root@159.194.202.216"
SERVER_VIDEO="/root/trackai/backend/videos/5efafa90-6275-4c1c-9fff-85c37326a275_VID00001.AVI"
GPU_VIDEO='C:/Users/cursoruser/trackai-data/tests/VID00001_3gb.AVI'
LOG_TAG="vid00001-headless"
REPO="$(cd "$(dirname "$0")/.." && pwd)"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

wait_for_gpu() {
  local attempt=0
  while true; do
    attempt=$((attempt + 1))
    if ssh -o ConnectTimeout=8 -o BatchMode=yes "$GPU_HOST" "echo UP" >/dev/null 2>&1; then
      log "GPU PC reachable (attempt $attempt)"
      return 0
    fi
    log "GPU PC offline, retry in 30s (attempt $attempt)"
    sleep 30
  done
}

download_to_gpu() {
  log "Transferring 3.3 GiB VID00001 server -> GPU PC (no UI on GPU PC)"
  ssh "$GPU_HOST" "powershell -NoProfile -Command \"New-Item -ItemType Directory -Force -Path 'C:\\Users\\cursoruser\\trackai-data\\tests' | Out-Null\""
  local existing
  existing="$(ssh "$GPU_HOST" "powershell -NoProfile -Command \"if (Test-Path 'C:\\Users\\cursoruser\\trackai-data\\tests\\VID00001_3gb.AVI') { (Get-Item 'C:\\Users\\cursoruser\\trackai-data\\tests\\VID00001_3gb.AVI').Length } else { 0 }\"")"
  if [[ "${existing:-0}" -gt 3000000000 ]]; then
    log "Video already present on GPU PC ($((${existing}/1024/1024)) MiB), skipping download"
    return 0
  fi

  local scp_cmd=(scp -o StrictHostKeyChecking=no -3 "$SERVER:$SERVER_VIDEO" "$GPU_HOST:$GPU_VIDEO")
  if [[ -n "${SERVER_SSH_PASS:-}" ]] && command -v sshpass >/dev/null; then
    SSHPASS="$SERVER_SSH_PASS" sshpass -e "${scp_cmd[@]}"
  else
    "${scp_cmd[@]}"
  fi
  log "Download complete"
}

sync_runtime() {
  log "Syncing headless runtime files"
  scp "$REPO/windows-runtime/worker.py" "$GPU_HOST:C:/Users/cursoruser/projects/trackaislam/windows-runtime/dist/worker.py"
  scp "$REPO/scripts/run-local-video-headless.ps1" "$GPU_HOST:C:/Users/cursoruser/projects/trackaislam/scripts/run-local-video-headless.ps1"
  scp "$REPO/scripts/run_local_video.py" "$GPU_HOST:C:/Users/cursoruser/projects/trackaislam/scripts/run_local_video.py"
}

start_headless_job() {
  log "Starting hidden worker + video job on GPU PC"
  ssh "$GPU_HOST" "powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File C:\\Users\\cursoruser\\projects\\trackaislam\\scripts\\run-local-video-headless.ps1 -VideoPath C:\\Users\\cursoruser\\trackai-data\\tests\\VID00001_3gb.AVI" \
    | tee "/tmp/${LOG_TAG}-start.log"
}

main() {
  log "Waiting for GPU PC..."
  wait_for_gpu
  sync_runtime
  download_to_gpu
  start_headless_job
  log "Headless job launched. Monitor: ssh $GPU_HOST \"dir C:\\Users\\cursoruser\\trackai-data\\logs\""
}

main "$@"
