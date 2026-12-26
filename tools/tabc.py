#!/usr/bin/env python3
"""Compile a hand-readable .tab file into the song.json the app loads.

    python3 tools/tabc.py songs/<slug>/solo.tab

Every bar must add up to the time signature, every riff boundary must fall on
a note start, and the riffs must cover the solo without gaps.

Bar syntax:   "<bar>: <event> | <event> | ..."
Event:        "<duration> <what>"
  duration    w h q e s t  + "." dotted, + "3" triplet   (g = grace note)
  what        string/fret[mods], joined with "+" for double stops
              "~[mods]" ties the previous note,  "-" is a rest,  fret X is a mute
  mods        bN bend up N semitones   pbN pre-bend   r release   v vibrato
              h hammer-on  p pull-off  sl slide from previous  si slide in
              so slide out  st staccato
"""
import json, re, sys
from fractions import Fraction as F
from pathlib import Path

BASE = {"w": F(4), "h": F(2), "q": F(1), "e": F(1, 2), "s": F(1, 4), "t": F(1, 8)}
NUM = {"w": 1, "h": 2, "q": 4, "e": 8, "s": 16, "t": 32}
MOD = re.compile(r"pb[\d.]+|b[\d.]+|sl|si|so|st|[rvhp]")
NOTES = {"C": 0, "Db": 1, "C#": 1, "D": 2, "Eb": 3, "D#": 3, "E": 4, "F": 5, "Gb": 6,
         "F#": 6, "G": 7, "Ab": 8, "G#": 8, "A": 9, "Bb": 10, "A#": 10, "B": 11}
STD = [64, 59, 55, 50, 45, 40]


class TabError(Exception):
    pass


def mods(text, where):
    out = MOD.findall(text)
    if "".join(out) != text:
        raise TabError(f"{where}: cannot read modifiers '{text}'")
    return out


def apply(note, ms, start, dur):
    """Extend the note's pitch curve ([beat offset, semitones]) over one tied segment."""
    o = start - note["_b"]
    level = note["curve"][-1][1] if note["curve"] else 0.0
    ramp = min(dur * F(3, 5), F(1, 2))
    # measured on the lesson audio: an eighth-note bend tops out ~70% in, long ones after ~0.4 beat
    lead, reach = min(dur * F(1, 5), F(1, 10)), min(dur * F(7, 10), F(2, 5))
    add = lambda t, v: note["curve"].append([t, v])
    bend = next((m for m in ms if m[0] == "b"), None)
    pre = next((m for m in ms if m.startswith("pb")), None)
    if pre:
        level = float(pre[2:]); add(o, level)
        if "r" in ms:
            add(o + dur * F(35, 100), level); add(o + dur * F(75, 100), 0.0)
    elif bend:
        add(o, level); level = float(bend[1:])
        if "r" in ms:
            add(o + dur * F(35, 100), level); add(o + dur * F(55, 100), level); add(o + dur * F(9, 10), 0.0)
        else:
            note["curve"].insert(-1, [o, note["curve"][-1][1]]); note["curve"][-1][0] = o + lead
            add(o + reach, level)
    elif "r" in ms:
        add(o, level); add(o + ramp, 0.0)
    if "v" in ms:
        note["vibrato"].append([o, o + dur])
    for m, t in (("h", "hammer"), ("p", "pull"), ("sl", "slide"), ("si", "slideIn")):
        if m in ms: note["technique"] = t
    if "st" in ms: note["staccato"] = True
    if "so" in ms: note["slideOut"] = True


def compile_tab(path):
    meta, bars, riffs = {}, [], []
    for ln, line in enumerate(Path(path).read_text().splitlines(), 1):
        line = line.split("#")[0].strip() if line.lstrip().startswith("#") else line.strip()
        if not line: continue
        k, _, v = line.partition(":")
        if k.strip().isdigit(): bars.append((int(k), v))
        elif k == "riff": riffs.append((ln, v))
        else: meta[k.strip()] = v.strip()
    bpb = int(meta.get("beats", 4))
    notes, rhythm, last, grace = [], [], [], None
    pos = F(0)
    for i, (n, body) in enumerate(bars):
        if n != i + 1: raise TabError(f"bar {n} out of order (expected {i + 1})")
        begin = pos
        for ev in body.split("|"):
            where = f"bar {n} '{ev.strip()}'"
            d, what = ev.split()
            if d == "g":
                grace = what; continue
            dur = BASE[d[0]]
            if "." in d: dur = dur * F(3, 2)
            if "3" in d: dur = dur * F(2, 3)
            rhythm.append(dict(beat=pos, dur=dur, value=NUM[d[0]], dotted="." in d, triplet="3" in d,
                               rest=what == "-", tie=what[0] == "~"))
            if what == "-": last = []
            elif what[0] == "~":
                if not last: raise TabError(f"{where}: nothing to tie")
                ms = mods(what[1:], where)
                for x in last:
                    if x["curve"] or not {"r"} & set(ms): apply(x, ms, pos, dur)
                    x["dur"] += dur
            else:
                last = []
                for part in what.split("+"):
                    m = re.fullmatch(r"([1-6])/(X|\d+)(.*)", part)
                    if not m: raise TabError(f"{where}: cannot read '{part}'")
                    x = dict(_b=pos, beat=pos, dur=dur, string=int(m[1]), fret=0 if m[2] == "X" else int(m[2]),
                             muted=m[2] == "X", curve=[], vibrato=[], technique=None, staccato=False,
                             slideOut=False, graceFret=None)
                    if x["fret"] > 24: raise TabError(f"{where}: fret {x['fret']}?")
                    if grace: x["graceFret"] = int(grace.split("/")[1])
                    apply(x, mods(m[3], where), pos, dur)
                    notes.append(x); last.append(x)
                grace = None
            pos += dur
        if pos - begin != bpb: raise TabError(f"bar {n} has {float(pos - begin)} beats, expected {bpb}")

    def at(t):
        p = t.strip().split(".", 2)
        return (int(p[0]) - 1) * bpb + int(p[1]) - 1 + (float("0." + p[2]) if len(p) > 2 else 0)
    starts, out = sorted({x["beat"] for x in notes}), []
    for ln, r in riffs:
        name, _, span = r.rpartition("@")
        a, b = map(at, span.split(" - "))
        snap = lambda v: min(starts + [pos], key=lambda s: abs(float(s) - v))
        a2, b2 = snap(a), snap(b)
        if abs(float(a2) - a) > .01 or abs(float(b2) - b) > .01:
            raise TabError(f"line {ln}: riff '{name.strip()}' does not start/end on a note")
        out.append(dict(name=name.strip(), start=a2, end=b2))
    if out[0]["start"] != 0 or out[-1]["end"] != pos or any(p["end"] != q["start"] for p, q in zip(out, out[1:])):
        raise TabError("riffs leave a gap or overlap")
    tun = []
    for name, std in zip(meta["tuning"].split(), STD):
        tun.append(min((m for m in range(std - 6, std + 6) if m % 12 == NOTES[name]), key=lambda m: abs(m - std)))

    def clean(o):
        if isinstance(o, F): return round(float(o), 5)
        if isinstance(o, dict): return {k: clean(v) for k, v in o.items() if k != "_b" and v is not None}
        if isinstance(o, list): return [clean(v) for v in o]
        return o
    return clean(dict(title=meta["title"], artist=meta["artist"], tempo=float(meta["tempo"]), beatsPerBar=bpb,
                      bars=len(bars), tuning=tun, tuningName=meta["tuning"], audioOffset=float(meta.get("audio_offset", 0)),
                      notes=notes, rhythm=rhythm, riffs=out))


if __name__ == "__main__":
    src = Path(sys.argv[1])
    try: song = compile_tab(src)
    except TabError as e: sys.exit(f"error: {e}")
    (src.parent / "song.json").write_text(json.dumps(song, indent=1) + "\n")
    print(f"{song['title']}: {song['bars']} bars, {len(song['notes'])} notes, {len(song['riffs'])} riffs -> {src.parent / 'song.json'}")
