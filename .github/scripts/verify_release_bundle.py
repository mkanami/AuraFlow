#!/usr/bin/env python3
"""Check a packaged AuraFlow.app for Intel and macOS 13 compatibility.

Runs on the published archives, not on a fresh build, so it checks exactly
what users download:

- Info.plist and every Mach-O slice target macOS 13.0, and every executable
  carries both arm64 and x86_64.
- Only the macOS 26 Lock Screen helper links the private Wallpaper
  frameworks, and nothing links a library outside macOS itself.
- The bundled ffmpeg is the LGPL build and, for each requested architecture,
  converts, previews and frame-blends a real video with the arguments the
  app uses on that architecture (constant quality on Apple Silicon, an
  average bitrate on Intel, where ffmpeg rejects -q:v).
"""

from __future__ import annotations

import argparse
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

EXPECTED_ARCHS = {"arm64", "x86_64"}
MINIMUM_MACOS = (13, 0)
PRIVATE_FRAMEWORKS = re.compile(r"/PrivateFrameworks/(?:Wallpaper|WallpaperTypes)\.framework/")
PRIVATE_FRAMEWORK_OWNER = "Contents/MacOS/AuraWallpaperNativeBridge"
SYSTEM_PREFIXES = ("/System/Library/", "/usr/lib/", "@rpath/", "@executable_path/", "@loader_path/")

failures: list[str] = []


def fail(message: str) -> None:
    failures.append(message)
    print(f"FAIL {message}", flush=True)


def output(command: list[str], **kwargs) -> str:
    return subprocess.run(command, check=True, capture_output=True, text=True, **kwargs).stdout


def is_mach_o(path: Path) -> bool:
    return "Mach-O" in output(["/usr/bin/file", "-b", str(path)])


def load_commands(binary: Path, arch: str) -> list[tuple[str, str]]:
    commands: list[tuple[str, str]] = []
    current = None
    for line in output(["/usr/bin/otool", "-arch", arch, "-l", str(binary)]).splitlines():
        line = line.strip()
        if line.startswith("cmd "):
            current = line.split()[1]
        elif line.startswith("name ") and current:
            commands.append((current, line.split()[1]))
            current = None
        elif line.startswith("minos ") and current == "LC_BUILD_VERSION":
            commands.append(("minos", line.split()[1]))
    return commands


def check_binaries(app: Path) -> None:
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info.get("LSMinimumSystemVersion") != "13.0":
        fail(f"LSMinimumSystemVersion is {info.get('LSMinimumSystemVersion')!r}, expected '13.0'")
    binaries = [p for p in sorted(app.rglob("*")) if p.is_file() and not p.is_symlink()
                and p.stat().st_mode & 0o111 and is_mach_o(p)]
    if len(binaries) < 8:
        fail(f"found only {len(binaries)} Mach-O files in the bundle")
    for binary in binaries:
        name = str(binary.relative_to(app))
        archs = set(output(["/usr/bin/lipo", "-archs", str(binary)]).split())
        if archs != EXPECTED_ARCHS:
            fail(f"{name}: architectures {sorted(archs)}, expected arm64 and x86_64")
            continue
        for arch in sorted(archs):
            commands = load_commands(binary, arch)
            versions = [tuple(int(x) for x in v.split(".")[:2]) for kind, v in commands if kind == "minos"]
            if not versions or max(versions) > MINIMUM_MACOS:
                fail(f"{name} [{arch}]: minimum macOS {versions}, expected 13.0")
            for kind, library in commands:
                if kind not in ("LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB"):
                    continue
                if not library.startswith(SYSTEM_PREFIXES):
                    fail(f"{name} [{arch}]: links a library outside macOS: {library}")
                if (kind == "LC_LOAD_DYLIB" and PRIVATE_FRAMEWORKS.search(library)
                        and name != PRIVATE_FRAMEWORK_OWNER):
                    fail(f"{name} [{arch}]: strongly links {library}, which macOS 13 does not have")
        print(f"ok   {name}: arm64 + x86_64, macOS 13.0", flush=True)


def h264_arguments(arch: str, purpose: str) -> list[str]:
    # Mirrors H264EncoderArguments in AuraWallpaperCore.
    base = ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-profile:v", "high"]
    if arch == "arm64":
        return base + ["-q:v", {"preview": "50", "balanced": "70"}.get(purpose, "75")]
    bitrate = {"preview": 3_000_000, "balanced": 16_000_000, "quality": 40_000_000, "blend": 60_000_000}[purpose]
    return base + ["-b:v", str(bitrate), "-maxrate", str(bitrate * 3 // 2), "-bufsize", str(bitrate * 2)]


def probe(ffmpeg: Path, arch: str, path: Path) -> str:
    result = subprocess.run(["/usr/bin/arch", f"-{arch}", str(ffmpeg), "-hide_banner", "-i", str(path)],
                            capture_output=True, text=True)
    return result.stderr


def check_ffmpeg(app: Path, archs: list[str], source: Path) -> None:
    ffmpeg = app / "Contents/Resources/BundledTools/ffmpeg"
    license_text = (app / "Contents/Resources/BundledTools/FFMPEG-LICENSE.txt").read_text(errors="replace")
    if "LESSER GENERAL PUBLIC LICENSE" not in license_text:
        fail("bundled ffmpeg license is not the LGPL")
    config = output([str(ffmpeg), "-hide_banner", "-buildconf"])
    for forbidden in ("--enable-gpl", "--enable-libx264", "--enable-nonfree"):
        if forbidden in config:
            fail(f"bundled ffmpeg was configured with {forbidden}")
    jobs = {
        "quality": ["-map", "0:v:0", "-map", "0:a?", "-c:a", "aac", "-pix_fmt", "yuv420p"],
        "balanced": ["-map", "0:v:0", "-map", "0:a?", "-c:a", "aac", "-pix_fmt", "yuv420p",
                     "-vf", "scale=min(1920\\,iw):min(1080\\,ih):force_original_aspect_ratio=decrease:force_divisible_by=2"],
        "preview": ["-t", "2", "-an", "-pix_fmt", "yuv420p",
                    "-vf", "scale=min(960\\,iw):min(540\\,ih):force_original_aspect_ratio=decrease:force_divisible_by=2"],
        "blend": ["-map", "0:v:0", "-map", "0:a?", "-c:a", "aac",
                  "-vf", "tpad=stop_mode=clone:stop_duration=1,minterpolate=fps=60.0:mi_mode=blend:scd=none",
                  "-t", "2", "-pix_fmt", "yuv420p"],
    }
    with tempfile.TemporaryDirectory(prefix="auraflow-ffmpeg-") as directory:
        for arch in archs:
            for purpose, arguments in jobs.items():
                out = Path(directory) / f"{arch}-{purpose}.mp4"
                command = (["/usr/bin/arch", f"-{arch}", str(ffmpeg), "-y", "-hide_banner", "-loglevel", "error",
                            "-i", str(source)] + arguments + h264_arguments(arch, purpose)
                           + ["-movflags", "+faststart", "-f", "mp4", str(out)])
                result = subprocess.run(command, capture_output=True, text=True, timeout=300)
                info = probe(ffmpeg, arch, out) if out.exists() else ""
                if result.returncode or "Video: h264" not in info:
                    fail(f"ffmpeg [{arch}] {purpose}: exit {result.returncode}: {result.stderr.strip()[:400]}")
                    continue
                if purpose != "preview" and "Audio: aac" not in info:
                    fail(f"ffmpeg [{arch}] {purpose}: the audio track was dropped")
                if purpose == "blend" and "60 fps" not in info:
                    fail(f"ffmpeg [{arch}] blend: output is not 60 fps")
                print(f"ok   ffmpeg [{arch}] {purpose}: H.264 output", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    parser.add_argument("--arch", action="append", choices=sorted(EXPECTED_ARCHS),
                        help="architectures to run the bundled ffmpeg under (default: this Mac's)")
    parser.add_argument("--video", type=Path, required=True, help="a short video with an audio track")
    args = parser.parse_args()
    archs = args.arch or [output(["/usr/bin/uname", "-m"]).strip()]
    check_binaries(args.app)
    check_ffmpeg(args.app, archs, args.video)
    if failures:
        print(f"{len(failures)} check(s) failed", file=sys.stderr)
        raise SystemExit(1)
    print("All release bundle checks passed")


if __name__ == "__main__":
    main()
