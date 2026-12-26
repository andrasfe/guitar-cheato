import AVFoundation
import CoreImage
import SoloCore

// Developer tool:
//   cheato render <song.json> <out.wav> [speed]          synth guitar track
//   cheato grade  <song.json> <riff#> <speed> <in.wav>    grade a recording of one riff
//   cheato hand   <song.json> <video> <x@17> <x@9> <yLow> <yHigh> <from> <to>
//                 compare tracked fingertips with the tab on lesson footage
let args = CommandLine.arguments
guard args.count > 3, let song = try? Song.load(URL(fileURLWithPath: args[2])) else {
    print("usage: cheato render|grade|hand <song.json> ..."); exit(2)
}

func write(_ s: [Float], _ path: String) throws {
    let f = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(s.count))!
    b.frameLength = b.frameCapacity
    s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
    try AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: f.settings).write(from: b)
}

switch args[1] {
case "render":
    let speed = args.count > 4 ? Double(args[4])! : 1
    try write(GuitarSynth.render(song, from: 0, to: song.totalBeats, speed: speed), args[3])
case "grade":
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[5]))
    let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: b)
    let s = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    let frames = PitchDetector(sampleRate: file.processingFormat.sampleRate).process(s, at: 0)
    let g = RiffGrader(song: song, riff: song.riffs[Int(args[3])! - 1], speed: Double(args[4])!).grade(frames)
    print("score \(Int(g.score * 100))%  timing ±\(Int(g.timingMs)) ms")
    for (n, v) in zip(g.notes, g.verdicts) { print("  beat \(n.beat) string \(n.string) fret \(n.fret): \(v)") }
case "hand":
    let v = args[4...].compactMap(Double.init)   // x of fret wires 17 and 9, y of the outer strings, time range
    let b = (v[1] - v[0]) / (pow(2, -9.0 / 12) - pow(2, -17.0 / 12)), bridge = v[0] - b * pow(2, -17.0 / 12)
    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: args[3])))
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
    let done = DispatchSemaphore(value: 0)
    Task {
        let tracker = HandTracker(followNeck: false)
        var width = 0.0, tally: [Int: Int] = [:], seen = 0, total = 0, t = v[4]
        while t < v[5] {
            defer { t += 0.2 }
            guard let im = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { continue }
            if width == 0 {
                width = Double(im.width)
                tracker.setNeck(Neck(corners: [(bridge + b, v[2]), (bridge + b, v[3]), (bridge, v[3]), (bridge, v[2])]
                    .map { CGPoint(x: $0.0 / width, y: $0.1 / width) }))
            }
            let beat = (t - song.audioOffset) / song.secondsPerBeat
            guard let n = song.notes.last(where: { $0.beat <= beat && $0.end > beat && !$0.muted }) else { continue }
            total += 1
            let r = tracker.process(CIImage(cgImage: im))
            guard !r.frets.isEmpty else { continue }
            seen += 1
            for shift in -8...8 where r.frets.contains(where: { abs($0 - (Double(n.fret + shift) - 0.5)) <= 1.6 }) { tally[shift, default: 0] += 1 }
        }
        print("hand on neck in \(seen)/\(total) frames; share of frames that agree if the tab were shifted by N frets:")
        print((-8...8).map { "\($0):\(Int(100 * Double(tally[$0] ?? 0) / Double(max(1, seen))))%" }.joined(separator: " "))
        done.signal()
    }
    done.wait()
default: print("unknown command")
}
