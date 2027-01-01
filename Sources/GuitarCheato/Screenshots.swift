import SoloCore
import SwiftUI

/// `GuitarCheato --screenshots <dir>`: renders the tab and fretboard for the README and for checking layout.
@MainActor
enum Screenshots {
    static func write(to dir: String) {
        guard let coach = Coach() else { exit(1) }
        coach.guitarTuning = coach.songTuning
        coach.camera.devices = []; coach.mic.devices = []   // no device names in published pictures
        var result: RiffResult?
        do {   // an attempt with one flat bend and one wrong note
            var s = coach.song
            let r = s.riffs[12]
            for i in s.notes.indices where s.notes[i].beat == 72 { s.notes[i].curve = s.notes[i].curve.map { [$0[0], $0[1] * 0.4] } }
            for i in s.notes.indices where s.notes[i].beat == 75.75 { s.notes[i].fret = 12 }
            let audio = GuitarSynth.render(s, from: r.start, to: r.end, speed: 0.5)
            result = RiffGrader(song: coach.song, riff: r, speed: 0.5).grade(PitchDetector(sampleRate: 44_100).process(audio, at: 0))
        }
        shot(coach, 19.1, 2, nil, .playing, "\(dir)/play.png")
        shot(coach, 72.6, 12, result, .result, "\(dir)/graded.png")
        shot(coach, 19.1, 2, also: [3, 5, 6], nil, .playing, "\(dir)/several.png")
        shot(coach, 19.1, 2, region: coach.song.region(from: 18.5, to: 20), nil, .playing, "\(dir)/region.png")
        exit(0)
    }
    private static func shot(_ c: Coach, _ beat: Double, _ riff: Int, also: [Int] = [], region: Riff? = nil, _ r: RiffResult?, _ p: Coach.Phase, _ path: String) {
        c.stage(beat: beat, riff: riff, also: also, region: region, result: r, phase: p)
        let v = NSHostingView(rootView: MainView(coach: c, camera: c.camera).frame(width: 1320, height: 880))
        v.frame = NSRect(x: 0, y: 0, width: 1320, height: 880)
        let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua); w.contentView = v
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
