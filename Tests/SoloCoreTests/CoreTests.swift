import CoreImage
import XCTest
import SoloCore

final class CoreTests: XCTestCase {
    static let song = try! Song.load(URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("../../songs/sweet-child-o-mine/song.json").standardized)
    var song: Song { Self.song }

    /// Play `played` through the synth and pitch detector, then grade it against `riff`.
    func attempt(_ riff: Riff, played: Song, speed: Double, latency: Double = 0, transpose: Int = 0) -> RiffResult {
        let audio = GuitarSynth.render(played, from: riff.start, to: riff.end, speed: speed, transpose: transpose)
        let frames = PitchDetector(sampleRate: 44_100).process(audio + [Float](repeating: 0, count: 8_000), at: latency)
        return RiffGrader(song: song, riff: riff, speed: speed).grade(frames)
    }

    func check(speed: Double) {
        for r in song.riffs {
            let g = attempt(r, played: song, speed: speed)
            XCTAssertGreaterThanOrEqual(g.score, 0.9, "\(r.name) @\(speed): \(g.verdicts)")
        }
    }
    func testCorrectPlayingPassesHalfSpeed() { check(speed: 0.5) }
    func testCorrectPlayingPassesFullSpeed() { check(speed: 1) }

    func testWrongPlayingFails() {
        for r in song.riffs {
            XCTAssertLessThan(attempt(r, played: song, speed: 0.75, transpose: 1).score, 0.5, "semitone off: \(r.name)")
            let silence = RiffGrader(song: song, riff: r, speed: 0.75).grade([])
            XCTAssertEqual(silence.score, 0)
        }
    }

    /// Custom regions take in both notes they were drawn between and never cut one short.
    func testRegionsSnapToWholeNotes() {
        for (i, a) in song.notes.enumerated() where !a.muted {
            for b in song.notes[i...].prefix(8) {
                guard let r = song.region(from: b.beat, to: a.beat) else { XCTFail("\(a.beat)-\(b.beat)"); continue }
                XCTAssertEqual(r.start, a.beat)
                let inside = song.notes(from: r.start, to: r.end)
                XCTAssertTrue(inside.contains(a) && inside.contains(b), "\(r)")
                XCTAssertFalse(song.notes.contains { $0.beat > b.beat + 0.08 && $0.beat < r.end - 1e-3 }, "\(r) takes in a later note")
                let extra = inside.filter { $0.end > r.end + 1e-3 }
                XCTAssertTrue(extra.isEmpty, "\(r) cuts \(extra.map(\.beat))")
            }
        }
    }

    /// Short regions, a few notes from anywhere in the solo, pass when played right and not when played wrong.
    func testShortRegionsAreGraded() {
        let picked = song.notes.filter { !$0.muted }
        for i in stride(from: 0, to: picked.count - 3, by: 6) {
            let r = song.region(from: picked[i].beat, to: picked[i + 2].beat)!
            XCTAssertGreaterThanOrEqual(attempt(r, played: song, speed: 0.5).score, 0.65, "\(r)")
            XCTAssertLessThan(attempt(r, played: song, speed: 0.5, transpose: 1).score, 0.65, "\(r)")
        }
    }
    func testWrongNotesInAShortRegionAreNotBlamedOnTuning() {
        let r = song.region(from: 18.5, to: 18.75)!
        let frames = PitchDetector(sampleRate: 44_100).process(GuitarSynth.render(song, from: r.start, to: r.end, speed: 0.5, transpose: 1), at: 0)
        XCTAssertNil(RiffGrader(song: song, riff: r, speed: 0.5).tuningMismatch(frames, score: 0))
    }

    /// A standard-E guitar on this E flat song: every riff passes once shifted, and is recognised when it is not.
    func testStandardTunedGuitar() {
        XCTAssertEqual(song.standardOffset, -1)
        for r in song.riffs {
            let audio = GuitarSynth.render(song, from: r.start, to: r.end, speed: 0.6, transpose: 1)
            let frames = PitchDetector(sampleRate: 44_100).process(audio + [Float](repeating: 0, count: 8_000), at: 0)
            XCTAssertGreaterThanOrEqual(RiffGrader(song: song, riff: r, speed: 0.6, transpose: 1).grade(frames).score, 0.9, r.name)
            let wrong = RiffGrader(song: song, riff: r, speed: 0.6)
            XCTAssertEqual(wrong.tuningMismatch(frames, score: wrong.grade(frames).score), 1, r.name)
        }
    }

    func testOneWrongNoteIsReported() {
        var s = song
        let r = s.riffs[0], i = s.notes.firstIndex { $0.beat == 4 }!
        s.notes[i].fret += 2
        let g = attempt(r, played: s, speed: 0.5)
        let k = g.notes.firstIndex { $0.beat == 4 }!
        XCTAssertEqual(g.verdicts[k], .wrong(heard: song.tuning[0] + 16))
        XCTAssertEqual(g.verdicts.filter { $0 == .hit }.count, g.verdicts.count - 1, "\(g.verdicts)")
    }

    func testFlatBendIsReported() {
        var s = song
        for i in s.notes.indices { s.notes[i].curve = s.notes[i].curve.map { [$0[0], $0[1] * 0.4] } }
        let g = attempt(s.riffs[11], played: s, speed: 0.6)   // full-step bends
        XCTAssertTrue(g.verdicts.contains { if case .bendOff(let c) = $0 { return c < -60 }; return false }, "\(g.verdicts)")
        XCTAssertLessThan(g.score, 0.8)
    }

    func testLatencyIsForgivenButWrongTempoIsNot() {
        let r = song.riffs[9]
        XCTAssertGreaterThan(attempt(r, played: song, speed: 0.75, latency: 0.15).score, 0.9)
        let audio = GuitarSynth.render(song, from: r.start, to: r.end, speed: 0.5)
        let frames = PitchDetector(sampleRate: 44_100).process(audio, at: 0)
        XCTAssertLessThan(RiffGrader(song: song, riff: r, speed: 0.75).grade(frames).score, 0.6)
    }

    func testRiffsQueueGaplessly() {
        let whole = GuitarSynth.render(song, from: 0, to: 16, speed: 0.7).count
        XCTAssertEqual(song.riffs.prefix(2).map { GuitarSynth.render(song, from: $0.start, to: $0.end, speed: 0.7).count }.reduce(0, +),
                       GuitarSynth.render(song, from: 0, to: song.riffs[1].end, speed: 0.7).count)
        XCTAssertGreaterThan(whole, 0)
    }

    func testNeckRoundTrip() {
        let n = Neck(corners: [CGPoint(x: 900, y: 300), CGPoint(x: 905, y: 340), CGPoint(x: 200, y: 520), CGPoint(x: 190, y: 450)])
        for f in [1.0, 7, 12, 17] {
            let hit = n.locate(n.point(along: Neck.distance(fret: f), across: 0.4))!
            XCTAssertEqual(hit.fret, f, accuracy: 1e-6); XCTAssertEqual(hit.across, 0.4, accuracy: 1e-6)
        }
        XCTAssertEqual(n.point(along: 0, across: 0).x, 900, accuracy: 1e-6)
        XCTAssertEqual(n.point(along: 1, across: 1).y, 520, accuracy: 1e-6)
    }

    func testHandPosition() {
        let r = song.riffs[0], g = RiffGrader(song: song, riff: r, speed: 1)
        let frames = { (d: Double) in stride(from: 0.0, to: 6.4, by: 0.07).map { HandFrame(time: $0, frets: [14 + d, 16 + d]) } }
        XCTAssertEqual(g.grade([], hand: frames(0)).hand!.score, 1)
        XCTAssertLessThan(g.grade([], hand: frames(-6)).hand!.score, 0.2)
        XCTAssertNil(g.grade([], hand: []).hand)
    }

    func testGuitarOnInputTwoIsHeardAndLoopbackIsNot() {
        var loud: [Float] = []
        let frames = (0..<1_000).flatMap { i -> [Float] in [0.001, 0.2 * sin(Float(i) * 0.1), 0.9, 0.9] }
        let s = ChannelPicker.pick(frames, channels: 4, loudness: &loud)
        XCTAssertEqual(s.count, 1_000); XCTAssertEqual(s[20], 0.2 * sin(2), accuracy: 1e-5)
        loud = []
        XCTAssertEqual(ChannelPicker.pick([0.3, 0.01, 0.3, 0.01], channels: 2, loudness: &loud), [0.3, 0.3])
    }

    /// A textured "guitar" drifts and tilts across a still background; the marked neck must go with it.
    func testNeckFollowsAMovingGuitar() {
        let w = 1280, h = 720
        var rng = SystemRandomNumberGenerator()
        let blocks = (0..<60).map { _ in (Double.random(in: 0...1, using: &rng), Double.random(in: 0...1, using: &rng), Double.random(in: 0.1...1, using: &rng)) }
        func picture(dx: Double, dy: Double, angle: Double) -> CIImage {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(gray: 0.35, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.translateBy(x: 640 + dx, y: 360 - dy); c.rotate(by: -angle)
            c.setFillColor(CGColor(red: 0.3, green: 0.15, blue: 0.1, alpha: 1)); c.fill(CGRect(x: -400, y: -22, width: 800, height: 44))
            for e in [-400.0, 400.0] {   // distinctive headstock and bridge
                for b in blocks { c.setFillColor(CGColor(red: b.2, green: b.0, blue: b.1 * 0.5, alpha: 1)); c.fill(CGRect(x: e - 60 + b.0 * 110, y: -60 + b.1 * 110, width: 14, height: 14)) }
            }
            return CIImage(cgImage: c.makeImage()!)
        }
        func corner(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double, _ a: Double) -> CGPoint {
            CGPoint(x: (640 + dx + x * cos(a) - y * sin(a)) / 1280, y: (360 + dy + x * sin(a) + y * cos(a)) / 1280)
        }
        let quad = [(-400.0, -20.0), (-400, 20), (400, 20), (400, -20)]
        let t = HandTracker()
        t.setNeck(Neck(corners: quad.map { corner($0.0, $0.1, 0, 0, 0) }))
        var last: HandTracker.Reading?
        for i in 0...24 { let k = Double(i) / 24; last = t.process(picture(dx: 90 * k, dy: 50 * k, angle: 0.08 * k)) }
        XCTAssertEqual(last?.neckLocked, true)
        for (p, q) in zip(last!.neck!.corners, quad.map { corner($0.0, $0.1, 90, 50, 0.08) }) {
            XCTAssertLessThan(hypot(p.x - q.x, p.y - q.y) * 1280, 14, "corner is off")
        }
    }
}
