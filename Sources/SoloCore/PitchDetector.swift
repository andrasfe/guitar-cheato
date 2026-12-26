import Accelerate
import Foundation

public struct PitchFrame: Sendable {
    public var time: Double
    /// Fractional MIDI note, nil when nothing is clearly pitched.
    public var midi: Double?
    public var rms: Float
    public init(time: Double, midi: Double?, rms: Float) { self.time = time; self.midi = midi; self.rms = rms }
}

/// Audio interfaces put the guitar on whichever jack it is plugged into. Follow the louder of the first two
/// inputs, and never look further: later channels are often loopback, i.e. this app's own sound.
public enum ChannelPicker {
    public static func pick(_ interleaved: [Float], channels: Int, loudness: inout [Float]) -> [Float] {
        guard channels > 1 else { return interleaved }
        let n = interleaved.count / channels, usable = min(2, channels)
        if loudness.count != usable { loudness = [Float](repeating: 0, count: usable) }
        for c in 0..<usable {
            var e: Float = 0
            interleaved.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + c, channels, &e, vDSP_Length(n)) }
            loudness[c] = max(e, loudness[c] * 0.98)
        }
        // Input 1 wins ties so the choice does not flutter.
        let c = usable == 2 && loudness[1] > loudness[0] * 1.5 ? 1 : 0
        return (0..<n).map { interleaved[$0 * channels + c] }
    }
}

/// Streaming YIN pitch detector covering the guitar's range.
public final class PitchDetector {
    public let sampleRate: Double
    public var noiseGate: Float = 0.0025
    private let window: Int, maxLag: Int, minLag: Int, hop: Int
    private var buffer: [Float] = []
    private var bufferTime = 0.0

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        window = Int(sampleRate * 0.023)
        maxLag = Int(sampleRate / 72)
        minLag = Int(sampleRate / 1_500)
        hop = Int(sampleRate * 0.010)
    }

    public func reset() { buffer.removeAll(keepingCapacity: true) }

    /// Feed samples whose first sample was captured at `time`; returns the finished analysis frames.
    public func process(_ samples: [Float], at time: Double) -> [PitchFrame] {
        // Follow the capture clock; a real gap discards stale audio.
        let expected = bufferTime + Double(buffer.count) / sampleRate
        if buffer.isEmpty || abs(expected - time) > 0.05 { buffer.removeAll(keepingCapacity: true); bufferTime = time }
        buffer += samples
        var out: [PitchFrame] = [], start = 0
        let need = window + maxLag + 1
        while buffer.count - start >= need {
            let (midi, rms) = buffer.withUnsafeBufferPointer { analyse($0.baseAddress! + start) }
            out.append(PitchFrame(time: bufferTime + (Double(start) + Double(need) / 2) / sampleRate, midi: midi, rms: rms))
            start += hop
        }
        buffer.removeFirst(start)
        bufferTime += Double(start) / sampleRate
        return out
    }

    private func analyse(_ x: UnsafePointer<Float>) -> (Double?, Float) {
        var rms: Float = 0
        vDSP_rmsqv(x, 1, &rms, vDSP_Length(window))
        guard rms > noiseGate else { return (nil, rms) }
        var d = [Float](repeating: 0, count: maxLag + 1), sum: Float = 0
        for lag in 1...maxLag {
            var e: Float = 0
            vDSP_distancesq(x, 1, x + lag, 1, &e, vDSP_Length(window))
            sum += e
            d[lag] = sum > 0 ? e * Float(lag) / sum : 1
        }
        var lag = minLag
        while lag < maxLag {
            if d[lag] < 0.18 {
                while lag + 1 < maxLag, d[lag + 1] < d[lag] { lag += 1 }
                let a = d[lag - 1], b = d[lag], c = d[lag + 1], den = a - 2 * b + c
                let shift = den > 0 ? Double((a - c) / (2 * den)) : 0
                return (69 + 12 * log2(sampleRate / (Double(lag) + shift) / 440), rms)
            }
            lag += 1
        }
        return (nil, rms)
    }
}
