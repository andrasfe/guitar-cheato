import Foundation

public enum NoteVerdict: Sendable, Equatable {
    case hit
    /// Right note, but the bend stopped short (or went over) by this many cents.
    case bendOff(cents: Int)
    /// Something else was sounding; `heard` is its MIDI note.
    case wrong(heard: Int)
    case missed
    /// Muted strings carry no pitch and are not graded.
    case skipped
}

public struct RiffResult: Sendable {
    public var verdicts: [NoteVerdict]
    public var notes: [Note]
    /// 0...1 over the gradable notes; a bend that misses pitch counts half.
    public var score: Double
    /// Average note-start error in ms once your overall latency is removed.
    public var timingMs: Double
    /// The constant delay that was removed: input latency plus playing consistently early or late.
    public var shiftMs: Double
    /// Hand-position agreement from the webcam, nil when the camera could not tell.
    public var hand: HandResult?

    public func passed(threshold: Double) -> Bool {
        score >= threshold && (hand.map { $0.score >= 0.6 } ?? true)
    }
}

public struct HandResult: Sendable {
    /// Share of the visible notes where a fingertip was at the right frets.
    public var score: Double
    /// Share of the notes during which the hand was seen on the neck.
    public var coverage: Double
    /// Median distance in frets (positive = too far up the neck).
    public var offset: Double
}

/// What the camera saw at one moment: fret coordinates of the fingertips on the neck.
/// Fret n is fretted at coordinates n-1...n.
public struct HandFrame: Sendable {
    public var time: Double
    public var frets: [Double]
    public init(time: Double, frets: [Double]) { self.time = time; self.frets = frets }
}

public struct RiffGrader {
    public var song: Song
    public var riff: Riff
    public var speed: Double
    public var transpose: Int
    public init(song: Song, riff: Riff, speed: Double, transpose: Int = 0) {
        self.song = song; self.riff = riff; self.speed = speed; self.transpose = transpose
    }

    private var spb: Double { song.secondsPerBeat / speed }

    /// Distance to `target`, ignoring octave slips (which distorted guitar provokes in any detector).
    static func error(_ midi: Double, _ target: Double) -> Double {
        let e = midi - target
        for o in [-12.0, 0, 12] where abs(e - o) < 1 { return e - o }
        return e
    }

    /// `frames` are timed in seconds from the start of the riff.
    public func grade(_ frames: [PitchFrame], hand: [HandFrame] = []) -> RiffResult {
        let notes = song.notes(from: riff.start, to: riff.end)
        let voiced = frames.filter { $0.midi != nil }
        // Input latency and a consistently early or late player shift everything; find that shift first.
        var best = (cover: -1.0, shift: 0.0)
        for i in -7...15 {
            let shift = Double(i) * 0.02
            let c = notes.filter { !$0.muted }.reduce(0) { $0 + coverage($1, voiced, shift).cover } - abs(shift) * 0.2
            if c > best.cover { best = (c, shift) }
        }
        var verdicts: [NoteVerdict] = [], late: [Double] = []
        for n in notes {
            if n.muted { verdicts.append(.skipped); continue }
            // In a double stop a monophonic detector hears one string; either counts.
            let partners = notes.filter { $0.beat == n.beat && !$0.muted }
            let own = partners.map { coverage($0, voiced, best.shift, chord: partners.count > 1) }.max { $0.cover < $1.cover }!
            if own.cover >= 0.45 {
                if let o = own.onset { late.append(o) }
                if partners.count == 1, let c = bendError(n, voiced, best.shift) { verdicts.append(.bendOff(cents: c)) }
                else { verdicts.append(.hit) }
            } else {
                let (a, b) = span(n)
                let mid = voiced.filter { $0.time - best.shift > a + 0.02 && $0.time - best.shift < b }.compactMap(\.midi).sorted()
                verdicts.append(mid.count >= 3 ? .wrong(heard: Int(mid[mid.count / 2].rounded())) : .missed)
            }
        }
        let graded = verdicts.filter { $0 != .skipped }
        let points = graded.reduce(0.0) { s, v in
            switch v { case .hit: s + 1; case .bendOff: s + 0.5; default: s }
        }
        let mean = late.isEmpty ? 0 : late.reduce(0, +) / Double(late.count)
        let jitter = late.isEmpty ? 0 : late.map { abs($0 - mean) }.reduce(0, +) / Double(late.count)
        return RiffResult(verdicts: verdicts, notes: notes,
                          score: graded.isEmpty ? 0 : points / Double(graded.count),
                          timingMs: jitter * 1000, shiftMs: best.shift * 1000, hand: gradeHand(notes, hand))
    }

    /// The right riff, but evenly a step or two off: the guitar is tuned differently from the setting.
    public func tuningMismatch(_ frames: [PitchFrame], score: Double) -> Int? {
        // A couple of notes a step off are just wrong notes.
        guard score < 0.6, song.notes(from: riff.start, to: riff.end).filter({ !$0.muted }).count >= 3 else { return nil }
        let tries = [-1, 1, -2, 2].map { step -> (Int, Double) in
            var other = self; other.transpose += step
            return (step, other.grade(frames).score)
        }
        let best = tries.max { $0.1 < $1.1 }!
        return best.1 >= 0.65 && best.1 > score + 0.3 ? best.0 : nil
    }

    private func span(_ n: Note) -> (Double, Double) {
        ((n.beat - riff.start) * spb, (n.end - riff.start) * spb)
    }

    /// How much of the note was sounded at the right pitch (0...1), and how late it began.
    private func coverage(_ n: Note, _ frames: [PitchFrame], _ shift: Double,
                          chord: Bool = false) -> (cover: Double, onset: Double?) {
        let (a, b) = span(n)
        let slack = min(0.09, 0.5 * (b - a))
        // Long notes only need to be sounded, not sustained to the last moment.
        let need = min((b - a) * (n.staccato ? 0.5 : 0.8), 0.45)
        let base = Double(song.tuning[n.string - 1] + n.fret + transpose), top = base + n.peakBend
        var good = 0, onset: Double?
        for f in frames {
            let t = f.time - shift
            guard t >= a - slack, t <= b + slack else { continue }
            // Two strings together can read as their common fundamental, a whole fraction of either note.
            let fits = (1...(chord ? 5 : 1)).contains { k in
                let e = Self.error(f.midi! + 12 * log2(Double(k)), base)
                return e > -0.6 && e < top - base + 0.75
            }
            guard fits else { continue }
            good += 1
            if onset == nil { onset = t - a }
        }
        return (min(1, Double(good) * 0.010 / need), onset)
    }

    /// Nil when the bend is in tune (or the note is not bent); otherwise the error in cents.
    private func bendError(_ n: Note, _ frames: [PitchFrame], _ shift: Double) -> Int? {
        guard n.peakBend >= 1 else { return nil }
        let (a, b) = span(n)
        let base = Double(song.tuning[n.string - 1] + n.fret + transpose)
        let e = frames.filter { $0.time - shift >= a && $0.time - shift <= b + 0.05 }
            .map { Self.error($0.midi!, base) }.filter { $0 > -0.6 && $0 < n.peakBend + 1.5 }.sorted()
        guard e.count >= 4 else { return nil }
        let off = e[Int(Double(e.count - 1) * 0.9)] - n.peakBend
        // Bends that vibrato above pitch are fine; short fast ones get more room.
        let tolerance = (b - a) < 0.35 ? 0.6 : 0.4
        return off < -tolerance || off > 0.7 ? Int((off * 100).rounded()) : nil
    }

    private func gradeHand(_ notes: [Note], _ hand: [HandFrame]) -> HandResult? {
        var seen = 0, ok = 0, offsets: [Double] = []
        let fretted = notes.filter { !$0.muted && $0.fret > 0 }
        for n in fretted {
            let (a, b) = span(n)
            let frames = hand.filter { $0.time >= a - 0.05 && $0.time <= b + 0.05 && !$0.frets.isEmpty }
            guard !frames.isEmpty else { continue }
            seen += 1
            let centre = Double(n.fret) - 0.5
            let misses = frames.map { f in f.frets.map { $0 - centre }.min { abs($0) < abs($1) }! }.sorted()
            let m = misses[misses.count / 2]
            offsets.append(m)
            if abs(m) <= 1.6 { ok += 1 }
        }
        guard !fretted.isEmpty, Double(seen) / Double(fretted.count) >= 0.5 else { return nil }
        offsets.sort()
        return HandResult(score: Double(ok) / Double(seen), coverage: Double(seen) / Double(fretted.count),
                          offset: offsets[offsets.count / 2])
    }
}
