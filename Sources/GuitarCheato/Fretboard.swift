import SoloCore
import SwiftUI

/// The neck: what to press now, where to go next, and how far to push a bend.
struct Fretboard: View {
    let song: Song
    let range: Riff
    let verdicts: [Note: NoteVerdict]
    /// Low E on top, the way you see it looking down (and as in the lesson video).
    let playerView: Bool
    /// Fingertip fret positions from the webcam.
    var fingers: [Double] = []
    @ObservedObject var clock: Clock

    var body: some View { Canvas { g, size in draw(&g, size) } }

    private func draw(_ g: inout GraphicsContext, _ size: CGSize) {
        let used = song.notes.filter { !$0.muted }.map(\.fret)
        let lo = max(0, (used.min() ?? 1) - 2), hi = min(24, (used.max() ?? 12) + 1)
        let pos = { (f: Double) in 1 - pow(2, -f / 12) }
        let x = { (f: Double) in 14 + (size.width - 28) * (pos(f) - pos(Double(lo))) / (pos(Double(hi)) - pos(Double(lo))) }
        let top: CGFloat = 42, bottom = size.height - 30
        let y = { (s: Int) -> CGFloat in
            let i = playerView ? 6 - s : s - 1
            return top + (bottom - top) * (CGFloat(i) + 0.5) / 6
        }
        let board = CGRect(x: 6, y: top, width: size.width - 12, height: bottom - top)
        g.fill(Path(roundedRect: board, cornerRadius: 5), with: .linearGradient(
            Gradient(colors: [Color(red: 0.20, green: 0.125, blue: 0.10), Color(red: 0.13, green: 0.08, blue: 0.07)]),
            startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)))

        for f in lo...hi {
            let fx = x(Double(f))
            g.stroke(Path { $0.move(to: CGPoint(x: fx, y: top)); $0.addLine(to: CGPoint(x: fx, y: bottom)) },
                     with: .color(Color(white: 0.72).opacity(f == 0 ? 1 : 0.55)), lineWidth: f == 0 ? 6 : 2)
            guard f > lo else { continue }
            let mid = (x(Double(f - 1)) + fx) / 2, w = fx - x(Double(f - 1))
            if [3, 5, 7, 9, 12, 15, 17, 19, 21, 24].contains(f) {
                let inset = (bottom - top) * 0.14
                g.fill(Path { p in
                    p.move(to: CGPoint(x: mid - w * 0.24, y: top + inset)); p.addLine(to: CGPoint(x: mid + w * 0.24, y: top + inset))
                    p.addLine(to: CGPoint(x: mid + w * 0.15, y: bottom - inset)); p.addLine(to: CGPoint(x: mid - w * 0.15, y: bottom - inset))
                    p.closeSubpath()
                }, with: .color(Color(red: 0.95, green: 0.91, blue: 0.80).opacity(0.13)))
                // The same dots a real neck has along its edge; two at the octave.
                for dx in f % 12 == 0 ? [-7.0, 7] : [0.0] {
                    g.fill(Path(ellipseIn: CGRect(x: mid + dx - 4.5, y: top - 15, width: 9, height: 9)), with: .color(Color(red: 0.95, green: 0.91, blue: 0.80)))
                }
            }
            g.draw(Text("\(f)").font(.system(size: 12, weight: f == 12 ? .bold : .regular).monospacedDigit()).foregroundStyle(Ink.dim), at: CGPoint(x: mid, y: size.height - 13))
        }

        let now = clock.beat
        let spot = { (n: Note) in CGPoint(x: n.fret == 0 ? x(0) : x(Double(n.fret)) - (x(Double(n.fret)) - x(Double(n.fret - 1))) * 0.42, y: y(n.string)) }
        let active = song.notes.filter { $0.beat <= now + 1e-6 && $0.end > now && $0.beat < range.end - 1e-3 }
        // A bend visibly pushes the string across the neck, towards the middle.
        let push = { (n: Note) -> CGFloat in
            let off = now - n.beat, seconds = off * song.secondsPerBeat
            var st = n.bend(at: off)
            if n.vibrato.contains(where: { off >= $0[0] && off <= $0[1] }) { st += 0.35 * sin(seconds * 2 * .pi * 5.2) }
            let direction: CGFloat = (n.string <= 3) == playerView ? -1 : 1
            return direction * CGFloat(st) * (bottom - top) / 6 * 0.42
        }

        for s in 1...6 {
            let hit = active.first { $0.string == s }
            g.stroke(Path { p in
                p.move(to: CGPoint(x: 6, y: y(s)))
                if let n = hit { p.addLine(to: CGPoint(x: spot(n).x, y: y(s) + push(n))) }
                p.addLine(to: CGPoint(x: size.width - 6, y: y(s)))
            }, with: .color(hit != nil ? Ink.amber.opacity(0.9) : Color(white: 0.8).opacity(0.5)), lineWidth: 0.9 + CGFloat(s) * 0.32)
        }

        // What comes next: rings that close in as their moment arrives.
        let ahead = 1.6
        let coming = song.notes.filter { $0.beat > now + 1e-6 && $0.beat < min(now + ahead, range.end - 1e-3) && !$0.muted }
        // Where you have been in this section: faint, the latest a little stronger. Coming and current notes draw over it.
        var visited: [(note: Note, spot: CGPoint)] = []
        for n in song.notes where n.beat >= range.start - 1e-3 && n.end <= now && n.beat < range.end - 1e-3 && !n.muted {
            visited.removeAll { $0.spot == spot(n) }
            visited.append((n, spot(n)))
        }
        for (i, v) in visited.enumerated() where !active.contains(where: { spot($0) == v.spot }) {
            let latest = i == visited.count - 1, p = v.spot
            g.fill(Path(ellipseIn: CGRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26)), with: .color(Ink.amber.opacity(latest ? 0.30 : 0.17)))
            if !coming.contains(where: { spot($0) == p }) {
                g.draw(Text("\(v.note.fret)").font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(latest ? 0.60 : 0.42)), at: p)
            }
        }
        if let next = coming.first {
            let from = active.last.map { CGPoint(x: spot($0).x, y: spot($0).y + push($0)) }
            if let from, from != spot(next) {
                g.stroke(Path { $0.move(to: from); $0.addLine(to: spot(next)) }, with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))
            }
        }
        for n in coming.reversed() {
            let k = (n.beat - now) / ahead, r = 13 + 15 * k, p = spot(n), first = n.beat == coming.first!.beat
            g.stroke(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity((first ? 0.9 : 0.4) * (1 - k))), lineWidth: first ? 2 : 1.2)
            g.fill(Path(ellipseIn: CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22)), with: .color(Color(white: 0.16).opacity(0.9 * (1 - k * 0.6))))
            g.draw(Text("\(n.fret)").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(1 - k * 0.7)), at: p)
        }
        for n in active {
            let p = CGPoint(x: spot(n).x, y: spot(n).y + push(n)), c = verdicts[n]?.color ?? Ink.amber
            g.fill(Path(ellipseIn: CGRect(x: p.x - 24, y: p.y - 24, width: 48, height: 48)), with: .radialGradient(Gradient(colors: [c.opacity(0.5), .clear]), center: p, startRadius: 6, endRadius: 24))
            g.fill(Path(ellipseIn: CGRect(x: p.x - 15, y: p.y - 15, width: 30, height: 30)), with: .color(c))
            g.draw(Text(n.muted ? "×" : "\(n.fret)").font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(Ink.bg), at: p)
            if let label = cue(n) {
                g.draw(Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(n.peakBend > 0 ? Ink.bend : Ink.amber), at: CGPoint(x: p.x, y: 12))
            }
        }
        for f in fingers where f > Double(lo) && f < Double(hi) {
            g.fill(Path(ellipseIn: CGRect(x: x(f) - 4, y: bottom + 1, width: 8, height: 8)), with: .color(Ink.good))
        }
    }

    private func cue(_ n: Note) -> String? {
        if n.muted { return "mute" }
        if n.peakBend > 0 {
            let releasing = n.curve.last![1] < n.peakBend
            return (n.isPreBend ? "pre-bend " : "bend ") + bendLabel(n.peakBend) + (releasing ? ", release" : "")
        }
        if !n.vibrato.isEmpty { return "vibrato" }
        switch n.technique {
        case .hammer: return "hammer-on"
        case .pull: return "pull-off"
        case .slide, .slideIn: return "slide"
        case nil: return n.slideOut ? "slide off" : nil
        }
    }
}
