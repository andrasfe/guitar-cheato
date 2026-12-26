import SoloCore
import SwiftUI

enum Ink {
    static let bg = Color(red: 0.055, green: 0.052, blue: 0.063)
    static let panel = Color(red: 0.092, green: 0.088, blue: 0.105)
    static let line = Color.white.opacity(0.09)
    static let text = Color(red: 0.93, green: 0.92, blue: 0.94)
    static let dim = Color(red: 0.60, green: 0.58, blue: 0.64)
    static let amber = Color(red: 1.0, green: 0.70, blue: 0.24)
    static let good = Color(red: 0.36, green: 0.84, blue: 0.63)
    static let bad = Color(red: 1.0, green: 0.45, blue: 0.42)
    static let bend = Color(red: 0.47, green: 0.76, blue: 1.0)
}

extension NoteVerdict {
    var color: Color? {
        switch self {
        case .hit: Ink.good
        case .bendOff: Ink.amber
        case .wrong, .missed: Ink.bad
        case .skipped: nil
        }
    }
}

func noteName(_ midi: Int) -> String { ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"][((midi % 12) + 12) % 12] }

func tuningTitle(_ offset: Int) -> String {
    switch offset { case 0: "standard E"; case -1: "E♭ (half step down)"; case -2: "D (whole step down)"; default: noteName(64 + offset) }
}

func bendLabel(_ st: Double) -> String {
    switch st { case 0.5: "¼"; case 1: "½"; case 2: "full"; case 3: "1½"; default: String(format: "%g", st / 2) }
}

struct Panel<C: View>: View {
    var title: String?
    @ViewBuilder var content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim) }
            content
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}
