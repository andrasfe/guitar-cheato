#!/bin/sh
# Builds "build/Guitar Cheato.app". Use ./build.sh run to open it afterwards.
set -e
cd "$(dirname "$0")"
for tab in songs/*/solo.tab; do python3 tools/tabc.py "$tab"; done
swift build -c release --product GuitarCheato
app="build/Guitar Cheato.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/songs"
cp .build/release/GuitarCheato "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
for dir in songs/*/; do
  dest="$app/Contents/Resources/songs/$(basename "$dir")"
  mkdir -p "$dest"
  cp "$dir/song.json" "$dest/"
  # Lesson audio exists only on the machine that imported the video.
  if [ -f "$dir/audio.m4a" ]; then cp "$dir/audio.m4a" "$dest/"; fi
done
# A real identity keeps camera and microphone permission across rebuilds; ad-hoc works too.
id=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development|Developer ID Application/{print $2; exit}')
codesign --force --sign "${id:--}" "$app" 2>/dev/null || codesign --force --sign - "$app"
echo "Built $app"
if [ "$1" = run ]; then open "$app"; fi
