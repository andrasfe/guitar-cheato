import Foundation

public struct Song: Codable, Sendable {
    public var title: String
    public var artist: String
    public var tempo: Double
    public var beatsPerBar: Int
    public var bars: Int
    /// Open-string MIDI notes, string 1 (thinnest) first.
    public var tuning: [Int]
    public var tuningName: String
    /// Where beat 0 sits inside the lesson audio, in seconds.
    public var audioOffset: Double
    public var notes: [Note]
    public var rhythm: [Rhythm]
    public var riffs: [Riff]

    public var secondsPerBeat: Double { 60 / tempo }
    /// Semitones the song's tuning sits from standard E (E flat = -1).
    public var standardOffset: Int { tuning[0] - 64 }
    public var totalBeats: Double { Double(bars * beatsPerBar) }

    public static func load(_ url: URL) throws -> Song {
        try JSONDecoder().decode(Song.self, from: Data(contentsOf: url))
    }

    public func notes(from start: Double, to end: Double) -> [Note] {
        notes.filter { $0.beat >= start - 1e-3 && $0.beat < end - 1e-3 }
    }

    /// A stretch of whole notes between two places on the tab, in either order: from the note nearest to one
    /// through the last note begun by the other. Nil when there is nothing to play in it.
    public func region(from a: Double, to b: Double) -> Riff? {
        let lo = min(a, b), hi = max(a, b) + 0.07   // touching the left half of a fret number includes it
        guard let start = notes.map(\.beat).min(by: { abs($0 - lo) < abs($1 - lo) }) else { return nil }
        let bounds = notes.flatMap { [$0.beat, $0.end] } + riffs.flatMap { [$0.start, $0.end] }
        guard let end = bounds.filter({ $0 > max(hi, start + 1e-3) }).min() ?? bounds.max(), end > start + 1e-3,
              notes(from: start, to: end).contains(where: { !$0.muted }) else { return nil }
        let bar = { (x: Double) in Int(x / Double(beatsPerBar)) + 1 }
        let first = bar(start + 1e-3), last = bar(end - 1e-3)
        return Riff(name: first == last ? "Custom region, bar \(first)" : "Custom region, bars \(first)–\(last)", start: start, end: end)
    }

    /// Sounding pitch (MIDI, fractional) `offset` beats into a note. Vibrato is left out unless asked for.
    public func pitch(_ n: Note, at offset: Double, vibrato: Bool = false) -> Double {
        var p = Double(tuning[n.string - 1] + n.fret) + n.bend(at: offset)
        if vibrato, let v = n.vibrato.first(where: { offset >= $0[0] && offset <= $0[1] }) {
            let t = (offset - v[0]) * secondsPerBeat
            p += 0.18 * min(1, t / 0.25) * (1 - cos(2 * .pi * 5.2 * t))
        }
        return p
    }
}

public struct Note: Codable, Sendable, Hashable {
    public var beat: Double
    public var dur: Double
    public var string: Int
    public var fret: Int
    public var muted: Bool
    /// Bend curve: [beat offset, semitones above the fretted pitch].
    public var curve: [[Double]]
    public var vibrato: [[Double]]
    public var technique: Technique?
    public var staccato: Bool
    public var slideOut: Bool
    public var graceFret: Int?

    public enum Technique: String, Codable, Sendable { case hammer, pull, slide, slideIn }

    public var end: Double { beat + dur }
    public var isLegato: Bool { technique == .hammer || technique == .pull || technique == .slide }
    public var peakBend: Double { curve.map { $0[1] }.max() ?? 0 }
    public var isPreBend: Bool { (curve.first?[1] ?? 0) > 0 }

    public func bend(at offset: Double) -> Double {
        guard let first = curve.first, let last = curve.last else { return 0 }
        if offset <= first[0] { return first[1] }
        if offset >= last[0] { return last[1] }
        for (a, b) in zip(curve, curve.dropFirst()) where offset <= b[0] {
            guard b[0] > a[0] else { return b[1] }
            let x = (offset - a[0]) / (b[0] - a[0])
            return a[1] + (b[1] - a[1]) * x * x * (3 - 2 * x)
        }
        return last[1]
    }
}

public struct Rhythm: Codable, Sendable {
    public var beat: Double
    public var dur: Double
    public var value: Int
    public var dotted: Bool
    public var triplet: Bool
    public var rest: Bool
    public var tie: Bool
}

public struct Riff: Codable, Sendable, Hashable {
    public var name: String
    public var start: Double
    public var end: Double
    public init(name: String, start: Double, end: Double) { self.name = name; self.start = start; self.end = end }
}
