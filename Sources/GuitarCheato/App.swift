import SoloCore
import SwiftUI

@main
struct GuitarCheatoApp: App {
    @StateObject private var box = Box()
    final class Box: ObservableObject { let coach = MainActor.assumeIsolated { Coach() } }

    init() {
        if let i = CommandLine.arguments.firstIndex(of: "--screenshots"), i + 1 < CommandLine.arguments.count {
            let dir = CommandLine.arguments[i + 1]
            DispatchQueue.main.async { MainActor.assumeIsolated { Screenshots.write(to: dir) } }
        }
    }

    private static let selfTest = CommandLine.arguments.contains("--selftest")

    var body: some Scene {
        WindowGroup("Guitar Cheato") {
            if let c = box.coach {
                let _ = Self.selfTest ? SelfTest.start(c) : ()
                MainView(coach: c, camera: c.camera).frame(minWidth: 1180, minHeight: 800)
            } else {
                Text("No songs found. Run ./build.sh from the project folder.").frame(width: 500, height: 200)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

struct MainView: View {
    @ObservedObject var coach: Coach
    @ObservedObject var camera: Camera
    @AppStorage("playerView", store: prefs) private var playerView = false
    @State private var marking = false

    private var verdicts: [Note: NoteVerdict] {
        guard let r = coach.result else { return [:] }
        return Dictionary(zip(r.notes, r.verdicts), uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    TabStrip(song: coach.song, range: coach.range, verdicts: verdicts, clock: coach.clock, onSeek: { b in
                        if let i = coach.song.riffs.lastIndex(where: { $0.start <= max(0, b) }) { coach.select(i) }
                    }, onRegion: { coach.setRegion(from: $0, to: $1) })
                    .frame(height: 250).background(Ink.panel).clipShape(RoundedRectangle(cornerRadius: 12))
                    Fretboard(song: coach.song, range: coach.range, verdicts: verdicts, playerView: playerView,
                              fingers: camera.reading?.frets ?? [], clock: coach.clock)
                        .frame(minHeight: 230, maxHeight: 330)
                        .background(Ink.panel).clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .center) { Countdown(coach: coach, clock: coach.clock) }
                    StatusLine(coach: coach)
                    Spacer(minLength: 0)
                }
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        CameraPanel(camera: camera, marking: $marking)
                        MicPanel(coach: coach, mic: coach.mic)
                        SettingsPanel(coach: coach, playerView: $playerView)
                    }
                }.frame(width: 300)
            }
            RiffRow(coach: coach)
            Transport(coach: coach)
        }
        .padding(EdgeInsets(top: 30, leading: 18, bottom: 16, trailing: 18))
        .background(Ink.bg).foregroundStyle(Ink.text).tint(Ink.amber)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $marking) { NeckMarker(camera: camera) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(coach.song.title).font(.system(size: 24, weight: .bold))
            Text(coach.song.artist).font(.system(size: 15)).foregroundStyle(Ink.dim)
            Spacer()
            if coach.library.count > 1 {
                Menu("Songs") { ForEach(coach.library) { s in Button(s.song.title) { coach.open(s) } } }.fixedSize()
            }
            Text("\(coach.song.riffs.filter { coach.best[$0.name] != nil }.count) of \(coach.song.riffs.count) riffs learned")
                .font(.system(size: 13).monospacedDigit()).foregroundStyle(Ink.dim)
        }
    }
}

struct Countdown: View {
    @ObservedObject var coach: Coach
    @ObservedObject var clock: Clock
    var body: some View {
        if coach.phase == .countIn {
            Text("\(coach.countdown)").font(.system(size: 110, weight: .heavy).monospacedDigit()).foregroundStyle(Ink.amber)
                .shadow(color: .black.opacity(0.8), radius: 14)
        }
    }
}

struct StatusLine: View {
    @ObservedObject var coach: Coach
    var body: some View {
        HStack(spacing: 14) {
            Circle().fill(color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                    if coach.groups.count > 1 { Text("part \(coach.part + 1) of \(coach.groups.count)").font(.system(size: 13)).foregroundStyle(Ink.dim) }
                }
                Text(detail).font(.system(size: 13)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let r = coach.result {
                Text("\(Int((r.score * 100).rounded()))%").font(.system(size: 34, weight: .bold).monospacedDigit()).foregroundStyle(color)
            }
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
        .background(Ink.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private var passed: Bool { coach.result?.passed(threshold: coach.passMark) ?? false }
    private var color: Color {
        if coach.result != nil { return passed ? Ink.good : Ink.bad }
        switch coach.phase { case .yourTurn, .countIn: return Ink.good; case .playing, .demo: return Ink.amber; default: return Ink.dim }
    }
    private var title: String {
        if coach.result != nil {
            if passed, coach.loop { return "Got it!" + (coach.streak > 1 ? " \(coach.streak) in a row" : "") }
            if passed { return coach.streak < coach.passesNeeded ? "Got it. \(coach.passesNeeded - coach.streak) more in a row" : "Got it!" }
            return "Not yet. Let's repeat it" + (coach.attempts > 1 ? " (try \(coach.attempts))" : "")
        }
        switch coach.phase {
        case .demo: return "Listen: \(coach.range.name)"
        case .countIn: return "Get ready"
        case .yourTurn: return "Your turn"
        default: return coach.range.name
        }
    }
    private var detail: String {
        if let m = coach.message { return m }
        if let r = coach.result { return feedback(r) }
        switch coach.phase {
        case .demo: return "You play it next."
        case .countIn, .yourTurn: return "Play along with the clicks. I'm listening."
        case .playing: return coach.loop ? "Repeats until you press Space. R starts it over." : "Space pauses, R replays this riff."
        default: return coach.atEnd && !coach.loop ? "R replays it, Space moves on to the next riff." : "Space plays it. Press Practice to have me check your playing."
        }
    }

    private func feedback(_ r: RiffResult) -> String {
        if let t = coach.tuningHint { return "Right riff, but your guitar sounds tuned to \(tuningTitle(t)). Change My guitar under Sound and try again." }
        var out: [String] = []
        let bad = zip(r.notes, r.verdicts).compactMap { n, v -> String? in
            let at = "bar \(Int(n.beat) / coach.song.beatsPerBar + 1), fret \(n.fret)"
            switch v {
            case .bendOff(let c): return c < 0 ? "\(at): bend \(-c) cents higher" : "\(at): bent \(c) cents too far"
            case .wrong(let h): return "\(at): heard \(noteName(h)), wanted \(noteName(Int(coach.song.pitch(n, at: 0)) + coach.transpose))"
            case .missed: return "\(at): didn't hear it"
            default: return nil
            }
        }
        out += bad.prefix(3)
        if bad.count > 3 { out.append("and \(bad.count - 3) more, marked on the tab") }
        if let h = r.hand, h.score < 0.6 { out.append(String(format: "hand is about %.0f frets too %@", abs(h.offset).rounded(.up), h.offset > 0 ? "high" : "low")) }
        if r.hand == nil, coach.camera.neck != nil { out.append("camera didn't see your hand well enough, so I judged by ear") }
        return out.isEmpty ? "Every note in place, timing within \(Int(r.timingMs)) ms." : out.joined(separator: "  ·  ")
    }
}

struct MicPanel: View {
    @ObservedObject var coach: Coach
    @ObservedObject var mic: Mic
    var body: some View {
        Panel(title: "Microphone: notes, bends, timing") {
            HStack {
                if let m = mic.heard {
                    let n = Int(m.rounded()), c = Int(((m - Double(n)) * 100).rounded())
                    Text(noteName(n)).font(.system(size: 28, weight: .bold)).frame(width: 52, alignment: .leading)
                    VStack(alignment: .leading, spacing: 5) {
                        GeometryReader { g in
                            Capsule().fill(Ink.line).frame(height: 4).frame(maxHeight: .infinity)
                            Rectangle().fill(Ink.dim).frame(width: 1.5).position(x: g.size.width / 2, y: 7)
                            Circle().fill(abs(c) < 10 ? Ink.good : Ink.amber).frame(width: 10, height: 10).position(x: g.size.width * (0.5 + Double(c) / 100), y: 7)
                        }.frame(height: 14)
                        Text(c == 0 ? "in tune" : "\(abs(c)) cents \(c < 0 ? "flat" : "sharp")").font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.dim)
                    }
                } else {
                    Text(note).font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(minHeight: 36)
            if mic.status == .running { ProgressView(value: min(1, Double(mic.level) * 6)).controlSize(.small) }
            else { Button("Turn on microphone") { mic.start() } }
            Picker("Input", selection: $mic.deviceID) { ForEach(mic.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) } }.labelsHidden()
        }
    }
    private var note: String {
        switch mic.status {
        case .running: "Listening. Play a string to check your tuning."
        case .denied: "Microphone access is off. Allow it in System Settings › Privacy & Security."
        case .noDevice: "No microphone found."
        case .failed(let e): e
        case .off: "Turns on when you press Practice."
        }
    }
}

struct SettingsPanel: View {
    @ObservedObject var coach: Coach
    @Binding var playerView: Bool
    var body: some View {
        Panel(title: "Sound") {
            level("Guitar guide", $coach.synthVolume)
            if coach.current.audio != nil { level("Lesson audio", $coach.lessonVolume) }
            level("Click", $coach.clickVolume)
            Picker("My guitar", selection: $coach.guitarTuning) {
                ForEach([1, 0, -1, -2, -3], id: \.self) { Text(tuningTitle($0)).tag($0) }
            }.font(.system(size: 12))
            Text(coach.transpose == 0 ? "Same tuning as the recording."
                 : "Recorded in \(tuningTitle(coach.songTuning)). I've shifted the sound to your guitar, so play the frets as shown.")
                .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
        }
        Panel(title: "Practice") {
            Picker("Pass at", selection: $coach.passMark) { Text("65%").tag(0.65); Text("80%").tag(0.8); Text("90%").tag(0.9) }
            Picker("In a row", selection: $coach.passesNeeded) { Text("once").tag(1); Text("twice").tag(2); Text("3 times").tag(3) }.disabled(coach.loop)
            Toggle("Play it to me again after a miss", isOn: $coach.demoEveryTime)
            Toggle("Fretboard from player's view", isOn: $playerView)
        }.font(.system(size: 12))
    }
    private func level(_ name: String, _ v: Binding<Double>) -> some View {
        HStack { Text(name).font(.system(size: 12)).frame(width: 84, alignment: .leading); Slider(value: v, in: 0...1).controlSize(.small) }
    }
}

struct RiffRow: View {
    @ObservedObject var coach: Coach
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Toggle("Select several", isOn: $coach.pickSeveral).toggleStyle(.checkbox)
                Text(hint).foregroundStyle(Ink.dim)
            }.font(.system(size: 12))
            chips
        }
    }

    private var hint: String {
        if coach.region != nil { return "Practising a custom region. Pull its ends on the tab to adjust it, or click a section to leave it." }
        let n = coach.selection.count
        if n > 1 { return "\(n) sections selected. " + (coach.pickSeveral ? "Click to add or remove." : "Click one to go back to just that.") }
        return coach.pickSeveral ? "Click every section you want to practise together." : "or ⌘-click to add a section, ⇧-click to add all up to it. For a custom region, drag across the tab."
    }

    private func click(_ i: Int) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.shift) { coach.selectThrough(i) }
        else if coach.pickSeveral || keys.contains(.command) { coach.toggleSelected(i) }
        else { coach.select(i) }
    }

    private var chips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(coach.song.riffs.indices, id: \.self) { i in
                        let r = coach.song.riffs[i], on = coach.region == nil && coach.group.contains(i), waiting = coach.region == nil && !on && coach.selection.contains(i), done = coach.best[r.name] != nil
                        Button { click(i) } label: {
                            HStack(spacing: 6) {
                                if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(on ? Ink.bg : Ink.good) }
                                else { Text("\(i + 1)").font(.system(size: 11).monospacedDigit()).foregroundStyle(on ? Ink.bg.opacity(0.7) : Ink.dim) }
                                Text(r.name).font(.system(size: 12, weight: .medium))
                            }
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .foregroundStyle(on ? Ink.bg : Ink.text)
                            .background(on ? Ink.amber : Ink.panel, in: RoundedRectangle(cornerRadius: 8))
                            .overlay { if waiting { RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.amber, lineWidth: 1.5) } }
                        }
                        .buttonStyle(.plain).id(i).help("Bar \(Int(r.start) / coach.song.beatsPerBar + 1)")
                    }
                }
            }
            .onChange(of: coach.group.lowerBound) { _, i in withAnimation { proxy.scrollTo(i, anchor: .center) } }
        }
    }
}

struct Transport: View {
    @ObservedObject var coach: Coach
    private var busy: Bool { coach.phase != .idle }
    var body: some View {
        HStack(spacing: 12) {
            icon("backward.end.fill", "Previous riff (←)") { coach.previous() }.keyboardShortcut(.leftArrow, modifiers: [])
            Button { coach.toggle() } label: { Image(systemName: busy ? "pause.fill" : "play.fill").font(.system(size: 20)).frame(width: 52, height: 42).background(Ink.panel, in: RoundedRectangle(cornerRadius: 10)) }
                .buttonStyle(.plain).keyboardShortcut(.space, modifiers: []).help("Play or pause (Space)")
            icon("forward.end.fill", "Next riff (→)") { coach.next() }.keyboardShortcut(.rightArrow, modifiers: [])
            icon("arrow.counterclockwise", "Replay this riff (R)") { coach.replay() }.keyboardShortcut("r", modifiers: [])
            Button { coach.practicing ? coach.stop() : coach.practice() } label: {
                Text(coach.practicing ? "Stop practice" : "Practice").font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 20).frame(height: 42).foregroundStyle(Ink.bg)
                    .background(coach.practicing ? Ink.good : Ink.amber, in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).keyboardShortcut("p", modifiers: []).help("Hear it, play it, get graded, repeat (P)")
            Divider().frame(height: 26)
            Toggle("Stop after each riff", isOn: $coach.stopAfterRiff).disabled(coach.loop)
            Toggle("Repeat until I stop", isOn: $coach.loop).help("Play and Practice stay on the selected section. Untick to move on to the next riff.")
            Spacer()
            HStack(spacing: 4) {
                ForEach([0.25, 0.5, 0.75, 1.0], id: \.self) { s in
                    Button("\(Int(s * 100))") { coach.speed = s }.buttonStyle(.plain).font(.system(size: 12, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .foregroundStyle(coach.speed == s ? Ink.bg : Ink.dim).background(coach.speed == s ? Ink.amber : Ink.panel, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            SpeedSlider(coach: coach)
        }
        .font(.system(size: 13)).toggleStyle(.checkbox)
        .background {   // ↑ ↓ change speed, [ ] set the ends of a region
            Group {
                Button("") { coach.speed = min(1.25, coach.speed + 0.05) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("") { coach.speed = max(0.2, coach.speed - 0.05) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("") { coach.startRegionHere() }.keyboardShortcut("[", modifiers: [])
                Button("") { coach.endRegionHere() }.keyboardShortcut("]", modifiers: [])
            }.opacity(0).accessibilityHidden(true)
        }
    }
    private func icon(_ n: String, _ h: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: n).font(.system(size: 14)).frame(width: 40, height: 42).background(Ink.panel, in: RoundedRectangle(cornerRadius: 10)) }
            .buttonStyle(.plain).help(h).accessibilityLabel(h)
    }
}

/// Applies the speed when the drag ends, so playback does not restart on every pixel.
struct SpeedSlider: View {
    @ObservedObject var coach: Coach
    @State private var drag: Double?
    var body: some View {
        HStack(spacing: 8) {
            Slider(value: Binding(get: { drag ?? coach.speed }, set: { drag = ($0 * 20).rounded() / 20 }), in: 0.2...1.25) { editing in
                if !editing, let d = drag { coach.speed = d; drag = nil }
            }.frame(width: 150)
            Text("\(Int(((drag ?? coach.speed) * 100).rounded()))%  \(Int((coach.song.tempo * (drag ?? coach.speed)).rounded())) bpm")
                .font(.system(size: 13, weight: .medium).monospacedDigit()).frame(width: 96, alignment: .trailing)
        }
    }
}
