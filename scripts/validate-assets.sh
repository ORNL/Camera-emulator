#!/usr/bin/env bash
set -Eeuo pipefail

for dependency in ffprobe python3; do
  if ! command -v "$dependency" >/dev/null 2>&1; then
    printf 'error: required command not found: %s\n' "$dependency" >&2
    exit 2
  fi
done

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd -- "${script_dir}/.." && pwd)"

if (($# > 0)); then
  asset_paths=("$@")
else
  asset_paths=(
    "${repository_root}/assets/prepared/RPM_1.mp4"
    "${repository_root}/assets/prepared/RPM_2.mp4"
    "${repository_root}/assets/prepared/RPM_1_low.mp4"
    "${repository_root}/assets/prepared/RPM_2_low.mp4"
  )
fi

python3 - "${asset_paths[@]}" <<'PY'
from __future__ import annotations

from dataclasses import dataclass
import json
import re
import statistics
import subprocess
import sys
from pathlib import Path
from typing import Any


MAX_KEYFRAME_GAP_SECONDS = 1.2
LOW_MAX_KEYFRAME_GAP_SECONDS = 1.0
LOW_MAX_BITRATE_KBPS = 450.0


@dataclass(frozen=True)
class ProfileSpec:
    name: str
    width: int
    height: int
    avg_frame_rate: str
    nominal_fps: int
    min_fps: float
    max_fps: float
    max_keyframe_gap_seconds: float
    expect_audio: bool
    max_bitrate_kbps: float | None


MAIN_PROFILE = ProfileSpec(
    name="main",
    width=640,
    height=480,
    avg_frame_rate="15/1",
    nominal_fps=15,
    min_fps=14.5,
    max_fps=15.5,
    max_keyframe_gap_seconds=MAX_KEYFRAME_GAP_SECONDS,
    expect_audio=True,
    max_bitrate_kbps=None,
)

LOW_PROFILE = ProfileSpec(
    name="low",
    width=480,
    height=360,
    avg_frame_rate="10/1",
    nominal_fps=10,
    min_fps=9.5,
    max_fps=10.5,
    max_keyframe_gap_seconds=LOW_MAX_KEYFRAME_GAP_SECONDS,
    expect_audio=False,
    max_bitrate_kbps=LOW_MAX_BITRATE_KBPS,
)


def profile_for_path(path: Path) -> ProfileSpec:
    if re.search(r"_low(?:\.|$)", path.name):
        return LOW_PROFILE
    return MAIN_PROFILE


def fail(path: Path, message: str) -> None:
    print(f"FAIL {path}: {message}", file=sys.stderr)
    raise ValueError(message)


def run_probe(path: Path, *arguments: str) -> dict[str, Any]:
    completed = subprocess.run(
        ["ffprobe", "-v", "error", *arguments, "-of", "json", str(path)],
        check=False,
        capture_output=True,
        text=True,
    )
    if completed.returncode != 0:
        detail = " ".join(completed.stderr.split())[-500:] or "no diagnostic output"
        fail(path, f"ffprobe exited {completed.returncode}: {detail}")
    try:
        return json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        fail(path, f"ffprobe returned invalid JSON: {exc}")


def timestamp(frame: dict[str, Any]) -> float | None:
    value = frame.get("best_effort_timestamp_time")
    if value is None:
        value = frame.get("pts_time")
    if value is None:
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def validate(path: Path) -> None:
    profile = profile_for_path(path)
    if not path.is_file():
        fail(path, "prepared asset is missing; run scripts/prepare-assets.sh")
    file_size = path.stat().st_size
    if file_size == 0:
        fail(path, "prepared asset is empty")

    metadata = run_probe(
        path,
        "-show_entries",
        (
            "stream=index,codec_type,codec_name,width,height,avg_frame_rate,"
            "r_frame_rate:format=duration,bit_rate"
        ),
    )
    streams = metadata.get("streams")
    if not isinstance(streams, list):
        fail(path, "stream metadata is missing")

    video_streams = [
        stream
        for stream in streams
        if isinstance(stream, dict) and stream.get("codec_type") == "video"
    ]
    if len(video_streams) != 1:
        fail(path, f"expected one video stream; observed {len(video_streams)}")
    video = video_streams[0]
    observed_video = (
        video.get("codec_name"),
        video.get("width"),
        video.get("height"),
        video.get("avg_frame_rate"),
    )
    expected_video = (
        "h264",
        profile.width,
        profile.height,
        profile.avg_frame_rate,
    )
    if observed_video != expected_video:
        fail(
            path,
            f"expected H.264 {profile.width}x{profile.height} at "
            f"{profile.avg_frame_rate} fps; observed "
            f"{observed_video[0]} {observed_video[1]}x{observed_video[2]} "
            f"at {observed_video[3]}",
        )

    audio_streams = [
        stream
        for stream in streams
        if isinstance(stream, dict) and stream.get("codec_type") == "audio"
    ]
    if profile.expect_audio:
        if len(audio_streams) != 1 or audio_streams[0].get("codec_name") != "aac":
            observed_audio = ", ".join(
                str(stream.get("codec_name", "unknown")) for stream in audio_streams
            ) or "none"
            fail(path, f"expected one AAC audio stream; observed {observed_audio}")
    elif audio_streams:
        observed_audio = ", ".join(
            str(stream.get("codec_name", "unknown")) for stream in audio_streams
        )
        fail(
            path,
            f"expected video-only substream with no audio; observed {observed_audio}",
        )

    frame_payload = run_probe(
        path,
        "-select_streams",
        "v:0",
        "-show_frames",
        "-show_entries",
        "frame=key_frame,pict_type,width,height,pts_time,best_effort_timestamp_time",
    )
    frames = frame_payload.get("frames")
    if not isinstance(frames, list):
        fail(path, "frame metadata is missing")
    frames = [frame for frame in frames if isinstance(frame, dict)]
    if len(frames) < 30:
        fail(path, f"expected at least 30 video frames; observed {len(frames)}")
    if any(
        frame.get("width") != profile.width or frame.get("height") != profile.height
        for frame in frames
    ):
        fail(
            path,
            f"decoded frame dimensions are not consistently "
            f"{profile.width}x{profile.height}",
        )

    timestamps = [value for frame in frames if (value := timestamp(frame)) is not None]
    deltas = [
        later - earlier
        for earlier, later in zip(timestamps, timestamps[1:])
        if later > earlier
    ]
    if len(deltas) < 20:
        fail(path, "not enough timestamps to measure the frame rate")
    median_period = statistics.median(deltas)
    observed_fps = 1.0 / median_period
    if not profile.min_fps <= observed_fps <= profile.max_fps:
        fail(
            path,
            f"expected {profile.nominal_fps} fps; measured approximately "
            f"{observed_fps:.3f} fps",
        )

    keyframe_timestamps = [
        value
        for frame in frames
        if str(frame.get("key_frame")) == "1"
        and (value := timestamp(frame)) is not None
    ]
    if len(keyframe_timestamps) < 2:
        fail(path, f"expected multiple keyframes; observed {len(keyframe_timestamps)}")
    keyframe_gaps = [
        later - earlier
        for earlier, later in zip(keyframe_timestamps, keyframe_timestamps[1:])
    ]

    try:
        container_duration = float(metadata["format"]["duration"])
    except (KeyError, TypeError, ValueError):
        fail(path, "container duration is unavailable")
    if container_duration <= 0:
        fail(path, f"container duration must be positive; observed {container_duration}")

    raw_bitrate = metadata["format"].get("bit_rate")
    try:
        bitrate_kbps = float(raw_bitrate) / 1000.0
    except (TypeError, ValueError):
        bitrate_kbps = (file_size * 8.0) / container_duration / 1000.0
    if profile.max_bitrate_kbps is not None and bitrate_kbps > profile.max_bitrate_kbps:
        fail(
            path,
            f"total bitrate is {bitrate_kbps:.1f} kbps "
            f"(limit {profile.max_bitrate_kbps:.1f} kbps)",
        )

    # The next loop starts with the first keyframe. Include that seam in the
    # cadence check because this file is continuously looped with stream copy.
    seam_gap = (
        container_duration - keyframe_timestamps[-1] + keyframe_timestamps[0]
    )
    maximum_gap = max(*keyframe_gaps, seam_gap)
    if maximum_gap > profile.max_keyframe_gap_seconds + 0.001:
        fail(
            path,
            f"maximum keyframe gap is {maximum_gap:.3f}s "
            f"(limit {profile.max_keyframe_gap_seconds:.3f}s, including loop seam)",
        )

    first_frame_time = timestamps[0]
    first_keyframe_time = keyframe_timestamps[0]
    if first_keyframe_time - first_frame_time > 0.100:
        fail(
            path,
            f"first independently decodable frame begins after "
            f"{first_keyframe_time - first_frame_time:.3f}s",
        )

    print(
        f"PASS {path}: [{profile.name}] {profile.width}x{profile.height}, "
        f"{observed_fps:.3f} fps, {bitrate_kbps:.1f} kbps, "
        f"{len(keyframe_timestamps)} keyframes, max gap {maximum_gap:.3f}s"
    )


failures = 0
for argument in sys.argv[1:]:
    try:
        validate(Path(argument))
    except ValueError:
        failures += 1

if failures:
    print(f"asset validation failed: {failures}/{len(sys.argv) - 1} file(s)", file=sys.stderr)
    raise SystemExit(1)

print(f"asset validation passed: {len(sys.argv) - 1} file(s)")
PY
