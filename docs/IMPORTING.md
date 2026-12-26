# Importing a lesson video

This works for lessons that show tab on screen. The notes are read from the picture and checked against the sound.
In Claude Code, drop the video in the project folder and ask to import it; these are the steps it follows.

1. **Extract.** `uv run --with numpy --with opencv-python-headless tools/import_video.py VIDEO SLUG`
   writes the audio to `songs/SLUG/` and stills of every tab page to `work/SLUG/`.
2. **Transcribe** the pages into `songs/SLUG/solo.tab`. The syntax is described at the top of `tools/tabc.py`, and
   `songs/sweet-child-o-mine/solo.tab` is a full example. Finish with `riff:` lines, about 4 to 8 beats each,
   cut where a phrase ends, with pickup notes belonging to the phrase they lead into.
3. **Compile.** `python3 tools/tabc.py songs/SLUG/solo.tab` rejects bars that don't add up and riffs that leave gaps.
4. **Check against the audio.** `uv run --with librosa tools/check_song.py songs/SLUG [offset guess]`.
   Tuning shift 0 should win clearly and drift should stay under 0.1 s. Put the reported `audio_offset` in
   `solo.tab`, look again at the pages for any note it lists, and compile again.
5. **Build.** `./build.sh run`. With more than one song, a Songs menu appears in the header.

Things that are easy to misread: a short stem without a number is a tied note; a circled number is a half or whole
note; a bend arrow that crosses a bar line belongs to the note before it; "PO" after a bend is a pull-off from the
released note.
