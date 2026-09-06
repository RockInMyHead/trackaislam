"""Create a test MP4 from R3 example frames and POST it to the local worker."""
from __future__ import annotations

import json
import sys
import uuid
from pathlib import Path

import cv2
import requests

EXAMPLE_DIR = Path(r"C:\Users\cursoruser\src\R3\examples\indoor")
OUTPUT_DIR = Path(r"C:\Users\cursoruser\trackai-data\tests")
WORKER_URL = "http://127.0.0.1:18765"
FPS = 6


def build_video(output_path: Path) -> Path:
    frames = sorted(EXAMPLE_DIR.glob("*.jpg"))
    if not frames:
        raise SystemExit(f"No frames found in {EXAMPLE_DIR}")

    first = cv2.imread(str(frames[0]))
    if first is None:
        raise SystemExit(f"Failed to read {frames[0]}")
    height, width = first.shape[:2]
    output_path.parent.mkdir(parents=True, exist_ok=True)
    writer = cv2.VideoWriter(
        str(output_path),
        cv2.VideoWriter_fourcc(*"mp4v"),
        FPS,
        (width, height),
    )
    if not writer.isOpened():
        raise SystemExit(f"Failed to open video writer for {output_path}")

    written = 0
    for frame_path in frames:
        image = cv2.imread(str(frame_path))
        if image is None:
            continue
        if image.shape[1] != width or image.shape[0] != height:
            image = cv2.resize(image, (width, height))
        writer.write(image)
        written += 1
    writer.release()
    print(f"Created {output_path} from {written} frames ({width}x{height}, {FPS} fps)")
    return output_path


def process_video(video_path: Path) -> dict:
    video_id = f"test-indoor-{uuid.uuid4().hex[:8]}"
    url = f"{WORKER_URL}/process/{video_id}"
    print(f"POST {url}")
    with video_path.open("rb") as stream:
        response = requests.post(
            url,
            data=stream,
            headers={"Content-Type": "application/octet-stream"},
            timeout=8 * 60 * 60,
        )
    if response.status_code != 200:
        raise SystemExit(f"Worker failed ({response.status_code}): {response.text[-4000:]}")
    return response.json()


def main() -> None:
    health = requests.get(f"{WORKER_URL}/health", timeout=30).json()
    print("Health:", json.dumps(health, indent=2))
    if not health.get("ok"):
        raise SystemExit("Worker health is not OK")

    video_path = build_video(OUTPUT_DIR / "r3-indoor-smoke.mp4")
    result = process_video(video_path)
    data = result.get("data") or {}
    stats = data.get("processing_stats") or {}
    trajectory = data.get("plan_trajectory") or data.get("trajectory") or []
    turns = data.get("turn_points") or []
    print("Success:", result.get("success"))
    print("Video ID:", result.get("video_id"))
    print("GPU profile:", stats.get("gpu_profile"))
    print("Trajectory points:", len(trajectory))
    print("Turn points:", len(turns))
    print("R3 time (s):", stats.get("r3_total_time_s"))
    if trajectory[:3]:
        print("First points:", json.dumps(trajectory[:3], ensure_ascii=False))
    (OUTPUT_DIR / "last_result.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    print(f"Saved full result to {OUTPUT_DIR / 'last_result.json'}")


if __name__ == "__main__":
    main()
