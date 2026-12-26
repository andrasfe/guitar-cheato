import CoreImage
import Vision

/// Finds the fretting hand on the marked neck, and follows the neck when the guitar moves.
/// Image points use x / width and y / width with the origin top-left, so distances are undistorted.
public final class HandTracker {
    public struct Reading: Sendable {
        public var tips: [CGPoint]
        /// Fingertips that lie on or next to the fretboard, as fret coordinates.
        public var frets: [Double]
        public var neck: Neck?
        /// False when the neck could not be followed and the last marked position is in use.
        public var neckLocked: Bool
    }

    private let context = CIContext(options: [.cacheIntermediates: false])
    private var home: Neck?, neck: Neck?
    private var trackers: [VNTrackObjectRequest] = []
    private var sequence = VNSequenceRequestHandler()
    private var homeAnchors: (CGPoint, CGPoint)?
    private var locked = false
    private let followNeck: Bool

    public init(followNeck: Bool = true) { self.followNeck = followNeck }

    /// Call when the user (re)marks the neck; nil removes it.
    public func setNeck(_ n: Neck?) { home = n; neck = n; trackers = []; homeAnchors = nil; locked = n != nil }

    public func process(_ buffer: CVPixelBuffer) -> Reading { process(CIImage(cvPixelBuffer: buffer)) }

    public func process(_ image: CIImage) -> Reading {
        let w = image.extent.width, h = image.extent.height, aspect = h / w
        guard let full = context.createCGImage(image, from: image.extent) else {
            return Reading(tips: [], frets: [], neck: neck, neckLocked: false)
        }
        if home != nil, followNeck { follow(full, aspect) }

        // The hand model is far more reliable on a crop around the neck than on the whole room.
        var crop = CGRect(x: 0, y: 0, width: w, height: h)
        if let n = neck {
            let a = n.point(along: 0, across: 0.5), b = n.point(along: 0.72, across: 0.5)
            // One neck-width of margin holds the hand; measured on lesson footage, wider crops lose it.
            let e = n.point(along: 0.5, across: 0), g = n.point(along: 0.5, across: 1)
            let pad = max(hypot(e.x - g.x, e.y - g.y), 0.05)
            let r = CGRect(x: min(a.x, b.x) - pad, y: min(a.y, b.y) - pad, width: abs(a.x - b.x) + 2 * pad, height: abs(a.y - b.y) + 2 * pad)
            crop = CGRect(x: r.minX * w, y: r.minY * w, width: r.width * w, height: r.height * w).intersection(crop).integral
        }
        guard crop.width > 40, crop.height > 40, let cut = full.cropping(to: crop) else {
            return Reading(tips: [], frets: [], neck: neck, neckLocked: locked)
        }
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        try? VNImageRequestHandler(cgImage: cut).perform([request])
        var tips: [CGPoint] = [], frets: [Double] = []
        for hand in request.results ?? [] {
            for joint in [VNHumanHandPoseObservation.JointName.indexTip, .middleTip, .ringTip, .littleTip] {
                guard let p = try? hand.recognizedPoint(joint), p.confidence > 0.3 else { continue }
                let q = CGPoint(x: (crop.minX + p.x * crop.width) / w, y: (crop.minY + (1 - p.y) * crop.height) / w)
                tips.append(q)
                if let (fret, across) = neck?.locate(q), fret > -0.5, fret < 23, across > -0.7, across < 1.7 { frets.append(fret) }
            }
        }
        return Reading(tips: tips, frets: frets, neck: neck, neckLocked: locked)
    }

    private func follow(_ image: CGImage, _ aspect: CGFloat) {
        guard let home else { return }
        let centre = { (r: CGRect) in CGPoint(x: r.midX, y: (1 - r.midY) * aspect) }
        if trackers.isEmpty {
            let ends = (home.point(along: 0, across: 0.5), home.point(along: 1, across: 0.5))
            let side = min(0.16, max(0.05, hypot(ends.0.x - ends.1.x, ends.0.y - ends.1.y) * 0.13))
            sequence = VNSequenceRequestHandler()
            trackers = [ends.0, ends.1].map { p in
                let box = CGRect(x: p.x - side / 2, y: 1 - (p.y + side / 2) / aspect, width: side, height: side / aspect)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                let r = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: box))
                r.trackingLevel = .accurate
                return r
            }
            homeAnchors = (centre(trackers[0].inputObservation.boundingBox), centre(trackers[1].inputObservation.boundingBox))
        }
        try? sequence.perform(trackers, on: image)
        let seen = trackers.compactMap { $0.results?.first as? VNDetectedObjectObservation }
        guard seen.count == 2, seen.allSatisfy({ $0.confidence > 0.4 }), let a = homeAnchors else { locked = false; return }
        let b = (centre(seen[0].boundingBox), centre(seen[1].boundingBox))
        // A guitar keeps its length on camera; a big change means a tracker jumped to something else.
        let ratio = hypot(b.0.x - b.1.x, b.0.y - b.1.y) / hypot(a.0.x - a.1.x, a.0.y - a.1.y)
        guard ratio > 0.75, ratio < 1.3 else { locked = false; return }
        for (t, o) in zip(trackers, seen) { t.inputObservation = o }
        neck = home.moved(from: a, to: b); locked = true
    }
}
