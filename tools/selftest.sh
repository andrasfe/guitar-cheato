#!/bin/sh
# Runs the app's silent self-tests side by side. Build first with ./build.sh.
cd "$(dirname "$0")/.."
app="build/Guitar Cheato.app/Contents/MacOS/GuitarCheato"; out=$(mktemp -d); status=0
parts="sync1 sync2 sync3 practice silence repeat several rounds region drag"
for t in $parts; do ("$app" --selftest $t >"$out/$t" 2>/dev/null; echo $? >"$out/$t.code") & done
wait
for t in $parts; do echo "[$t]"; cat "$out/$t"; [ "$(cat "$out/$t.code")" = 0 ] || status=1; done
rm -r "$out"; exit $status
