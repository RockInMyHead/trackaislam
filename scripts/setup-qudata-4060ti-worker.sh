#!/usr/bin/env bash
set -euo pipefail

# TrackAI GPU worker for qudata RTX 4060 Ti (single GPU only).
# Usage (on qudata as root):
#   CUDA_VISIBLE_DEVICES=0 bash setup-qudata-4060ti-worker.sh

export CUDA_VISIBLE_DEVICES="${CUDA_VISIBLE_DEVICES:-0}"
ROOT="/opt/trackai"
REPO="$ROOT/trackaislam"
VENV="$ROOT/venv"
WEIGHT_URL="https://huggingface.co/KevinXu02/R3/resolve/main/r3_long.safetensors?download=true"
EXPECTED_SHA="a5e14c7aa751450f8a9e2e78f1ac5e980060230af6dd0b6af86f1e6dd0859f7e"

echo "==> Installing system packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq python3 python3-pip python3-venv git curl ffmpeg libgl1 libglib2.0-0 >/dev/null

mkdir -p "$ROOT"
if [[ ! -d "$REPO/.git" ]]; then
  echo "==> Cloning trackaislam"
  git clone --depth 1 -b agent/rtx4060ti-fully-local https://github.com/RockInMyHead/trackaislam.git "$REPO"
else
  echo "==> Updating trackaislam"
  git -C "$REPO" fetch --depth 1 origin agent/rtx4060ti-fully-local
  git -C "$REPO" checkout -B agent/rtx4060ti-fully-local origin/agent/rtx4060ti-fully-local
fi

if [[ ! -d "$VENV" ]]; then
  echo "==> Creating Python venv"
  python3 -m venv "$VENV"
fi
# shellcheck disable=SC1091
source "$VENV/bin/activate"

echo "==> Installing Python deps (this may take several minutes)"
pip install -q --upgrade pip wheel
pip install -q torch torchvision --index-url https://download.pytorch.org/whl/cu128
pip install -q -r "$REPO/windows-runtime/requirements-windows.txt"
pip install -q -r "$REPO/backend/requirements-server.txt"

if [[ ! -d "$REPO/R3/.git" ]]; then
  echo "==> Cloning R3"
  git clone --depth 1 https://github.com/KevinXu02/R3.git "$REPO/R3"
fi
mkdir -p "$REPO/R3/ckpt"
if [[ ! -f "$REPO/R3/ckpt/r3_long.safetensors" ]]; then
  echo "==> Downloading R3 weights (~1.4 GB)"
  curl -L --retry 5 --retry-delay 5 "$WEIGHT_URL" -o "$REPO/R3/ckpt/r3_long.safetensors"
fi
ACTUAL_SHA="$(sha256sum "$REPO/R3/ckpt/r3_long.safetensors" | awk '{print $1}')"
if [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
  echo "Weight checksum mismatch: $ACTUAL_SHA" >&2
  exit 1
fi

mkdir -p "$ROOT/gpu_worker_data"

cat > "$ROOT/start-gpu-worker.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
export CUDA_VISIBLE_DEVICES="${CUDA_VISIBLE_DEVICES:-0}"
export TRACKAI_GPU_WORKER_DIR="/opt/trackai/gpu_worker_data"
export TRACKAI_R3_ROOT="/opt/trackai/trackaislam/R3"
export TRACKAI_R3_PYTHON="/opt/trackai/venv/bin/python3"
source /opt/trackai/venv/bin/activate
cd /opt/trackai/trackaislam/backend
exec uvicorn gpu_worker:app --host 0.0.0.0 --port 8003 --log-level info
EOF
chmod +x "$ROOT/start-gpu-worker.sh"

pkill -f "uvicorn gpu_worker:app" 2>/dev/null || true
sleep 1
nohup env CUDA_VISIBLE_DEVICES="$CUDA_VISIBLE_DEVICES" "$ROOT/start-gpu-worker.sh" \
  > "$ROOT/gpu_worker.log" 2>&1 &

for i in $(seq 1 30); do
  if curl -sf http://127.0.0.1:8003/api/health >/dev/null; then
    echo "==> GPU worker healthy on GPU $CUDA_VISIBLE_DEVICES"
    curl -s http://127.0.0.1:8003/api/health
    exit 0
  fi
  sleep 2
done

echo "Worker failed to start. Tail log:" >&2
tail -50 "$ROOT/gpu_worker.log" >&2 || true
exit 1
