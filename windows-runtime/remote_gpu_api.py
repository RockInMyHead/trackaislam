"""Remote GPU API for TrackAI Mode 3 — RTX 4060 8GB Windows host.

Exposes the subset of gpu_worker endpoints used by the VPS backend:
  GET  /api/health
  POST /api/upload-video-stream/{video_id}
  POST /api/r3-process-video-raw/{video_id}
  GET  /api/r3-trajectory/{video_id}
  POST /api/r3-reset-output/{video_id}

Uses the same R³ pipeline as the local Electron worker (worker.py).
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import uuid
from pathlib import Path
from typing import Any, Optional

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse

RUNTIME_DIR = Path(os.environ["TRACKAI_RUNTIME_DIR"]).resolve()
DATA_DIR = Path(os.environ.get("TRACKAI_LOCAL_DATA_DIR") or (RUNTIME_DIR / "remote-data")).resolve()
BACKEND_DIR = RUNTIME_DIR / "backend"
R3_DIR = RUNTIME_DIR / "R3"
WEIGHT = R3_DIR / "ckpt" / "r3_long.safetensors"
WRAPPER = BACKEND_DIR / "r3_worker_wrapper.py"
MANIFEST_PATH = RUNTIME_DIR / "runtime-manifest.json"
UPLOAD_DIR = DATA_DIR / "uploaded"
JOBS_DIR = DATA_DIR / "jobs"
RESULTS: dict[str, dict] = {}

UPLOAD_DIR.mkdir(parents=True, exist_ok=True)
JOBS_DIR.mkdir(parents=True, exist_ok=True)


def _load_manifest() -> dict:
    if not MANIFEST_PATH.exists():
        return {}
    return json.loads(MANIFEST_PATH.read_text(encoding="utf-8-sig"))


_MANIFEST = _load_manifest()
GPU_PROFILE = str(_MANIFEST.get("gpu_profile") or "rtx4060-8gb")
MINIMUM_VRAM_MB = int(os.getenv("TRACKAI_MINIMUM_VRAM_MB", _MANIFEST.get("minimum_vram_mb", 7500)))
MINIMUM_VRAM_BYTES = MINIMUM_VRAM_MB * 1024 * 1024
INFERENCE_SIZE = int(os.getenv("TRACKAI_R3_SIZE", _MANIFEST.get("inference_size", 288)))
TARGET_FPS = int(os.getenv("TRACKAI_R3_TARGET_FPS", _MANIFEST.get("target_fps", 6)))
MAX_KEYFRAMES = int(os.getenv("TRACKAI_R3_MAX_KEYFRAMES", _MANIFEST.get("max_keyframes", 48)))

sys.path.insert(0, str(BACKEND_DIR))
from floorplan_constraints import apply_floorplan_constraints  # noqa: E402
from r3_trajectory import build_r3_trajectory  # noqa: E402

app = FastAPI(title="TrackAI Remote 4060 8GB Worker", docs_url=None, redoc_url=None)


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


def _gpu_ok() -> tuple[bool, Optional[dict]]:
    import torch

    if not torch.cuda.is_available():
        return False, None
    properties = torch.cuda.get_device_properties(0)
    vram_mb = round(properties.total_memory / 1024 / 1024)
    gpu = {
        "name": properties.name,
        "vram_mb": vram_mb,
        "compute_capability": f"{properties.major}.{properties.minor}",
    }
    ok = properties.total_memory >= MINIMUM_VRAM_BYTES and vram_mb >= MINIMUM_VRAM_MB
    return ok, gpu


def _run_r3(video_id: str, video_path: Path) -> dict:
    if not WEIGHT.exists():
        raise HTTPException(503, "R³ weights are missing")
    ok, gpu = _gpu_ok()
    if not ok:
        raise HTTPException(503, "CUDA GPU unavailable or VRAM below minimum")

    safe_id = "".join(c for c in video_id if c.isalnum() or c in "-_") or str(uuid.uuid4())
    job_dir = JOBS_DIR / safe_id
    if job_dir.exists():
        shutil.rmtree(job_dir, ignore_errors=True)
    job_dir.mkdir(parents=True, exist_ok=True)
    local_video = job_dir / "input.mp4"
    if video_path.resolve() != local_video.resolve():
        shutil.copy2(video_path, local_video)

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
        "--video_path", str(local_video),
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
        "method": "r3_reconstruction_remote_4060_8gb",
        "trajectory": bundle["plan_trajectory"],
        "plan_trajectory": bundle["plan_trajectory"],
        "raw_trajectory_3d": bundle["raw_trajectory_3d"],
        "turn_points": bundle["turn_points"],
        "processing_stats": {
            "trajectory_points": len(bundle["plan_trajectory"]),
            "remote_4060_8gb": True,
            "gpu_profile": GPU_PROFILE,
            "gpu": gpu,
            "inference_size": INFERENCE_SIZE,
            "target_fps": TARGET_FPS,
            "max_keyframes": MAX_KEYFRAMES,
            "r3_total_time_s": r3.get("total_time_s"),
        },
    }
    result = apply_floorplan_constraints(
        result,
        {"floorplan_id": "kerama_marazzi_2025"},
    )
    (job_dir / "analysis.json").write_text(json.dumps(result, ensure_ascii=False), encoding="utf-8")
    RESULTS[safe_id] = result
    return result


@app.get("/api/health")
@app.get("/health")
def health() -> dict:
    ok, gpu = _gpu_ok()
    return {
        "status": "healthy" if ok and WEIGHT.exists() else "degraded",
        "service": "TrackAI GPU Worker",
        "ok": bool(ok and WEIGHT.exists()),
        "cuda_available": bool(gpu),
        "weight_ready": WEIGHT.exists(),
        "gpu": gpu,
        "profile": GPU_PROFILE,
        "minimum_vram_mb": MINIMUM_VRAM_MB,
    }


@app.post("/api/upload-video-stream/{video_id}")
async def upload_video_stream(video_id: str, request: Request, original_filename: str = "video.mp4"):
    ext = Path(original_filename).suffix or ".mp4"
    dest = UPLOAD_DIR / f"{video_id}{ext}"
    total = 0
    with dest.open("wb") as output:
        async for chunk in request.stream():
            if chunk:
                output.write(chunk)
                total += len(chunk)
    return {"success": True, "file_size": total, "path": str(dest)}


@app.post("/api/r3-process-video-raw/{video_id}")
async def r3_process_video_raw(
    video_id: str,
    request: Request,
    original_filename: str = "video.mp4",
    use_uploaded: bool = False,
):
    ext = Path(original_filename).suffix or ".mp4"
    if use_uploaded:
        uploaded = UPLOAD_DIR / f"{video_id}{ext}"
        if not uploaded.exists():
            # Prefer any uploaded extension for this video_id.
            matches = list(UPLOAD_DIR.glob(f"{video_id}.*"))
            if not matches:
                raise HTTPException(404, f"Uploaded video {video_id} not found on GPU worker")
            uploaded = matches[0]
        async for _ in request.stream():
            pass
        video_path = uploaded
    else:
        video_path = UPLOAD_DIR / f"{video_id}{ext}"
        with video_path.open("wb") as output:
            async for chunk in request.stream():
                if chunk:
                    output.write(chunk)
        if video_path.stat().st_size == 0:
            raise HTTPException(400, "Empty video body")

    result = _run_r3(video_id, video_path)
    return {
        "success": True,
        "status": "completed",
        "video_id": video_id,
        "data": result,
        "result": result,
    }


@app.get("/api/r3-trajectory/{video_id}")
def r3_trajectory(video_id: str):
    if video_id in RESULTS:
        data = RESULTS[video_id]
        return {"success": True, "video_id": video_id, "data": data, **data}
    analysis = JOBS_DIR / video_id / "analysis.json"
    if analysis.exists():
        data = json.loads(analysis.read_text(encoding="utf-8"))
        RESULTS[video_id] = data
        return {"success": True, "video_id": video_id, "data": data, **data}
    raise HTTPException(404, f"Trajectory for {video_id} not found")


@app.post("/api/r3-reset-output/{video_id}")
def r3_reset_output(video_id: str):
    RESULTS.pop(video_id, None)
    job_dir = JOBS_DIR / video_id
    if job_dir.exists():
        shutil.rmtree(job_dir, ignore_errors=True)
    for path in UPLOAD_DIR.glob(f"{video_id}.*"):
        path.unlink(missing_ok=True)
    return {"success": True, "video_id": video_id}


if __name__ == "__main__":
    import uvicorn

    port = int(os.getenv("TRACKAI_REMOTE_WORKER_PORT", "8003"))
    uvicorn.run(app, host="127.0.0.1", port=port)
