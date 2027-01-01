import SoloCore
import SwiftUI

/// Tests and screenshots get throwaway settings, so they never touch the player's own progress.
let prefs: UserDefaults = CommandLine.arguments.contains { $0 == "--selftest" || $0 == "--screenshots" }
    ? { let n = "guitar-cheato-test-\(getpid())"; UserDefaults().removePersistentDomain(forName: n); return UserDefaults(suiteName: n)! }() : .standard

struct LibrarySong: Identifiable {
    let slug: String, song: Song, audio: URL?
    var id: String { slug }

    static func all() -> [LibrarySong] {
        let fm = FileManager.default
        let roots = [Bundle.main.resourceURL?.appendingPathComponent("songs"), URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("songs")]
        for root in roots.compactMap({ $0 }) {
            let found = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).compactMap { d -> LibrarySong? in
                guard let s = try? Song.load(d.appendingPathComponent("song.json")) else { return nil }
                let a = d.appendingPathComponent("audio.m4a")
                return LibrarySong(slug: d.lastPathComponent, song: s, audio: fm.fileExists(atPath: a.path) ? a : nil)
            }
            if !found.isEmpty { return found.sorted { $0.song.title < $1.song.title } }
        }
        return []
    }
}

/// Only the playhead moves 60 times a second; keeping it apart spares the rest of the UI.
final class Clock: ObservableObject { @Published var beat = 0.0 }

@MainActor
final class Coach: ObservableObject {
    enum Phase: Equatable { case idle, starting, playing, demo, countIn, yourTurn, result }

    let library = LibrarySong.all()
    let clock = Clock(), mic = Mic(), camera = Camera(), player = Player()

    @Published private(set) var current: LibrarySong
    @Published private(set) var phase = Phase.idle
    /// Selected riffs. Neighbours are joined and played as one; separate groups are played one after another.
    @Published private(set) var selection: IndexSet = [0]
    /// Which of those groups is up.
    @Published private(set) var part = 0
    /// Plain clicks add and remove riffs instead of replacing the selection.
    @Published var pickSeveral = false
    private var anchor = 0
    /// A stretch marked on the tab. While set it is what gets played, and `selection` holds the riffs it touches.
    @Published private(set) var region: Riff?
    @Published private(set) var result: RiffResult?
    @Published private(set) var attempts = 0
    @Published private(set) var streak = 0
    @Published private(set) var best: [String: Double] = [:]
    @Published var message: String?
    @Published private(set) var practicing = false

    @Published var speed: Double { didSet { guard speed != oldValue else { return }; save(speed, "speed"); speedChanged() } }
    @Published var stopAfterRiff: Bool { didSet { save(stopAfterRiff, "stopAfterRiff"); if phase == .playing { restartFromHere() } } }
    /// Play and practice stay on the selected section until the player stops them.
    @Published var loop: Bool { didSet { save(loop, "repeatSection"); if phase == .playing { restartFromHere() } } }
    /// How the player's own guitar is tuned, in semitones from standard E. Songs are shifted to fit it.
    @Published var guitarTuning: Int { didSet { save(guitarTuning, "guitarTuning"); tuningHint = nil; if phase != .idle { stop() } } }
    /// Set when a try only makes sense on a guitar tuned differently from the setting.
    @Published private(set) var tuningHint: Int?
    @Published var passMark: Double { didSet { save(passMark, "passMark") } }
    @Published var passesNeeded: Int { didSet { save(passesNeeded, "passesNeeded") } }
    @Published var demoEveryTime: Bool { didSet { save(demoEveryTime, "demoEveryTime") } }
    @Published var synthVolume: Double { didSet { save(synthVolume, "synthVolume"); player.synthVolume = Float(synthVolume) } }
    @Published var lessonVolume: Double { didSet { save(lessonVolume, "lessonVolume"); player.lessonVolume = Float(lessonVolume) } }
    @Published var clickVolume: Double { didSet { save(clickVolume, "clickVolume"); player.clickVolume = Float(clickVolume) } }

    var song: Song { current.song }
    var songTuning: Int { song.standardOffset }
    var transpose: Int { guitarTuning - songTuning }
    var groups: [ClosedRange<Int>] { selection.rangeView.map { $0.lowerBound...($0.upperBound - 1) } }
    var group: ClosedRange<Int> { let g = groups; return g[min(part, g.count - 1)] }
    var range: Riff {
        if let region { return region }
        let a = song.riffs[group.lowerBound], b = song.riffs[group.upperBound]
        return Riff(name: group.count == 1 ? a.name : "\(a.name) → \(b.name)", start: a.start, end: b.end)
    }

    private(set) var riffStart = 0.0          // host time at which `playFrom` is heard
    private var playFrom = 0.0, playTo = 0.0
    private var heard: [PitchFrame] = [], seen: [HandFrame] = []
    private var silentTries = 0
    /// Self-test only: stands in for the microphone.
    var simulatedPlaying: ((Riff, Double) -> [PitchFrame])?
    private var timer: Timer?
    private var pending: DispatchWorkItem?

    init?() {
        guard let first = library.first else { return nil }
        let d = prefs
        func get<T>(_ k: String, _ v: T) -> T { d.object(forKey: k) as? T ?? v }
        current = library.first { $0.slug == d.string(forKey: "song") } ?? first
        speed = get("speed", 0.6); stopAfterRiff = get("stopAfterRiff", true); loop = get("repeatSection", true)
        guitarTuning = get("guitarTuning", 0); passMark = get("passMark", 0.8); passesNeeded = get("passesNeeded", 1)
        demoEveryTime = get("demoEveryTime", true)
        synthVolume = get("synthVolume", 0.8); lessonVolume = get("lessonVolume", 0.6); clickVolume = get("clickVolume", 0.6)
        player.synthVolume = Float(synthVolume); player.lessonVolume = Float(lessonVolume); player.clickVolume = Float(clickVolume)
        player.setLesson(current.audio)
        loadProgress()
        player.onInterrupted = { [weak self] in MainActor.assumeIsolated { self?.stop(); self?.message = "Audio output changed. Press play to continue." } }
        mic.onFrames = { [weak self] f in MainActor.assumeIsolated { if self?.phase == .yourTurn || self?.phase == .countIn { self?.heard += f } } }
        camera.onHand = { [weak self] f in MainActor.assumeIsolated { if self?.phase == .yourTurn || self?.phase == .countIn { self?.seen.append(f) } } }
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func save(_ v: Any, _ k: String) { prefs.set(v, forKey: k) }

    // MARK: Song and riff selection

    func open(_ s: LibrarySong) {
        stop(); current = s; save(s.slug, "song"); player.setLesson(s.audio)
        region = nil; selection = [0]; part = 0; anchor = 0; clock.beat = 0; result = nil; loadProgress()
    }

    func select(_ i: Int) {
        let i = min(max(0, i), song.riffs.count - 1)
        anchor = i
        resuming { region = nil; selection = [i]; part = 0 }
    }

    /// Practises any stretch of the tab. The ends snap to whole notes.
    func setRegion(from a: Double, to b: Double) {
        guard let r = song.region(from: a, to: b) else { message = "There are no notes to play there."; return }
        if r == region { return }
        resuming {
            region = r; part = 0
            selection = IndexSet(song.riffs.indices.filter { song.riffs[$0].end > r.start + 1e-3 && song.riffs[$0].start < r.end - 1e-3 })
            anchor = selection.first!
        }
    }
    func startRegionHere() {
        let here = clock.beat
        setRegion(from: here, to: here < range.end - 0.1 ? range.end - 0.1 : here)
    }
    func endRegionHere() { setRegion(from: range.start, to: max(range.start, clock.beat)) }

    /// Adds riff `i`, or takes it out again. The last one stays.
    func toggleSelected(_ i: Int) {
        if region != nil { select(i); return }
        var s = selection
        if s.contains(i) { s.remove(i) } else { s.insert(i) }
        anchor = i
        if !s.isEmpty { change(to: s) }
    }

    /// Adds everything from the last clicked riff through `i`.
    func selectThrough(_ i: Int) {
        if region != nil { select(i); return }
        change(to: selection.union(IndexSet(integersIn: min(anchor, i)...max(anchor, i))))
    }

    /// Changes the selection without interrupting the group that is being played, if that one stays as it is.
    private func change(to s: IndexSet) {
        let old = group
        let at = { (gs: [ClosedRange<Int>]) in gs.firstIndex { $0.overlaps(old) } ?? 0 }
        let new = s.rangeView.map { $0.lowerBound...($0.upperBound - 1) }
        let keeps = new[at(new)] == old && (loop || stopAfterRiff || practicing || phase == .idle)
        if keeps { selection = s; part = at(new) } else { resuming { selection = s; part = at(new) } }
    }

    /// Applies a change of riff and carries on with whatever was going on.
    private func resuming(_ change: () -> Void) {
        let wasPracticing = practicing, wasPlaying = !practicing && (phase == .playing || phase == .starting)
        stop(); change(); rewind()
        if wasPracticing { practice() } else if wasPlaying { play(from: range.start) }
    }
    private func rewind() { clock.beat = range.start; result = nil; attempts = 0; streak = 0; silentTries = 0 }
    private func go(toPart p: Int) { resuming { part = (p + groups.count) % groups.count } }

    /// With several groups selected, next and previous step through those.
    func next() { if groups.count > 1 { go(toPart: part + 1) } else { select(group.upperBound + 1) } }
    func previous() {
        if clock.beat - range.start > 1, phase == .playing { play(from: range.start) }
        else if groups.count > 1 { go(toPart: part - 1) } else { select(group.lowerBound - 1) }
    }

    // MARK: Transport

    var atEnd: Bool { clock.beat >= range.end - 1e-3 }

    func toggle() {
        if practicing || phase != .idle { let b = clock.beat; stop(); clock.beat = b; return }
        if atEnd, !loop, region == nil, groups.count > 1 || group.upperBound + 1 < song.riffs.count { next() }
        play(from: atEnd ? range.start : max(clock.beat, range.start))
    }
    func replay() { if practicing { stop(); practice() } else { play(from: range.start) } }

    func stop() {
        pending?.cancel(); player.stop(); phase = .idle; practicing = false
    }

    private func play(from beat: Double) {
        message = nil; result = nil; practicing = false
        begin(from: beat, to: stopAfterRiff || loop || region != nil || groups.count > 1 ? range.end : song.totalBeats, countIn: 0, guitar: true, click: false, then: .playing)
    }

    private func begin(from a: Double, to b: Double, countIn: Int, guitar: Bool, click: Bool, then p: Phase) {
        phase = .starting; playFrom = a; playTo = b; clock.beat = a
        player.play(.init(song: song, start: a, end: b, speed: speed, transpose: transpose, countIn: countIn, guitar: guitar, click: click)) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch r {
                case .success(let t): self.riffStart = t; self.phase = p
                case .failure(let e): self.stop(); self.message = "Could not start audio: \(e.localizedDescription)"
                }
            }
        }
    }

    private func restartFromHere() { play(from: min(clock.beat, range.end - 0.01)) }
    private func speedChanged() {
        if practicing { stop(); practice() } else if phase == .playing { restartFromHere() }
    }

    // MARK: Practice: hear it, play it, get graded, repeat until it is right

    func practice() {
        message = nil; result = nil; tuningHint = nil; practicing = true; silentTries = 0
        if mic.status != .running, simulatedPlaying == nil { mic.start() }
        demo()
    }

    private func demo() { begin(from: range.start, to: range.end, countIn: 0, guitar: true, click: false, then: .demo) }

    private func yourTurn() {
        if mic.status == .denied {
            stop(); message = "I need the microphone to hear you. Allow it in System Settings › Privacy & Security › Microphone."; return
        }
        heard = []; seen = []
        begin(from: range.start, to: range.end, countIn: song.beatsPerBar, guitar: false, click: true, then: .countIn)
    }

    private func finishTry() {
        let shift = riffStart
        if let sim = simulatedPlaying { heard = sim(range, speed).map { PitchFrame(time: $0.time + shift, midi: $0.midi, rms: $0.rms) } }
        let frames = heard.map { PitchFrame(time: $0.time - shift, midi: $0.midi, rms: $0.rms) }
        let g = RiffGrader(song: song, riff: range, speed: speed, transpose: transpose)
            .grade(frames, hand: seen.map { HandFrame(time: $0.time - shift, frets: $0.frets) })
        phase = .result; result = g; attempts += 1
        tuningHint = RiffGrader(song: song, riff: range, speed: speed, transpose: transpose)
            .tuningMismatch(frames, score: g.score).map { guitarTuning + $0 }
        if heard.allSatisfy({ $0.midi == nil }) {
            silentTries += 1
            if silentTries >= 2, loop {
                message = "I can't hear any notes. Check the microphone choice and level. I'll keep repeating until you stop me."
            } else if silentTries >= 2 {
                stop(); result = g
                message = "I didn't hear any notes twice in a row. Check the microphone choice and level, then press Practice."
                return
            }
        } else { silentTries = 0; message = nil }

        let ok = g.passed(threshold: passMark)
        streak = ok ? streak + 1 : 0
        // Joined riffs are each credited with their own part; a custom region only with riffs it covers.
        for i in group where song.riffs[i].start >= range.start - 1e-3 && song.riffs[i].end <= range.end + 1e-3 {
            let r = song.riffs[i]
            let part = zip(g.notes, g.verdicts).filter { $0.0.beat >= r.start - 1e-3 && $0.0.beat < r.end - 1e-3 && $0.1 != .skipped }
            let s = part.reduce(0.0) { a, x in if case .hit = x.1 { a + 1 } else if case .bendOff = x.1 { a + 0.5 } else { a } } / Double(max(1, part.count))
            if ok { best[r.name] = max(best[r.name] ?? 0, s) }
        }
        if ok { save(best, "progress/\(current.slug)") }
        after(ok ? 2.0 : 2.8) { [self] in
            if ok, groups.count > 1, loop || (streak >= passesNeeded && part + 1 < groups.count) {
                go(toPart: part + 1)
            } else if ok, !loop, streak >= passesNeeded {
                if region != nil { stop(); message = "You've got this region. Practice goes again."; return }
                guard group.upperBound + 1 < song.riffs.count else { stop(); message = "That was the last riff. You've played the whole solo!"; return }
                select(group.upperBound + 1)
            } else if demoEveryTime && !ok { demo() } else { yourTurn() }
        }
    }

    private func after(_ s: Double, _ f: @escaping () -> Void) {
        pending?.cancel()
        let w = DispatchWorkItem(block: f); pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    private func loadProgress() { best = prefs.dictionary(forKey: "progress/\(current.slug)") as? [String: Double] ?? [:] }

    var countdown: Int { max(1, Int((range.start - clock.beat).rounded(.up))) }

    private func tick() {
        guard [.playing, .demo, .countIn, .yourTurn].contains(phase) else { return }
        let beat = playFrom + (hostNow() - riffStart) / song.secondsPerBeat * speed
        clock.beat = min(phase == .countIn ? beat : max(beat, playFrom), playTo)
        switch phase {
        case .countIn where beat >= playFrom: phase = .yourTurn
        case .playing:
            if beat >= playTo {
                if groups.count > 1, loop || (!stopAfterRiff && part + 1 < groups.count) { go(toPart: part + 1) }
                else if loop { play(from: range.start) } else { player.stop(); phase = .idle }
            } else if !stopAfterRiff, !loop, groups.count == 1, let i = song.riffs.lastIndex(where: { $0.start <= beat }), !selection.contains(i) {
                selection = [i]; anchor = i
            }
        case .demo where beat >= playTo: yourTurn()
        // Leave a moment for the last note and the input latency.
        case .yourTurn where hostNow() >= riffStart + (playTo - playFrom) * song.secondsPerBeat / speed + 0.4: finishTry()
        default: break
        }
    }

    /// Fills in a graded attempt for documentation screenshots.
    func stage(beat: Double, riff: Int, also: [Int] = [], region q: Riff? = nil, result r: RiffResult?, phase p: Phase) {
        timer?.invalidate()
        region = q; selection = IndexSet([riff] + also); part = 0; pickSeveral = !also.isEmpty; clock.beat = beat; streak = passesNeeded; result = r; phase = p; practicing = r != nil; attempts = r == nil ? 0 : 3
    }
}
