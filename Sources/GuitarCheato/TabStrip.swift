import SoloCore
import SwiftUI

/// Scrolling tablature; the playhead stays put and the music moves under it.
struct TabStrip: View {
    let song: Song
    let range: Riff
    let verdicts: [Note: NoteVerdict]
    @ObservedObject var clock: Clock
    var onSeek: (Double) -> Void = { _ in }
    private let perBeat: CGFloat = 152, head: CGFloat = 0.28

    var body: some View {
        GeometryReader { geo in
            Canvas { g, size in draw(&g, size) }
                .contentShape(Rectangle())
                .onTapGesture { p in onSeek(clock.beat + (p.x - geo.size.width * head) / perBeat) }
        }
    }

    private func draw(_ g: inout GraphicsContext, _ size: CGSize) {
        let gap: CGFloat = 23, top: CGFloat = 62
        let x = { (b: Double) in size.width * head + (b - clock.beat) * perBeat }
        let y = { (s: Int) in top + CGFloat(s - 1) * gap }
        let left = clock.beat - size.width * head / perBeat - 1, right = clock.beat + size.width * (1 - head) / perBeat + 1
        let bottom = y(6)

        // Selected riff
        let sel = CGRect(x: x(range.start) - 16, y: 24, width: (range.end - range.start) * perBeat, height: size.height - 34)
        g.fill(Path(roundedRect: sel, cornerRadius: 10), with: .color(Ink.amber.opacity(0.07)))

        for s in 1...6 {
            g.stroke(Path { $0.move(to: CGPoint(x: max(0, x(-0.3)), y: y(s))); $0.addLine(to: CGPoint(x: min(size.width, x(song.totalBeats)), y: y(s))) },
                     with: .color(.white.opacity(0.20)), lineWidth: 0.8)
        }
        for bar in 0...song.bars {
            let b = Double(bar * song.beatsPerBar)
            guard b > left, b < right else { continue }
            let bx = x(b) - 16
            g.stroke(Path { $0.move(to: CGPoint(x: bx, y: top)); $0.addLine(to: CGPoint(x: bx, y: bottom)) }, with: .color(.white.opacity(0.4)), lineWidth: 1)
            if bar < song.bars {
                g.draw(Text("\(bar + 1)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.dim), at: CGPoint(x: bx, y: bottom + 14))
            }
        }
        for r in song.riffs where r.start > left - 20 && r.start < right {
            let at = max(x(r.start) - 10, r == song.riffs.last { $0.start <= clock.beat } ? 10 : -999)
            g.draw(Text(r.name).font(.system(size: 12, weight: .medium)).foregroundStyle(r.start >= range.start && r.start < range.end ? Ink.amber : Ink.dim),
                   at: CGPoint(x: at, y: 11), anchor: .leading)
        }

        drawStems(&g, x, bottom + 26, left, right)

        let notes = song.notes.filter { $0.end > left && $0.beat < right }
        for n in notes {
            let p = CGPoint(x: x(n.beat), y: y(n.string)), active = clock.beat >= n.beat && clock.beat < n.end
            let dimmed = n.beat < range.start - 1e-3 || n.beat >= range.end - 1e-3
            let color = verdicts[n]?.color ?? (active ? Ink.amber : Ink.text)
            g.opacity = dimmed ? 0.35 : 1

            drawBend(&g, n, p, x)
            for v in n.vibrato {
                let a = x(n.beat + v[0]) + 6, b = x(n.beat + v[1]) - 12
                g.stroke(Path { q in
                    q.move(to: CGPoint(x: a, y: p.y - 17))
                    for px in stride(from: a, through: max(a, b), by: 2) { q.addLine(to: CGPoint(x: px, y: p.y - 17 + 2.6 * sin((px - a) * 0.62))) }
                }, with: .color(color.opacity(0.9)), lineWidth: 1.6)
            }
            if let t = n.technique, let prev = song.notes.last(where: { $0.string == n.string && $0.beat < n.beat }) ?? Optional(n) {
                let q = CGPoint(x: t == .slideIn ? p.x - 26 : x(prev.beat), y: p.y)
                switch t {
                case .hammer, .pull:
                    if prev.peakBend == 0 {
                        g.stroke(Path { $0.move(to: CGPoint(x: q.x + 4, y: q.y - 10)); $0.addQuadCurve(to: CGPoint(x: p.x - 4, y: p.y - 10), control: CGPoint(x: (p.x + q.x) / 2, y: p.y - 22)) },
                                 with: .color(Ink.dim), lineWidth: 1.2)
                    }
                    g.draw(Text(t == .hammer ? "H" : "P").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.dim),
                           at: prev.peakBend == 0 ? CGPoint(x: (p.x + q.x) / 2, y: p.y - 24) : CGPoint(x: p.x, y: p.y + 16))
                case .slide, .slideIn:
                    g.stroke(Path { $0.move(to: CGPoint(x: q.x + 11, y: p.y + 5)); $0.addLine(to: CGPoint(x: p.x - 11, y: p.y - 5)) }, with: .color(Ink.text), lineWidth: 1.4)
                }
            }
            if n.slideOut {
                let e = x(n.end) - 14
                g.stroke(Path { $0.move(to: CGPoint(x: e - 16, y: p.y - 6)); $0.addLine(to: CGPoint(x: e, y: p.y + 6)) }, with: .color(Ink.text), lineWidth: 1.4)
            }
            if let gf = n.graceFret {
                g.draw(Text("\(gf)").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.dim), at: CGPoint(x: p.x - 20, y: p.y))
            }
            if active {   // sustain bar
                let r = CGRect(x: p.x, y: p.y - 2, width: max(0, x(n.end) - p.x - 14), height: 4)
                g.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(Ink.amber.opacity(0.45)))
            }
            let label = n.muted ? "×" : "\(n.fret)"
            let w: CGFloat = label.count > 1 ? 23 : 17
            g.fill(Path(roundedRect: CGRect(x: p.x - w / 2, y: p.y - 9.5, width: w, height: 19), cornerRadius: 6), with: .color(active ? color : Ink.panel))
            g.draw(Text(label).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(active ? Ink.bg : color), at: p)
            if n.staccato { g.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 15, width: 3, height: 3)), with: .color(Ink.text)) }
            g.opacity = 1
        }

        let hx = size.width * head
        g.stroke(Path { $0.move(to: CGPoint(x: hx, y: 26)); $0.addLine(to: CGPoint(x: hx, y: size.height - 8)) }, with: .color(Ink.amber.opacity(0.75)), lineWidth: 2)
    }

    private func drawBend(_ g: inout GraphicsContext, _ n: Note, _ p: CGPoint, _ x: (Double) -> CGFloat) {
        guard n.peakBend > 0 else { return }
        let lift = { (st: Double) in p.y - 8 - CGFloat(min(1, st / 0.4) * 12 + st * 6) }
        g.stroke(Path { q in
            q.move(to: CGPoint(x: p.x + 9, y: n.isPreBend ? lift(n.peakBend) : p.y - 6))
            if n.isPreBend { q.move(to: CGPoint(x: p.x, y: p.y - 10)); q.addLine(to: CGPoint(x: p.x, y: lift(n.peakBend))) }
            let end = min(n.dur, max(n.curve.last![0], n.dur * 0.75))
            for i in 0...24 {
                let o = end * Double(i) / 24
                q.addLine(to: CGPoint(x: max(x(n.beat + o), p.x + (n.isPreBend ? 0 : 9)), y: lift(n.bend(at: o))))
            }
        }, with: .color(Ink.bend), lineWidth: 1.6)
        var last = 0.0
        for c in n.curve where c[1] > last {
            last = c[1]
            g.draw(Text(bendLabel(c[1])).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.bend),
                   at: CGPoint(x: max(x(n.beat + c[0]), p.x + 6), y: lift(c[1]) - 8))
        }
    }

    private func drawStems(_ g: inout GraphicsContext, _ x: (Double) -> CGFloat, _ top: CGFloat, _ left: Double, _ right: Double) {
        let base = top + 24, ev = song.rhythm.filter { $0.beat > left && $0.beat < right }
        for (i, r) in ev.enumerated() {
            let px = x(r.beat), c = GraphicsContext.Shading.color(.white.opacity(r.tie ? 0.28 : 0.55))
            if r.rest { g.draw(Text("rest").font(.system(size: 10)).foregroundStyle(Ink.dim), at: CGPoint(x: px, y: base - 8)); continue }
            if r.value > 1 { g.stroke(Path { $0.move(to: CGPoint(x: px, y: r.value == 2 ? top + 12 : top)); $0.addLine(to: CGPoint(x: px, y: base)) }, with: c, lineWidth: 1.4) }
            if r.dotted { g.fill(Path(ellipseIn: CGRect(x: px + 4, y: base - 4, width: 3, height: 3)), with: c) }
            guard r.value >= 8 else { continue }
            let beams = r.value == 8 ? 1 : 2
            let next = i + 1 < ev.count ? ev[i + 1] : nil, prev = i > 0 ? ev[i - 1] : nil
            let same = { (o: Rhythm?) in o.map { !$0.rest && $0.value >= 8 && floor($0.beat + 1e-3) == floor(r.beat + 1e-3) } ?? false }
            for b in 0..<beams {
                let y = base - CGFloat(b) * 5
                if same(next), next!.value >= (b == 0 ? 8 : 16) {
                    g.stroke(Path { $0.move(to: CGPoint(x: px, y: y)); $0.addLine(to: CGPoint(x: x(next!.beat), y: y)) }, with: c, lineWidth: 3)
                } else if !(same(prev) && prev!.value >= (b == 0 ? 8 : 16)) {
                    let d: CGFloat = same(prev) ? -8 : 8
                    g.stroke(Path { $0.move(to: CGPoint(x: px, y: y)); $0.addLine(to: CGPoint(x: px + d, y: y)) }, with: c, lineWidth: 3)
                }
            }
        }
        var i = 0
        while i < ev.count {
            if ev[i].triplet, i + 2 < ev.count, ev[i + 1].triplet, ev[i + 2].triplet, abs((ev[i].beat * 2).rounded() - ev[i].beat * 2) < 1e-3 {
                g.draw(Text("3").font(.system(size: 11, weight: .semibold)).italic().foregroundStyle(Ink.dim), at: CGPoint(x: x(ev[i + 1].beat), y: base + 10))
                i += 3
            } else { i += 1 }
        }
    }
}
