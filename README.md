# Guitar Cheato

A native macOS app for learning guitar solos riff by riff. It turns a lesson video into an animated tab and
fretboard, plays each riff at any speed, then listens and watches while you play it back, and repeats the riff
until you get it right.

![Playing a riff](docs/play.png)

## Run it

Needs macOS 14 or later and Xcode.

```sh
./build.sh run
```

## Practise

| | |
|---|---|
| **Space** | play or pause |
| **R** | replay the riff |
| **← →** | previous or next riff, or part of the selection |
| **↑ ↓** | faster or slower (20% to 125%) |
| **[ ]** | start or end a custom region at the playhead |
| **P** | Practice: hear it, play it, get graded, repeat |

Click a riff to select it. To loop several, tick *Select several* and click each one (or ⌘-click; ⇧-click adds all in
between). Neighbours are joined into one stretch; separate ones take turns, and Practice moves to the next when you get
one right. Play and Practice repeat the selection until you stop them. Untick *Repeat until I stop* to have Practice move on once you get a riff right, and Play stop after
each riff or run on through the solo.

For a custom region, drag across the tab from the first note to the last; drag past the edge to scroll. Pull the
orange ends to adjust it, also on a section you selected. Click a section to leave it.

![A custom region](docs/region.png)

The guitar guide is synthesised from the tab, so it stays clean at slow speeds. If you imported the video
yourself, its own audio plays alongside and slows down with it.

![Looping several sections](docs/several.png)

### How it judges you

- **Microphone or audio interface**: which notes you played, whether bends reach pitch, and timing. This decides
  most of the grade. On an interface, either of the first two inputs works.
- **Webcam**: whether your fretting hand is at the right frets, to within about two frets. It can't tell strings
  apart. Press *Mark the neck* and click the four corners of the string length; the app then follows the guitar as
  you move. Without the camera, or when your hand is hidden, you are graded by ear alone and the app says so.

Use headphones, or keep the click low, if the microphone picks up your speakers. Set *My guitar* to how your
guitar is tuned; songs recorded in another tuning are shifted to match, and the fret numbers stay the same.

Sound and video are analysed on your Mac and never saved or sent.

![A graded try](docs/graded.png)

## Add a song

See [docs/IMPORTING.md](docs/IMPORTING.md). Videos and their audio are git-ignored and a commit hook rejects them.
After cloning, enable it with `git config core.hooksPath .githooks`.

## Develop

`Sources/SoloCore` has the song model, synth, pitch detector, grader and hand tracker; `Sources/GuitarCheato` is the app.

```sh
swift build -c release --build-tests && swift test -c release --skip-build --parallel
./build.sh && tools/selftest.sh     # silent run of the audio engine and practice loop
```
