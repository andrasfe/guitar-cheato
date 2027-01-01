import AVFoundation
import SoloCore
import SwiftUI

/// `GuitarCheato --selftest sync1|sync2|sync3|practice|silence|repeat|several|rounds|region|drag`: silently exercises the real audio engine and practice loop.
@MainActor
enum SelfTest {
    private static var running = false
    private static var failures = 0

    static func start(_ coach: Coach) {
        guard !running else { return }
        running = true
        Task { @MainActor in
            coach.stopAfterRiff = true; coach.loop = false; coach.guitarTuning = coach.songTuning; coach.player.muteOutput()
            let which = CommandLine.arguments.last ?? ""
            switch which {
            case "practice": await practice(coach)
            case "silence": await silence(coach)
            case "repeat": await repeats(coach)
            case "several": await several(coach)
            case "rounds": await rounds(coach)
            case "region": await region(coach)
            case "drag": await drag(coach)
            case "sync1": await sync(coach, riff: 9, speed: 1)
            case "sync2": await sync(coach, riff: 10, speed: 0.5)
            case "sync3": await sync(coach, riff: 2, speed: 0.8)
            default: check(false, "unknown self-test '\(which)'")
            }
            prefs.removePersistentDomain(forName: "guitar-cheato-test-\(getpid())")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func check(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "FAIL  ", what); if !ok { failures += 1 } }
    private static func wait(_ limit: Double, _ until: () -> Bool) async -> Bool {
        let end = hostNow() + limit
        while hostNow() < end { if until() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return until()
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var data: [Bool: [(Double, [Float], Double)]] = [:]
        func add(_ lesson: Bool, _ s: [Float], _ t: Double, _ sr: Double) { lock.withLock { data[lesson, default: []].append((t, s, sr)) } }
        func reset() { lock.withLock { data = [:] } }
        /// Loudness in 5 ms steps from host time `t0`.
        func envelope(_ lesson: Bool, from t0: Double, count: Int) -> [Float] {
            var e = [Float](repeating: 0, count: count)
            for (t, s, sr) in lock.withLock({ data[lesson] ?? [] }) {
                for (i, v) in s.enumerated() { let k = Int(((t - t0 + Double(i) / sr) / 0.005).rounded(.down)); if k >= 0, k < count { e[k] += v * v } }
            }
            return e.map { $0.squareRoot() }
        }
    }

    /// Lag in ms of `b` behind `a` (both 5 ms envelopes), and how alike they are at that lag.
    private static func lag(_ a: [Float], _ b: [Float]) -> (ms: Int, r: Double) {
        // Compare the loudness contour (25 ms smoothing, slow drift removed): time-stretching smears single attacks.
        let shape = { (x: [Float]) -> [Double] in
            let l = x.map { Double(log($0 + 0.02)) }
            let mean = { (i: Int, r: Int) in let s = l[max(0, i - r)...min(l.count - 1, i + r)]; return s.reduce(0, +) / Double(s.count) }
            return l.indices.map { mean($0, 2) - mean($0, 60) }
        }
        let p = shape(a), q = shape(b)
        var best = (0, -1.0)
        for d in -60...60 {
            var xy = 0.0, xx = 0.0, yy = 0.0
            for i in max(0, -d)..<min(p.count, q.count - d) where i < p.count { xy += p[i] * q[i + d]; xx += p[i] * p[i]; yy += q[i + d] * q[i + d] }
            let r = xx > 0 && yy > 0 ? xy / (xx * yy).squareRoot() : 0
            if r > best.1 { best = (d, r) }
        }
        return (best.0 * 5, best.1)
    }

    /// Does what leaves the engine line up with the playhead, at full and reduced speed?
    private static func sync(_ c: Coach, riff: Int, speed: Double) async {
        let rec = Recorder(), song = c.song
        c.player.tap { rec.add($0, $1, $2, $3) }
        do {
            c.speed = speed; c.select(riff); rec.reset(); c.replay()
            _ = await wait(3) { c.phase == .playing }
            let r = c.range, seconds = (r.end - r.start) * song.secondsPerBeat / speed
            let t0 = c.riffStart - c.player.outputLatency
            let stopped = await wait(seconds + 2) { c.phase == .idle }
            check(stopped && c.atEnd && c.selection == [riff], "riff \(riff + 1) at \(Int(speed * 100))% plays and stops at its end")
            let n = Int(seconds / 0.005)
            let env = { (s: [Float], sr: Double, stretch: Double) -> [Float] in
                var e = [Float](repeating: 0, count: n)
                for (i, v) in s.enumerated() { let k = Int(Double(i) / sr * stretch / 0.005); if k < n { e[k] += v * v } }
                return e.map { $0.squareRoot() }
            }
            let guide = env(GuitarSynth.render(song, from: r.start, to: r.end, speed: speed), 44_100, 1)
            let g = lag(guide, rec.envelope(false, from: t0, count: n))
            check(abs(g.ms) <= 20 && g.r > 0.5, "  guitar guide \(g.ms) ms from the playhead (match \(String(format: "%.2f", g.r)))")
            if let url = c.current.audio, let f = try? AVAudioFile(forReading: url) {
                let sr = f.processingFormat.sampleRate, count = AVAudioFrameCount(seconds * speed * sr)
                f.framePosition = AVAudioFramePosition((song.audioOffset + r.start * song.secondsPerBeat) * sr)
                let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: count)!
                try? f.read(into: b, frameCount: count)
                let src = env(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))), sr, 1 / speed)
                let l = lag(src, rec.envelope(true, from: t0, count: n))
                check(abs(l.ms) <= 30 && l.r > 0.3, "  lesson audio \(l.ms) ms from the playhead (match \(String(format: "%.2f", l.r)))")
            }
        }
    }

    /// Practice repeats a riff until it is right, then moves on.
    private static func practice(_ c: Coach) async {
        c.speed = 1.25; c.select(10)
        var tries = 0
        c.simulatedPlaying = { r, s in
            tries += 1
            let audio = GuitarSynth.render(c.song, from: r.start, to: r.end, speed: s, transpose: tries < 3 ? 1 : 0)
            return PitchDetector(sampleRate: 44_100).process(audio, at: 0.05)
        }
        c.practice()
        _ = await wait(40) { tries == 2 && c.phase == .result }
        check(c.selection == [10] && c.result?.passed(threshold: 0.8) == false, "two wrong tries keep repeating the riff")
        check(c.tuningHint == c.guitarTuning + 1, "playing it all a half step high points to the tuning")
        let moved = await wait(40) { c.selection == [11] }
        check(moved && tries == 3 && c.best[c.song.riffs[10].name] != nil, "the first right try moves on to the next riff")
    }

    /// With "Repeat until I stop" on, neither playing, passing nor silence leaves the section.
    private static func repeats(_ c: Coach) async {
        c.loop = true; c.stopAfterRiff = false; c.speed = 1.25; c.select(10); c.replay()
        var starts = Set<Double>()
        _ = await wait(40) { if c.phase == .playing { starts.insert(c.riffStart) }; return starts.count == 4 }
        check(starts.count == 4 && c.selection == [10], "playing starts the section over, 4 times so far")
        c.toggle()
        let still = await wait(1) { c.phase != .idle }
        check(!still, "pausing ends the repeat")

        var tries = 0
        c.simulatedPlaying = { r, s in
            tries += 1
            guard tries < 3 else { return [] }
            return PitchDetector(sampleRate: 44_100).process(GuitarSynth.render(c.song, from: r.start, to: r.end, speed: s), at: 0.05)
        }
        c.practice()
        _ = await wait(40) { tries == 2 && c.phase == .result }
        check(c.streak == 2 && c.selection == [10], "two right tries in practice stay on the section")
        _ = await wait(60) { tries == 5 && c.phase == .result }
        check(tries == 5 && c.practicing && c.message != nil, "three silent tries keep going, with a message")
        c.stop()
        let restarted = await wait(4) { c.phase != .idle }
        check(!restarted && c.selection == [10], "stopping practice ends the repeat")
    }

    /// Separate sections are looped one after another; neighbours are joined.
    private static func several(_ c: Coach) async {
        c.loop = true; c.speed = 1.25; c.select(10); c.toggleSelected(12); c.replay()
        var order: [Int] = [], last = 0.0
        let watch = { if c.phase == .playing, c.riffStart != last { last = c.riffStart; order.append(c.group.lowerBound) } }
        _ = await wait(40) { watch(); return order.count == 3 }
        let before = last
        c.toggleSelected(15)
        check(c.phase == .playing && c.riffStart == before, "adding a section does not interrupt the one playing")
        _ = await wait(40) { watch(); return order.count == 6 }
        check(order == [10, 12, 10, 12, 15, 10], "separate sections loop in order: \(order)")
        c.toggleSelected(11)
        check(c.groups == [10...12, 15...15] && c.range.end == c.song.riffs[12].end, "neighbours join into one stretch")
        _ = await wait(3) { c.phase == .playing }
        check(c.phase == .playing && c.part == 0, "and playing carries on")
        c.stop(); c.select(3); c.toggleSelected(3)
        check(c.selection == [3], "the last section can't be removed")
        c.selectThrough(6)
        check(c.selection == IndexSet(3...6), "shift-click adds everything in between")

        c.loop = false; c.stopAfterRiff = false; c.select(10); c.toggleSelected(12); c.replay()
        order = []; last = c.riffStart
        _ = await wait(40) { watch(); return order.count == 2 && c.phase == .idle }
        check(order == [10, 12] && c.phase == .idle, "without repeat they play once and stop")
    }

    /// Practice stays on a section until it is right, then takes the next selected one, round and round.
    private static func rounds(_ c: Coach) async {
        var tries: [Int] = []
        c.simulatedPlaying = { r, s in
            tries.append(c.group.lowerBound)
            return PitchDetector(sampleRate: 44_100).process(GuitarSynth.render(c.song, from: r.start, to: r.end, speed: s, transpose: tries.count == 1 ? 1 : 0), at: 0.05)
        }
        c.loop = true; c.speed = 1.25; c.select(10); c.toggleSelected(12); c.practice()
        _ = await wait(80) { tries.count == 4 }
        check(tries == [10, 10, 12, 10], "practice repeats a miss, then goes round the sections: \(tries)")
        c.stop()
    }

    /// A custom region repeats in play and practice, and is not mistaken for having learned the riff.
    private static func region(_ c: Coach) async {
        c.loop = true; c.speed = 1.25; c.select(2); c.setRegion(from: 20, to: 18.5)
        let r = c.range
        check(r.start == 18.5 && r.end > 20 && r.end < c.song.riffs[2].end, "a region can lie inside a section: \(r.name), \(r.start) to \(r.end)")
        c.replay()
        var starts = Set<Double>()
        _ = await wait(20) { if c.phase == .playing { starts.insert(c.riffStart) }; return starts.count == 3 }
        check(starts.count == 3 && c.range == r, "playing repeats it")
        var tries = 0
        c.simulatedPlaying = { q, s in
            tries += 1
            return PitchDetector(sampleRate: 44_100).process(GuitarSynth.render(c.song, from: q.start, to: q.end, speed: s), at: 0.05)
        }
        c.practice()
        _ = await wait(30) { tries == 2 && c.phase == .result }
        check(c.streak == 2 && c.range == r && c.best.isEmpty, "practice repeats it, and part of a section doesn't count as learned")
        c.stop(); c.setRegion(from: 7.5, to: 22.3)
        check(c.groups == [1...2] && c.range.start == 7.5 && c.range.end == 22.5, "a region can span sections")
        c.select(4)
        check(c.region == nil && c.range == c.song.riffs[4], "clicking a section leaves the region")
    }

    /// A window that takes clicks while the app is in the background, so testing does not steal the focus.
    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }
    private final class TestView: NSHostingView<MainView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    /// Marks and adjusts a region with mouse events on the tab.
    private static func drag(_ c: Coach) async {
        let size = CGSize(width: 1320, height: 860)
        let w = TestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = TestView(rootView: MainView(coach: c, camera: c.camera)); w.setContentSize(size); w.orderBack(nil)
        c.select(2)
        try? await Task.sleep(for: .seconds(1))
        let y = size.height - 180
        let head = 18 + (Double(size.width) - 350) * 0.28, px = { (b: Double) -> Double in head + (b - c.clock.beat) * 152 }
        let mouse = { (from: Double, to: Double, hold: Double) async in
            let steps = from == to ? 1 : 12
            for i in 0...steps {
                let type: NSEvent.EventType = i == 0 ? .leftMouseDown : i == steps ? .leftMouseUp : .leftMouseDragged
                if i == steps { try? await Task.sleep(for: .seconds(hold)) }
                let p = CGPoint(x: from + (to - from) * min(1, Double(i) / 10), y: y)
                w.sendEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                               context: nil, eventNumber: i, clickCount: 1, pressure: 1)!)
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        await mouse(px(14), px(14), 0)
        check(c.selection == [1] && c.region == nil, "a click on the tab still selects that section")
        c.select(2); try? await Task.sleep(for: .milliseconds(200))
        await mouse(px(16), px(17.55), 0)
        let first = c.range
        check(c.region != nil && first.start == 16 && first.end > 17.5, "dragging across the tab marks a region: \(first.start) to \(first.end)")
        await mouse(px(first.end) - 16, px(first.end) - 16 + 152, 0)
        check(c.range.start == 16 && c.range.end > first.end, "pulling its end makes it longer: \(c.range.start) to \(c.range.end)")
        let end = c.range.end
        await mouse(px(16) - 16, px(16) - 16 + 260, 0)
        check(c.range.start > 16 && c.range.end == end, "pulling its start makes it shorter: \(c.range.start) to \(c.range.end)")
        c.select(2); try? await Task.sleep(for: .milliseconds(200))
        let edge = 18 + Double(size.width) - 350 - 5, visible = 15 + (edge - head) / 152
        await mouse(px(16), edge, 1)
        check(c.range.start == 16 && c.range.end > visible + 1, "holding at the edge scrolls on: \(c.range.start) to \(c.range.end), \(String(format: "%.1f", visible)) was in view")
    }

    private static func silence(_ c: Coach) async {
        c.speed = 1.25; c.select(10); c.simulatedPlaying = { _, _ in [] }; c.practice()
        let gaveUp = await wait(50) { c.phase == .idle && c.message != nil }
        check(gaveUp && c.best.isEmpty, "hearing nothing twice pauses and says so")
    }
}
