"""TrackAI localhost-only Windows R³ worker bundled with Electron."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import uuid
from pathlib import Path

from fastapi import FastAPI, HTTPException, Request

RUNTIME_DIR = Path(os.environ["TRACKAI_RUNTIME_DIR"]).resolve()
DATA_DIR = Path(os.environ["TRACKAI_LOCAL_DATA_DIR"]).resolve()
BACKEND_DIR = RUNTIME_DIR / "backend"
R3_DIR = RUNTIME_DIR / "R3"
WEIGHT = R3_DIR / "ckpt" / "r3_long.safetensors"
WRAPPER = BACKEND_DIR / "r3_worker_wrapper.py"
MANIFEST_PATH = RUNTIME_DIR / "runtime-manifest.json"


def _load_manifest() -> dict:
    if not MANIFEST_PATH.exists():
        return {}
    return json.loads(MANIFEST_PATH.read_text(encoding="utf-8-sig"))


_MANIFEST = _load_manifest()
GPU_PROFILE = str(_MANIFEST.get("gpu_profile") or os.getenv("TRACKAI_GPU_PROFILE", "rtx4060ti-16gb"))
MINIMUM_VRAM_MB = int(os.getenv("TRACKAI_MINIMUM_VRAM_MB", _MANIFEST.get("minimum_vram_mb", 15000)))
MINIMUM_VRAM_BYTES = MINIMUM_VRAM_MB * 1024 * 1024
INFERENCE_SIZE = int(os.getenv("TRACKAI_R3_SIZE", _MANIFEST.get("inference_size", 336)))
TARGET_FPS = int(os.getenv("TRACKAI_R3_TARGET_FPS", _MANIFEST.get("target_fps", 6)))
MAX_KEYFRAMES = int(os.getenv("TRACKAI_R3_MAX_KEYFRAMES", _MANIFEST.get("max_keyframes", 72)))

sys.path.insert(0, str(BACKEND_DIR))
from floorplan_constraints import apply_floorplan_constraints  # noqa: E402
from r3_trajectory import build_r3_trajectory  # noqa: E402

app = FastAPI(title="TrackAI Local Worker", docs_url=None, redoc_url=None)


def _last_complete(stdout: str) -> dict:
    complete = None
    for line in stdout.splitlines():
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        if event.get("event") == "complete":
            complete = event.get("data", {}).get("result") or event.get("result")
    if not isinstance(complete, dict):
        raise RuntimeError("R³ did not emit a complete result")
    return complete


def _gpu_meets_minimum(total_memory_bytes: int, vram_mb: int) -> bool:
    return total_memory_bytes >= MINIMUM_VRAM_BYTES and vram_mb >= MINIMUM_VRAM_MB


@app.get("/health")
def health() -> dict:
    import torch

    gpu = None
    if torch.cuda.is_available():
        properties = torch.cuda.get_device_properties(0)
        vram_mb = round(properties.total_memory / 1024 / 1024)
        gpu = {
            "name": properties.name,
            "vram_mb": vram_mb,
            "compute_capability": f"{properties.major}.{properties.minor}",
        }

    return {
        "ok": bool(
            torch.cuda.is_available()
            and WEIGHT.exists()
            and gpu
            and _gpu_meets_minimum(torch.cuda.get_device_properties(0).total_memory, gpu["vram_mb"])
        ),
        "cuda_available": bool(torch.cuda.is_available()),
        "cuda_runtime": str(torch.version.cuda or ""),
        "gpu_count": int(torch.cuda.device_count()),
        "weight_ready": WEIGHT.exists(),
        "gpu": gpu,
        "profile": GPU_PROFILE,
        "minimum_vram_mb": MINIMUM_VRAM_MB,
        "inference_size": INFERENCE_SIZE,
        "target_fps": TARGET_FPS,
        "max_keyframes": MAX_KEYFRAMES,
    }


@app.post("/process/{video_id}")
async def process(video_id: str, request: Request) -> dict:
    if not WEIGHT.exists():
        raise HTTPException(503, "R³ weights are missing")
    import torch
    if not torch.cuda.is_available():
        raise HTTPException(503, "CUDA GPU is unavailable")
    properties = torch.cuda.get_device_properties(0)
    vram_mb = round(properties.total_memory / 1024 / 1024)
    if not _gpu_meets_minimum(properties.total_memory, vram_mb):
        raise HTTPException(
            503,
            f"{GPU_PROFILE} profile requires at least {MINIMUM_VRAM_MB} MiB VRAM "
            f"(detected {vram_mb} MiB)",
        )

    safe_id = "".join(c for c in video_id if c.isalnum() or c in "-_") or str(uuid.uuid4())
    job_dir = DATA_DIR / "jobs" / safe_id
    job_dir.mkdir(parents=True, exist_ok=True)
    video_path = job_dir / "input.mp4"
    with video_path.open("wb") as output:
        async for chunk in request.stream():
            output.write(chunk)

    env = os.environ.copy()
    env.update({
        "TRACKAI_R3_DIR": str(R3_DIR),
        "TRACKAI_R3_PYTHON": sys.executable,
        "PYTHONPATH": os.pathsep.join([str(BACKEND_DIR), str(RUNTIME_DIR)]),
        "PYTORCH_CUDA_ALLOC_CONF": "expandable_segments:True",
        "R3_USE_RELEASE_PRESET": "false",
        "R3_REL_POSE_METHOD": "greedy",
        "R3_KEYFRAME_NOVELTY_THRESHOLD": "0.985",
        "R3_KEYFRAME_MAX_INTERVAL": "30",
        "R3_LONG_TARGET_FPS": str(TARGET_FPS),
        "R3_KEYFRAME_MAX_KEYFRAMES": str(MAX_KEYFRAMES),
        "R3_SAVE_FULL_DEBUG": "false",
        "R3_INLINE_POINTCLOUD": "false",
        "R3_EXPORT_POSE_GRAPH_EDGES": "false",
        "LINGBOT_FUSION_ENABLED": "false",
        "R3_SCALE_AWARE_MODE": "off",
    })
    command = [
        sys.executable, str(WRAPPER),
        "--video_path", str(video_path),
        "--output_dir", str(job_dir / "r3"),
        "--frame_stride", "5",
        "--max_frames", "0",
        "--ckpt", WEIGHT.name,
        "--size", str(INFERENCE_SIZE),
        "--mode", "long",
    ]
    completed = subprocess.run(
        command,
        cwd=str(BACKEND_DIR),
        env=env,
        capture_output=True,
        text=True,
        timeout=8 * 60 * 60,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    if completed.returncode:
        raise HTTPException(500, (completed.stderr or completed.stdout)[-4000:])

    r3 = _last_complete(completed.stdout)
    bundle = build_r3_trajectory(
        r3.get("camera_poses") or [],
        r3.get("pose_confidence"),
        r3.get("frame_selection"),
        r3.get("run_params"),
    )
    result = {
        "method": "r3_reconstruction_local_cuda",
        "trajectory": bundle["plan_trajectory"],
        "plan_trajectory": bundle["plan_trajectory"],
        "raw_trajectory_3d": bundle["raw_trajectory_3d"],
        "turn_points": bundle["turn_points"],
        "processing_stats": {
            "trajectory_points": len(bundle["plan_trajectory"]),
            "local_cuda": True,
            "gpu_profile": GPU_PROFILE,
            "inference_size": INFERENCE_SIZE,
            "target_fps": TARGET_FPS,
            "max_keyframes": MAX_KEYFRAMES,
            "minimum_vram_mb": MINIMUM_VRAM_MB,
            "r3_total_time_s": r3.get("total_time_s"),
        },
    }
    result = apply_floorplan_constraints(
        result,
        {"floorplan_id": "kerama_marazzi_2025"},
    )
    (job_dir / "analysis.json").write_text(
        json.dumps(result, ensure_ascii=False), encoding="utf-8"
    )
    return {"success": True, "status": "completed", "video_id": safe_id, "data": result}
