#!/usr/bin/env python3
"""Generate the fixed media set the playback-startup benchmark measures.

The files are synthetic (testsrc2 + sine), so they are redistributable and
identical on every machine. They live under `.build/` and are never committed.
Existing files are never overwritten: a second run reuses what is already there
and only adds what is missing.

Set `PLOZZ_PLAYBACK_FIXTURES` to the printed directory when running the
benchmark, or let `tools/performance.py` pass it through.

Usage:
    python3 tools/generate-playback-fixtures.py
    python3 tools/generate-playback-fixtures.py --output /path/to/dir
"""
from __future__ import annotations

import argparse
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT = ROOT / ".build/playback-fixtures"

# One short, keyframe-aligned clip is the base for the remux, multi-audio and
# subtitle fixtures. Two seconds between keyframes is the common Blu-ray and
# streaming cadence the engine's segment planner is tuned for.
BASE_SECONDS = 60
BASE_GOP = 48  # 24 fps x 2 s
BASE_VIDEO = [
    "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24",
    "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
]


def run(label: str, command: list[str], timeout: int = 600) -> None:
    lease_fds = runpy.run_path(str(ROOT / "tools/run-bounded.py"))["inherited_lease_fds"]()
    result = subprocess.run(
        [sys.executable, str(ROOT / "tools/run-bounded.py"), str(timeout), label, "--", *command],
        pass_fds=lease_fds,
    )
    if result.returncode:
        raise SystemExit(f"{label} failed with status {result.returncode}")


def base_video(output: Path) -> list[str]:
    return [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-n", *BASE_VIDEO,
        "-t", str(BASE_SECONDS),
        "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
        "-profile:v", "high", "-g", str(BASE_GOP), "-keyint_min", str(BASE_GOP),
        "-sc_threshold", "0", "-b:v", "4000k", "-maxrate", "4000k", "-bufsize", "8000k",
        "-c:a", "aac", "-b:a", "128k", "-ac", "2",
        "-movflags", "+faststart", str(output),
    ]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()
    output = args.output.expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)

    h264_mp4 = output / "h264-1080p-aac.mp4"
    h264_mkv = output / "h264-1080p-aac.mkv"
    hevc_mkv = output / "hevc-1080p-aac.mkv"
    multiaudio_mkv = output / "h264-multiaudio.mkv"
    subtitles_mkv = output / "h264-subtitles.mkv"
    large_mp4 = output / "h264-large.mp4"
    hls = output / "hls"

    if not h264_mp4.exists():
        run("h264 fixture", base_video(h264_mp4))

    if not h264_mkv.exists():
        run("matroska remux", ["ffmpeg", "-hide_banner", "-loglevel", "error", "-n",
                               "-i", str(h264_mp4), "-c", "copy", str(h264_mkv)])

    if not hevc_mkv.exists():
        run("hevc fixture", [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-n", *BASE_VIDEO,
            "-t", "30",
            "-c:v", "libx265", "-preset", "veryfast", "-pix_fmt", "yuv420p",
            "-x265-params", f"log-level=error:keyint={BASE_GOP}:min-keyint={BASE_GOP}:scenecut=0",
            "-b:v", "2000k",
            "-c:a", "aac", "-b:a", "128k", "-ac", "2", str(hevc_mkv),
        ])

    if not multiaudio_mkv.exists():
        run("multi-audio fixture", [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-n",
            "-i", str(h264_mp4),
            "-f", "lavfi", "-i", "sine=frequency=660:sample_rate=48000",
            "-map", "0:v:0", "-map", "0:a:0", "-map", "1:a:0",
            "-t", str(BASE_SECONDS), "-shortest",
            "-c:v", "copy", "-c:a", "aac", "-b:a", "96k", "-ac", "2",
            "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=fra",
            "-disposition:a:0", "default", "-disposition:a:1", "0",
            str(multiaudio_mkv),
        ])

    multiaudio_mp4 = output / "h264-multiaudio.mp4"
    if not multiaudio_mp4.exists():
        run("multi-audio mp4", [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-n",
            "-i", str(multiaudio_mkv), "-map", "0", "-c", "copy",
            "-movflags", "+faststart", str(multiaudio_mp4),
        ])

    subs_source = output / "fixture.ass"
    if not subs_source.exists():
        subs_source.write_text(
            "[Script Info]\nScriptType: v4.00+\nPlayResX: 1920\nPlayResY: 1080\n\n"
            "[V4+ Styles]\n"
            "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, "
            "BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, "
            "BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n"
            "Style: Default,Helvetica,64,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,"
            "0,0,0,0,100,100,0,0,1,3,0,2,64,64,64,1\n\n"
            "[Events]\n"
            "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
            "Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,Startup benchmark cue one\n"
            "Dialogue: 0,0:00:10.00,0:00:14.00,Default,,0,0,0,,Startup benchmark cue two\n",
            encoding="utf-8",
        )
    if not subtitles_mkv.exists():
        run("subtitle fixture", [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-n",
            "-i", str(h264_mp4), "-i", str(subs_source),
            "-map", "0:v:0", "-map", "0:a:0", "-map", "1:0",
            "-c:v", "copy", "-c:a", "copy", "-c:s", "ass",
            "-metadata:s:s:0", "language=eng", str(subtitles_mkv),
        ])

    if not large_mp4.exists():
        run("large fixture", [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-n",
            "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
            "-t", "120",
            "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
            "-profile:v", "high", "-g", str(BASE_GOP), "-b:v", "12000k",
            "-c:a", "aac", "-b:a", "128k", "-ac", "2",
            "-movflags", "+faststart", str(large_mp4),
        ], timeout=900)

    if not (hls / "index.m3u8").exists():
        hls.mkdir(exist_ok=True)
        run("hls fixture", [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-n",
            "-i", str(h264_mp4), "-c", "copy", "-f", "hls",
            "-hls_time", "2", "-hls_playlist_type", "vod",
            "-hls_segment_type", "fmp4",
            "-hls_fmp4_init_filename", "init.mp4",
            "-hls_segment_filename", str(hls / "seg%03d.m4s"),
            "-hls_flags", "independent_segments",
            str(hls / "index.m3u8"),
        ])

    for path in (h264_mp4, h264_mkv, hevc_mkv, multiaudio_mkv, multiaudio_mp4,
                 subtitles_mkv, large_mp4, hls / "index.m3u8"):
        if not path.exists():
            raise SystemExit(f"missing fixture: {path}")
    print(f"Playback fixtures ready: {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
