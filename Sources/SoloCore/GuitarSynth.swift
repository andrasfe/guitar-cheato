import Foundation

/// Renders the tab as a lead-guitar sound at any speed, so slow practice never sounds stretched.
public enum GuitarSynth {
    /// Samples for beats [start, end); exactly frame(end) - frame(start) long so riffs can be queued gaplessly.
    public static func render(_ song: Song, from start: Double, to end: Double, speed: Double,
                              transpose: Int = 0, sampleRate sr: Double = 44_100) -> [Float] {
        let spb = song.secondsPerBeat / speed
        let frame = { (b: Double) in Int((b * spb * sr).rounded()) }
        let origin = frame(start)
        let total = frame(end) - origin
        guard total > 0 else { return [] }
        var mix = [Double](repeating: 0, count: total)

        // A legato phrase is one picked string whose pitch keeps moving.
        var phrases: [[Note]] = []
        for n in song.notes(from: start, to: end) {
            if n.isLegato, let i = phrases.lastIndex(where: { $0.last!.string == n.string && abs($0.last!.end - n.beat) < 1e-3 }) {
                phrases[i].append(n)
            } else { phrases.append([n]) }
        }

        for phrase in phrases {
            let first = phrase[0], last = phrase.last!
            let s0 = frame(first.beat) - origin
            var s1 = min(total, frame(last.end) - origin)
            if last.staccato { s1 = s0 + Int(Double(s1 - s0) * 0.55) }
            if first.muted {
                for i in s0..<min(s1, s0 + Int(0.05 * sr)) {
                    let t = Double(i - s0) / sr
                    mix[i] += 0.5 * exp(-t * 90) * (Double.random(in: -1...1) * 0.6 + sin(2 * .pi * 150 * t))
                }
                continue
            }
            let harmonics = 14
            var phase = 0.0, note = 0, attack = 0.0, freq = 440.0
            var level = (1...harmonics).map { k in abs(sin(.pi * Double(k) * 0.17)) / Double(k) }
            var decay = [Double](repeating: 1, count: harmonics)
            for i in s0..<max(s0, s1) {
                let t = Double(i - s0) / sr
                let beat = first.beat + t / spb
                while note + 1 < phrase.count, beat >= phrase[note + 1].beat { note += 1; attack = t }
                if (i - s0) % 16 == 0 {
                    let n = phrase[note]
                    let off = beat - n.beat, sinceNote = off * spb
                    var midi = song.pitch(n, at: off)
                    if let v = n.vibrato.first(where: { off >= $0[0] && off <= $0[1] }) {
                        let vt = (off - v[0]) * spb   // vibrato rate stays natural at slow speeds
                        midi += 0.18 * min(1, vt / 0.25) * (1 - cos(2 * .pi * 5.2 * vt))
                    }
                    if let g = n.graceFret, sinceNote < 0.06 { midi += Double(g - n.fret) }
                    if n.technique == .slide, note > 0, sinceNote < 0.07 {
                        midi += Double(phrase[note - 1].fret - n.fret) * (1 - sinceNote / 0.07)
                    }
                    if n.technique == .slideIn, sinceNote < 0.09 { midi -= 2 * (1 - sinceNote / 0.09) }
                    if n.slideOut {
                        let left = (n.end - beat) * spb
                        if left < 0.15 { midi -= 5 * (1 - left / 0.15) }
                    }
                    freq = 440 * pow(2, (midi + Double(transpose) - 69) / 12)
                    for k in 0..<harmonics { decay[k] = exp(-(0.45 + 0.35 * Double(k)) / sr) }
                }
                phase += freq / sr
                if phase >= 1 { phase -= 1 }
                var v = 0.0
                for k in 0..<harmonics where freq * Double(k + 1) < 9_000 {
                    level[k] *= decay[k]
                    v += level[k] * sin(2 * .pi * phase * Double(k + 1))
                }
                if t < 0.012 { v += Double.random(in: -0.25...0.25) * (1 - t / 0.012) }
                let accent = note > 0 ? 1 + 0.25 * exp(-(t - attack) * 30) : 1
                let env = min(1, t / 0.002) * min(1, Double(s1 - i) / (0.012 * sr))
                mix[i] += v * env * accent
            }
        }

        // Overdrive, then a speaker-ish low-pass and a short room echo.
        var lp1 = 0.0, lp2 = 0.0
        let a = 1 - exp(-2 * .pi * 4_200 / sr), d = Int(0.11 * sr)
        var out = [Float](repeating: 0, count: total)
        for i in 0..<total {
            lp1 += a * (tanh(mix[i] * 2.6) - lp1); lp2 += a * (lp1 - lp2)
            mix[i] = lp2 + (i >= d ? 0.16 * mix[i - d] : 0)
            out[i] = Float(mix[i] * 0.42)
        }
        return out
    }
}
