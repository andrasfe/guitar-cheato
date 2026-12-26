#!/usr/bin/env python3
"""Check a transcription against the lesson audio.

    uv run --with librosa tools/check_song.py songs/SLUG [guess for audio_offset]

Prints the best audio_offset, whether the tuning is right (0 should win clearly),
timing drift, and notes the recording does not support. In fast passages expect
false alarms: neighbouring notes ring into each other.
"""
import json, subprocess, sys
from pathlib import Path
import librosa
import numpy as np

here = Path(sys.argv[1]); song = json.loads((here / "song.json").read_text())
SR, HOP, LOW = 22050, 256, 36
raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(here / "audio.m4a"), "-ac", "1", "-ar", str(SR), "-f", "f32le", "-"], stdout=subprocess.PIPE, check=True).stdout
y = np.frombuffer(raw, np.float32)
C = librosa.amplitude_to_db(np.abs(librosa.cqt(y, sr=SR, hop_length=HOP, fmin=librosa.midi_to_hz(LOW), n_bins=216, bins_per_octave=36)), ref=np.max)
C -= np.median(C, axis=1, keepdims=True); C -= C.mean(0)
C = np.maximum(C, np.maximum(np.roll(C, 1, 0), np.roll(C, -1, 0)))   # forgive +-1/3 semitone
spb, notes = 60 / song["tempo"], [n for n in song["notes"] if not n["muted"]]
at = np.linspace(.15, .8, 6)
beats = np.array([n["beat"] + n["dur"] * at for n in notes])
midi = np.array([song["tuning"][n["string"] - 1] + n["fret"] + (np.interp(n["dur"] * at, *zip(*n["curve"])) if n["curve"] else 0 * at) for n in notes])

def support(offset, shift=0):
    k = ((beats * spb + offset) * SR / HOP).astype(int); ok = (k >= 0) & (k < C.shape[1]); k = np.clip(k, 0, C.shape[1] - 1)
    v = sum(C[np.clip(np.rint((midi + shift + h - LOW) * 3).astype(int), 0, 215), k] for h in (0, 12)) / 2
    return np.nanmean(np.where(ok, v, np.nan), axis=1) if ok.any(1).all() else np.array([np.mean(r[o]) if o.any() else np.nan for r, o in zip(v, ok)])

guess = float(sys.argv[2]) if len(sys.argv) > 2 else song["audioOffset"]
grid = np.arange(guess - 1.5, guess + 1.5, .02); table = np.array([support(o) for o in grid])
best = grid[np.nanmean(table, 1).argmax()]
print(f"audio_offset: {best:.2f}   (song.json has {song['audioOffset']})")
print("tuning shift:", {t: round(float(np.nanmean(support(best, t))), 1) for t in range(-4, 5)})
for a in np.arange(0, song["bars"] * song["beatsPerBar"], 32):
    m = (beats[:, 0] >= a) & (beats[:, 0] < a + 32)
    if m.sum() > 5: print(f"  from bar {int(a // song['beatsPerBar']) + 1:3d}: drift {grid[np.nanmean(table[:, m], 1).argmax()] - best:+.2f} s")
S = np.array([support(best, t) for t in range(-3, 4)]); weak = [i for i in range(len(notes)) if np.nanmax(S[:, i], initial=-99) - S[3, i] > 2]
print(f"{len(notes) - len(weak)} of {len(notes)} notes clearly supported; look again at:")
for i in weak:
    n = notes[i]; print(f"  bar {int(n['beat'] // song['beatsPerBar']) + 1} beat {n['beat'] % song['beatsPerBar'] + 1:.2f}  {n['string']}/{n['fret']}  sounds {int(np.nanargmax(S[:, i])) - 3:+d}")
