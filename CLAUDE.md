# Guitar Cheato

- The user drops lesson videos in the project root. To import one, follow `docs/IMPORTING.md`.
- **Never commit or push videos, or audio or stills taken from them.** `.gitignore` and `.githooks/pre-commit` enforce this; don't bypass them.
- After code changes run the unit tests, `./build.sh` and `tools/selftest.sh` (commands in README.md).
- `GuitarCheato --screenshots <dir>` renders the UI to PNG for checking layout.
- The microphone judges notes, bends and timing. The webcam only judges hand position (about ±2 frets); don't claim more for it.
