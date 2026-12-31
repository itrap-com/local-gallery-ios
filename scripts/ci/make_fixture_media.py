#!/usr/bin/env python3
"""Write synthetic media for the iOS evidence workflow: made-up pictures, never real media.

    python3 scripts/ci/make_fixture_media.py <out-dir> <count>

Writes <count> PNGs built with zlib alone. Each has a few boxes of its own, so that no two look the
same, as in a real library. The sizes cycle through common photo shapes, and the files carry no
metadata chunk at all (no EXIF, text or timestamp), so nothing about a person, place or device is in
them. Boxes and sizes follow the file number, so every run writes the same files.

Unless <count> is 0, it adds a few pictures that were saved more than once, for Clean Duplicates:
drawn ones with an identical and a smaller copy, and a solid color with an identical one. For Similar
Photos it adds one drawn picture edited twice: mirrored, and cropped to its middle. Their names come
first, so they are there even when seeding stops early.

Videos need ffmpeg. When it is on PATH, one MP4 per hundred pictures (at least one, at most 50) is
written with its metadata stripped: six seconds of three colors that turn, and a quiet tone. Otherwise
videos are skipped. The last line printed says which, for the CI job summary.
"""
import colorsys
import math
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from datetime import datetime, timedelta, timezone
from pathlib import Path

# Landscape and portrait 4:3, square, 16:9 both ways and a 3:1 panorama, each at three scales.
SHAPES = [(400, 300), (300, 400), (320, 320), (448, 252), (252, 448), (600, 200)]
SCALES = [1.0, 0.75, 1.5]
GOLDEN = 0.6180339887498949
VIDEO_CODECS = ["libx264", "h264_videotoolbox", "mpeg4"]


def color(n):
    """A distinct, mid-saturation color for item n."""
    hue = n * GOLDEN % 1.0
    saturation = 0.45 + 0.4 * (n * 7 % 10) / 9
    value = 0.55 + 0.4 * (n * 3 % 10) / 9
    return tuple(round(c * 255) for c in colorsys.hsv_to_rgb(hue, saturation, value))


def size(n):
    """Width and height for item n, both even so the same sizes suit yuv420p video."""
    width, height = SHAPES[n % len(SHAPES)]
    scale = SCALES[n // len(SHAPES) % len(SCALES)]
    return int(width * scale) // 2 * 2, int(height * scale) // 2 * 2


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def png(width, rows):
    """A truecolor PNG made of rows of RGB bytes: IHDR, IDAT and IEND, nothing else."""
    header = struct.pack(">IIBBBBB", width, len(rows), 8, 2, 0, 0, 0)  # 8-bit RGB, no interlace
    pixels = zlib.compress(b"".join(b"\x00" + row for row in rows), 6)  # filter type 0 in every row
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", pixels) + chunk(b"IEND", b"")


def solid(width, height, rgb):
    return [bytes(rgb) * width] * height


def patterned(n, width, height):
    """A few boxes in colors of their own. Quick to make, because most rows are the same as the one above."""
    pick = random.Random(n)
    boxes = []
    for _ in range(6):
        half_width, half_height = pick.uniform(0.1, 0.3) * width, pick.uniform(0.1, 0.3) * height
        x, y = pick.uniform(0, width), pick.uniform(0, height)
        left, right = max(0, int(x - half_width)), min(width, int(x + half_width))
        boxes.append((left, right, int(y - half_height), int(y + half_height), color(pick.randrange(100_000))))
    made = {}
    rows = []
    for y in range(height):
        shown = tuple(i for i, box in enumerate(boxes) if box[2] <= y < box[3])
        if shown not in made:
            row = bytearray(bytes(color(n)) * width)
            for left, right, _, _, rgb in (boxes[i] for i in shown):
                row[3 * left:3 * right] = bytes(rgb) * (right - left)
            made[shown] = bytes(row)
        rows.append(made[shown])
    return rows


def drawing(seed, width, height):
    """Boxes and ellipses before a sky: enough to tell a copy of it from any other picture."""
    pick = random.Random(seed)
    top, bottom = color(pick.randrange(1000)), color(pick.randrange(1000))
    shapes = [
        (pick.uniform(0, width), pick.uniform(0, height), pick.uniform(0.03, 0.2) * width, pick.uniform(0.03, 0.2) * height,
         bytes(pick.randrange(256) for _ in range(3)), pick.random() < 0.5)
        for _ in range(40)
    ]
    rows = []
    for y in range(height):
        down = y / (height - 1)
        row = bytearray(bytes(round(a + (b - a) * down) for a, b in zip(top, bottom)) * width)
        for x, middle, half_width, half_height, rgb, is_round in shapes:
            away = abs(y - middle) / half_height
            if away < 1:
                reach = half_width * (math.sqrt(1 - away * away) if is_round else 1)
                first, end = max(0, int(x - reach)), min(width, int(x + reach))
                if first < end:
                    row[3 * first:3 * end] = rgb * (end - first)
        rows.append(bytes(row))
    return rows


def halved(rows):
    """The same picture at half the width and height: every pixel is the average of four."""
    return [
        bytes((upper[i] + upper[i + 3] + lower[i] + lower[i + 3]) // 4
              for x in range(0, len(upper), 6) for i in range(x, x + 3))
        for upper, lower in zip(rows[::2], rows[1::2])
    ]


def mirrored(rows):
    """The same picture flipped left to right."""
    return [b"".join(row[i:i + 3] for i in range(len(row) - 3, -1, -3)) for row in rows]


def cropped(rows, keep):
    """The middle of a picture: `keep` of its width and height."""
    height, width = len(rows), len(rows[0]) // 3
    left, top = round(width * (1 - keep) / 2), round(height * (1 - keep) / 2)
    right, bottom = width - left, height - top
    return [row[3 * left:3 * right] for row in rows[top:bottom]]


def write_copies(out):
    """Pictures that were saved more than once, and one that was edited. Returns how many files that makes."""
    width, height = 1200, 900
    landscape, portrait = drawing(1, width, height), drawing(2, height, width)
    plain = png(400, solid(400, 400, (94, 129, 172)))
    edited = drawing(3, width, height)
    middle = cropped(edited, 0.8)
    files = {
        "copies-1-original": png(width, landscape),
        "copies-1-saved-again": png(width, landscape),
        "copies-1-smaller": png(width // 2, halved(landscape)),
        "copies-2-original": png(height, portrait),
        "copies-2-smaller": png(height // 2, halved(portrait)),
        "copies-3-plain": plain,
        "copies-3-plain-saved-again": plain,
        "edits-4-original": png(width, edited),
        "edits-4-mirrored": png(width, mirrored(edited)),
        "edits-4-cropped": png(len(middle[0]) // 3, middle),
    }
    for name, data in files.items():
        (out / f"{name}.png").write_bytes(data)
    return len(files)


def write_videos(out, count, ffmpeg):
    """Return (videos written, codec). Tries each available codec until one encodes every video."""
    listing = subprocess.run([ffmpeg, "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
    for codec in (c for c in VIDEO_CODECS if f" {c} " in listing):
        written = 0
        for n in range(1, count + 1):
            width, height = (320, 240) if n % 2 else (240, 320)
            colors = ":".join("c%d=0x%02x%02x%02x" % (k, *color(100_000 + 3 * n + k)) for k in range(3))
            picture = f"gradients=s={width}x{height}:r=30:d=6:n=3:{colors}:seed={n}:speed=0.02"
            result = subprocess.run(
                [ffmpeg, "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", picture,
                 "-f", "lavfi", "-i", f"sine=frequency={200 + 10 * n}:duration=6", "-af", "volume=0.05",
                 "-c:v", codec, "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "32k",
                 "-map_metadata", "-1", "-fflags", "+bitexact",
                 "-movflags", "+faststart", str(out / f"fixture-video-{n:03d}.mp4")],
                capture_output=True,
            )
            if result.returncode != 0:
                break
            written += 1
        if written == count:
            return written, codec
        for partial in out.glob("fixture-video-*.mp4"):
            partial.unlink()
    return 0, None


def write_video_copies(out, ffmpeg, codec):
    """A copy of the first video compressed again in its own size, and a smaller one. Returns how many.

    Their names sort after the first video's ("~" comes after "."), because the library is filled in name
    order and dates each file as it arrives. Copies dated before their original would be the ones kept."""
    first = out / "fixture-video-001.mp4"
    made = 0
    for name, scale in (("again", "iw:ih"), ("smaller", "iw/2:ih/2")):
        result = subprocess.run(
            [ffmpeg, "-hide_banner", "-loglevel", "error", "-y", "-i", str(first), "-vf", f"scale={scale}",
             "-c:v", codec, "-q:v", "9", "-pix_fmt", "yuv420p", "-c:a", "copy",
             "-map_metadata", "-1", "-fflags", "+bitexact", str(out / f"fixture-video-001~{name}.mp4")],
            capture_output=True,
        )
        made += result.returncode == 0
    return made


def first_video_facts(out):
    """The size and recorded creation time of the first video and of each copy of it, for the job summary.
    Clean Duplicates keeps the earliest of same-size copies, and of those taken in the same minute the
    largest file, so these show which copy should stay. The time is the one in the file's movie header,
    in UTC, or "none" when the file doesn't carry one.
    """
    facts = []
    for path in sorted(out.glob("fixture-video-001*.mp4")):
        data = path.read_bytes()
        found = data.find(b"mvhd")
        stamp = "none"
        if found >= 0 and len(data) >= found + 16:
            seconds = (struct.unpack(">Q", data[found + 8:found + 16])[0] if data[found + 4] == 1
                       else struct.unpack(">I", data[found + 8:found + 12])[0])
            if seconds:
                stamp = (datetime(1904, 1, 1, tzinfo=timezone.utc) + timedelta(seconds=seconds)).strftime("%H:%M:%S")
        facts.append(f"{path.name} {len(data)} bytes, made {stamp}")
    return "; ".join(facts)


def main(argv):
    if len(argv) != 3 or not argv[2].isdigit():
        print("usage: make_fixture_media.py <out-dir> <count>", file=sys.stderr)
        return 2
    out, count = Path(argv[1]), int(argv[2])
    out.mkdir(parents=True, exist_ok=True)
    digits = max(5, len(str(count)))
    for n in range(1, count + 1):
        width, height = size(n)
        (out / f"fixture-{n:0{digits}d}.png").write_bytes(png(width, patterned(n, width, height)))
    copies = write_copies(out) if count else 0

    wanted = min(50, max(1, count // 100)) if count else 0
    ffmpeg = shutil.which("ffmpeg")
    swift = Path(__file__).with_name("make_fixture_videos.swift")
    if not wanted:
        videos = "videos: none (no pictures requested)"
    elif not ffmpeg and sys.platform == "darwin" and shutil.which("xcrun"):
        # The macOS runner has no ffmpeg; AVFoundation writes the videos and the two copies instead. The writer
        # is compiled with optimization, because it draws every pixel of every frame.
        with tempfile.TemporaryDirectory() as build:
            writer = Path(build) / "writer"
            result = subprocess.run(["xcrun", "swiftc", "-O", "-o", str(writer), str(swift)], capture_output=True, text=True)
            if result.returncode == 0:
                result = subprocess.run([str(writer), str(out), str(wanted)], capture_output=True, text=True)
        made = result.stdout.strip().splitlines()[-1] if result.stdout.strip() else "0"
        if result.returncode != 0 or result.stderr.strip():
            print(result.stderr.strip()[-2000:], file=sys.stderr)
        videos = f"videos: {made} MP4 (AVFoundation H.264, including 2 copies of the first)"
    elif not ffmpeg:
        videos = "videos: skipped, ffmpeg is not installed on this runner"
    else:
        written, codec = write_videos(out, wanted, ffmpeg)
        copied = write_video_copies(out, ffmpeg, codec) if written else 0
        videos = (f"videos: {written} MP4 ({codec}) and {copied} copies of the first" if written
                  else "videos: skipped, ffmpeg could not encode H.264 or MPEG-4")
    print(f"- Fixture media: {count} PNGs and {copies} files of 3 pictures saved more than once and 1 edited twice; {videos}")
    facts = first_video_facts(out)
    if facts:
        print(f"- First video and its copies: {facts}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
