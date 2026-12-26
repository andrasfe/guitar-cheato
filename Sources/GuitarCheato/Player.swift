import AVFoundation
import SoloCore

func hostNow() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

/// Plays the synth guitar, the lesson audio and the click on one shared clock.
final class Player {
    struct Request {
        var song: Song
        var start: Double, end: Double
        var speed: Double
        var transpose: Int
        var countIn: Int
        var guitar: Bool
        var click: Bool
    }

    private let engine = AVAudioEngine()
    private let synth = AVAudioPlayerNode(), lesson = AVAudioPlayerNode(), click = AVAudioPlayerNode()
    private let stretch = AVAudioUnitTimePitch()
    private let mono = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private let queue = DispatchQueue(label: "synth", qos: .userInitiated)
    private var lessonFile: AVAudioFile?
    private var generation = 0
    var onInterrupted: (() -> Void)?

    var synthVolume: Float = 0.8 { didSet { synth.volume = synthVolume } }
    var lessonVolume: Float = 0.6 { didSet { lesson.volume = lessonVolume } }
    var clickVolume: Float = 0.6 { didSet { click.volume = clickVolume } }

    func muteOutput() { engine.mainMixerNode.outputVolume = 0 }
    var outputLatency: Double { engine.outputNode.presentationLatency }

    /// Self-test only: hear what the guitar and lesson tracks put out, without the speakers.
    func tap(_ handler: @escaping (_ lesson: Bool, _ samples: [Float], _ hostTime: Double, _ sampleRate: Double) -> Void) {
        for (node, isLesson) in [(synth as AVAudioNode, false), (stretch, true)] {
            node.installTap(onBus: 0, bufferSize: 2048, format: nil) { b, t in
                guard t.isHostTimeValid, let d = b.floatChannelData else { return }
                handler(isLesson, Array(UnsafeBufferPointer(start: d[0], count: Int(b.frameLength))), AVAudioTime.seconds(forHostTime: t.hostTime), b.format.sampleRate)
            }
        }
    }

    init() {
        for n in [synth, lesson, click, stretch] as [AVAudioNode] { engine.attach(n) }
        engine.connect(synth, to: engine.mainMixerNode, format: mono)
        engine.connect(click, to: engine.mainMixerNode, format: mono)
        engine.connect(stretch, to: engine.mainMixerNode, format: nil)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.stop(); self?.onInterrupted?()
        }
    }

    func setLesson(_ url: URL?) {
        stop()
        lessonFile = url.flatMap { try? AVAudioFile(forReading: $0) }
        if let f = lessonFile { engine.connect(lesson, to: stretch, format: f.processingFormat) }
    }

    func stop() {
        generation += 1
        for n in [synth, lesson, click] { n.stop() }
    }

    /// Starts playback and reports the host time (seconds) at which `start` is heard.
    func play(_ r: Request, started: @escaping (Result<Double, Error>) -> Void) {
        stop()
        let token = generation
        let riffs = r.song.riffs
        // Render riff by riff: the first before starting, the rest while it plays.
        var cuts = [r.start] + riffs.map(\.start).filter { $0 > r.start + 1e-3 && $0 < r.end - 1e-3 } + [r.end]
        cuts.sort()
        let spb = r.song.secondsPerBeat / r.speed
        queue.async { [self] in
            let render = { (i: Int) in GuitarSynth.render(r.song, from: cuts[i], to: cuts[i + 1], speed: r.speed, transpose: r.transpose) }
            let first = r.guitar ? render(0) : []
            let ticks = Self.clicks(r, spb: spb)
            DispatchQueue.main.async { [self] in
                guard token == generation else { return }
                do { if !engine.isRunning { try engine.start() } } catch { started(.failure(error)); return }
                let t0 = hostNow() + 0.2, tRiff = t0 + Double(r.countIn) * spb
                let at = { (s: Double) in AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: s)) }
                click.volume = clickVolume; synth.volume = synthVolume; lesson.volume = lessonVolume
                if let b = buffer(ticks) { click.scheduleBuffer(b); click.play(at: at(t0)) }
                if r.guitar {
                    if let b = buffer(first) { synth.scheduleBuffer(b) }
                    synth.play(at: at(tRiff))
                    startLesson(r, at: tRiff, spb: spb)
                    if cuts.count > 2 { queue.async { self.renderRest(1, cuts, token, render) } }
                }
                started(.success(tRiff + engine.outputNode.presentationLatency))
            }
        }
    }

    private func renderRest(_ i: Int, _ cuts: [Double], _ token: Int, _ render: @escaping (Int) -> [Float]) {
        guard i < cuts.count - 1 else { return }
        let s = render(i)
        DispatchQueue.main.async { [self] in
            guard token == generation else { return }
            if let b = buffer(s) { synth.scheduleBuffer(b) }
            queue.async { self.renderRest(i + 1, cuts, token, render) }
        }
    }

    private func startLesson(_ r: Request, at tRiff: Double, spb: Double) {
        guard let f = lessonFile else { return }
        stretch.rate = Float(r.speed); stretch.pitch = Float(r.transpose * 100)
        let sr = f.processingFormat.sampleRate
        var from = r.song.audioOffset + r.start * r.song.secondsPerBeat, when = tRiff - stretch.latency
        if from < 0 { when += -from / r.speed; from = 0 }   // the recording begins inside the first note
        let to = min(Double(f.length) / sr, r.song.audioOffset + r.end * r.song.secondsPerBeat)
        guard to > from else { return }
        lesson.scheduleSegment(f, startingFrame: AVAudioFramePosition(from * sr), frameCount: AVAudioFrameCount((to - from) * sr), at: nil)
        lesson.play(at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: when)))
    }

    private static func clicks(_ r: Request, spb: Double) -> [Float] {
        let sr = 44_100.0, total = Double(r.countIn) + (r.click ? r.end - r.start : 0)
        guard total > 0 else { return [] }
        var out = [Float](repeating: 0, count: Int(total * spb * sr) + 4_000)
        // Clicks sit on real beats, so a riff that starts off the beat is still counted correctly.
        var beat = (r.start - Double(r.countIn)).rounded(.up)
        while beat < r.start - Double(r.countIn) + total - 1e-6 {
            let i0 = Int((beat - r.start + Double(r.countIn)) * spb * sr)
            let accent = Int(beat.rounded()) % r.song.beatsPerBar == 0
            for i in 0..<2_200 where i0 + i < out.count {
                let t = Double(i) / sr
                out[i0 + i] += Float(sin(2 * .pi * (accent ? 2_600 : 1_900) * t) * exp(-t * 160) * 0.8)
            }
            beat += 1
        }
        return out
    }

    private func buffer(_ s: [Float]) -> AVAudioPCMBuffer? {
        guard !s.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(s.count)) else { return nil }
        b.frameLength = b.frameCapacity
        s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
        return b
    }
}
