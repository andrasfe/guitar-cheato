#!/usr/bin/env python3
"""Prepare a lesson video for transcription. Everything it writes stays out of git.

    uv run --with numpy --with opencv-python-headless tools/import_video.py VIDEO SLUG

Writes  songs/SLUG/audio.m4a       the lesson sound the app plays
        work/SLUG/sheet.jpg        overview, one frame every few seconds
        work/SLUG/page-NN.jpg      each page of on-screen tab, early and late (so the playhead hides nothing)
        work/SLUG/playhead.csv     time, playhead x
"""
import subprocess, sys
from pathlib import Path
import cv2
import numpy as np

video, slug = Path(sys.argv[1]), sys.argv[2]
root = Path(__file__).resolve().parent.parent
work, song = root / "work" / slug, root / "songs" / slug
work.mkdir(parents=True, exist_ok=True); song.mkdir(parents=True, exist_ok=True)
ff = lambda *a: subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-i", str(video), *a])
length = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(video)]))
jobs = [
    ff("-map", "0:a:0", "-vn", "-af", "highpass=f=70,loudnorm=I=-16:TP=-1.5", "-ar", "44100", "-c:a", "aac", "-b:a", "192k", "-map_metadata", "-1", str(song / "audio.m4a")),
    ff("-vf", f"fps=21/{length:.2f},scale=360:-1,tile=7x3", "-frames:v", "1", str(work / "sheet.jpg")),
]
# Decode once at 10 fps; the tab is assumed to be in the top 35% of the picture.
w, h = map(int, subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=p=0", str(video)]).split(b",")[:2])
hh = int(h * 0.35) // 2 * 2
raw = subprocess.Popen(["ffmpeg", "-v", "error", "-i", str(video), "-vf", f"fps=10,crop={w}:{hh}:0:0", "-f", "rawvideo", "-pix_fmt", "bgr24", "-"], stdout=subprocess.PIPE)
frames, xs = [], []
while len(b := raw.stdout.read(w * hh * 3)) == w * hh * 3:
    im = np.frombuffer(b, np.uint8).reshape(hh, w, 3)
    c = im.astype(np.int16)
    orange = ((c[..., 2] - c[..., 0]) > 70) & (c[..., 2] > 120) & (c[..., 1] > 60) & (c[..., 1] < c[..., 2] - 25)
    xs.append(int(orange.sum(0).argmax()))
    frames.append(cv2.imencode(".jpg", im, [cv2.IMWRITE_JPEG_QUALITY, 92])[1])
(work / "playhead.csv").write_text("".join(f"{i / 10:.1f},{x}\n" for i, x in enumerate(xs)))
# The playhead runs left to right, then jumps back when the page turns.
starts = [0]
for i in range(3, len(xs) - 3):
    if np.median(xs[i - 3:i]) - np.median(xs[i:i + 3]) > w * 0.23 and i - starts[-1] > 15: starts.append(i)
for k, (a, b) in enumerate(zip(starts, starts[1:] + [len(xs)])):
    pair = [cv2.imdecode(frames[j], 1) for j in (a + min(12, (b - a) // 4), max(a, b - 6))]
    cv2.imwrite(str(work / f"page-{k:02d}.jpg"), np.vstack(pair))
for j in jobs:
    if j.wait(): sys.exit("ffmpeg failed")
print(f"{length:.0f} s, {len(starts)} tab pages -> {work}")
