import SoloCore
import SwiftUI

private func map(_ p: CGPoint, _ size: CGSize, _ mirrored: Bool) -> CGPoint {
    CGPoint(x: (mirrored ? 1 - p.x : p.x) * size.width, y: p.y * size.width)
}

struct NeckOverlay: View {
    var neck: Neck?, tips: [CGPoint], mirrored: Bool, locked = true
    var body: some View {
        Canvas { g, size in
            if let n = neck {
                let c = locked ? Ink.good : Ink.amber
                g.stroke(Path { p in p.addLines(n.corners.map { map($0, size, mirrored) }); p.closeSubpath() }, with: .color(c), lineWidth: 1.5)
                for f in 1...22 {
                    let d = Neck.distance(fret: Double(f)), dot = [3, 5, 7, 9, 12, 15, 17, 19, 21].contains(f)
                    let a = map(n.point(along: d, across: 0), size, mirrored), b = map(n.point(along: d, across: 1), size, mirrored)
                    g.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(c.opacity(dot ? 0.9 : 0.4)), lineWidth: dot ? 1.5 : 0.8)
                    if [5, 9, 12, 15].contains(f) {
                        let m = map(n.point(along: Neck.distance(fret: Double(f) - 0.5), across: 1.9), size, mirrored)
                        g.draw(Text("\(f)").font(.system(size: 11, weight: .bold)).foregroundStyle(c), at: m)
                    }
                }
            }
            for t in tips {
                let p = map(t, size, mirrored)
                g.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(Ink.bend))
            }
        }
    }
}

struct CameraPanel: View {
    @ObservedObject var camera: Camera
    @Binding var marking: Bool
    var body: some View {
        Panel(title: "Webcam: hand position") {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.black)
                if camera.status == .running {
                    CameraPreview(session: camera.session, mirrored: camera.mirrored).clipShape(RoundedRectangle(cornerRadius: 8))
                    NeckOverlay(neck: camera.reading?.neck, tips: camera.reading?.tips ?? [], mirrored: camera.mirrored, locked: camera.reading?.neckLocked ?? true)
                } else {
                    VStack(spacing: 10) {
                        Text(note).font(.system(size: 12)).foregroundStyle(Ink.dim).multilineTextAlignment(.center)
                        if camera.status != .denied { Button("Turn on camera") { camera.start() } }
                    }.padding(12)
                }
            }
            .aspectRatio(1 / camera.aspect, contentMode: .fit)
            if camera.status == .running {
                HStack {
                    Button(camera.neck == nil ? "Mark the neck…" : "Re-mark neck…") { marking = true }
                    Spacer()
                    Button("Off") { camera.stop() }
                }
                Text(hint).font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Camera", selection: $camera.deviceID) { ForEach(camera.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) } }
                .labelsHidden()
        }
    }
    private var note: String {
        switch camera.status {
        case .denied: "Camera access is off. Allow it in System Settings › Privacy & Security › Camera."
        case .noDevice: "No camera found."
        case .failed(let e): e
        default: "Checks that your hand is at the right frets. Video never leaves this Mac."
        }
    }
    private var hint: String {
        guard camera.neck != nil else { return "Mark the neck once so I can tell which frets you're on." }
        guard let r = camera.reading else { return " " }
        if !r.neckLocked { return "Lost track of the neck. Re-mark it if the lines are off." }
        return r.frets.isEmpty ? "Neck found. I don't see your fretting hand." : "Hand around fret \(Int((r.frets.reduce(0, +) / Double(r.frets.count)).rounded(.up)))."
    }
}

/// Click four corners, then drag them until the drawn frets sit on the real ones.
struct NeckMarker: View {
    @ObservedObject var camera: Camera
    @Environment(\.dismiss) private var dismiss
    @State private var points: [CGPoint] = []
    private let steps = ["the nut at the thick string", "the nut at the thin string", "the bridge at the thin string", "the bridge at the thick string"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(points.count < 4 ? "Click \(steps[points.count])" : "Drag the corners until the lines sit on your frets")
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(Ink.text)
            Text("Sit as you'll play, with the whole string length in view. Check fret 12 first: it is exactly halfway.")
                .font(.system(size: 13)).foregroundStyle(Ink.dim)
            GeometryReader { geo in
                ZStack {
                    CameraPreview(session: camera.session, mirrored: camera.mirrored)
                    NeckOverlay(neck: points.count == 4 ? Neck(corners: points) : nil, tips: [], mirrored: camera.mirrored)
                    Color.clear.contentShape(Rectangle()).onTapGesture { p in if points.count < 4 { points.append(image(p, geo.size)) } }
                    ForEach(points.indices, id: \.self) { i in
                        Circle().strokeBorder(Ink.amber, lineWidth: 2).background(Circle().fill(Ink.amber.opacity(0.25)))
                            .frame(width: 20, height: 20).position(map(points[i], geo.size, camera.mirrored))
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("shot")).onChanged { points[i] = image($0.location, geo.size) })
                    }
                }.coordinateSpace(name: "shot")
            }
            .aspectRatio(1 / camera.aspect, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Toggle("Mirror", isOn: $camera.mirrored)
                Spacer()
                Button("Start over") { points = [] }.disabled(points.isEmpty)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use this neck") { camera.setNeck(Neck(corners: points)); dismiss() }.keyboardShortcut(.defaultAction).disabled(points.count < 4)
            }
        }
        .padding(20).frame(width: 980).background(Ink.bg)
    }
    private func image(_ p: CGPoint, _ s: CGSize) -> CGPoint {
        CGPoint(x: camera.mirrored ? 1 - p.x / s.width : p.x / s.width, y: p.y / s.width)
    }
}
