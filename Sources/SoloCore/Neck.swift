import CoreGraphics
import Foundation

/// The guitar neck as seen by the camera: four marked corners give a perspective map to fret coordinates.
public struct Neck: Codable, Sendable, Equatable {
    /// Image points (any consistent units): nut at low E, nut at high E, bridge at high E, bridge at low E.
    public var corners: [CGPoint]
    public init(corners: [CGPoint]) { self.corners = corners }

    public static func distance(fret: Double) -> Double { 1 - pow(2, -fret / 12) }

    /// Image point for a position along the string (0 nut, 1 bridge) and across it (0 low E, 1 high E).
    public func point(along u: Double, across v: Double) -> CGPoint {
        let h = coefficients
        let w = h[6] * u + h[7] * v + 1
        return CGPoint(x: (h[0] * u + h[1] * v + h[2]) / w, y: (h[3] * u + h[4] * v + h[5]) / w)
    }

    /// Fret coordinate and across-the-neck position of an image point; nil outside the string length.
    public func locate(_ p: CGPoint) -> (fret: Double, across: Double)? {
        let h = coefficients, x = Double(p.x), y = Double(p.y)
        let a = h[0] - x * h[6], b = h[1] - x * h[7], c = x - h[2]
        let d = h[3] - y * h[6], e = h[4] - y * h[7], f = y - h[5]
        let det = a * e - b * d
        guard abs(det) > 1e-12 else { return nil }
        let u = (c * e - b * f) / det, v = (a * f - c * d) / det
        guard u < 0.97, u > -0.2 else { return nil }
        return (-12 * log2(1 - u), v)
    }

    // Square-to-quad homography: (0,0) (0,1) (1,1) (1,0) -> corners.
    private var coefficients: [Double] {
        let p = corners.map { (x: Double($0.x), y: Double($0.y)) }
        let p00 = p[0], p01 = p[1], p11 = p[2], p10 = p[3]
        let sx = p00.x - p10.x + p11.x - p01.x, sy = p00.y - p10.y + p11.y - p01.y
        let dx1 = p10.x - p11.x, dx2 = p01.x - p11.x, dy1 = p10.y - p11.y, dy2 = p01.y - p11.y
        let den = dx1 * dy2 - dx2 * dy1
        let g = den == 0 ? 0 : (sx * dy2 - dx2 * sy) / den, h = den == 0 ? 0 : (dx1 * sy - sx * dy1) / den
        return [p10.x - p00.x + g * p10.x, p01.x - p00.x + h * p01.x, p00.x,
                p10.y - p00.y + g * p10.y, p01.y - p00.y + h * p01.y, p00.y, g, h]
    }

    /// Move the neck with two tracked anchors (nut and bridge centres).
    public func moved(from a: (CGPoint, CGPoint), to b: (CGPoint, CGPoint)) -> Neck {
        let u = CGPoint(x: a.1.x - a.0.x, y: a.1.y - a.0.y), w = CGPoint(x: b.1.x - b.0.x, y: b.1.y - b.0.y)
        let len = u.x * u.x + u.y * u.y
        guard len > 0 else { return self }
        let c = (u.x * w.x + u.y * w.y) / len, s = (u.x * w.y - u.y * w.x) / len
        return Neck(corners: corners.map { p in
            let x = p.x - a.0.x, y = p.y - a.0.y
            return CGPoint(x: b.0.x + c * x - s * y, y: b.0.y + s * x + c * y)
        })
    }

    public var bounds: CGRect {
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}
