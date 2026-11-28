import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

/// Everything one Vision pass found, already mapped to source pixels (top-left origin).
struct TrackingResult {
    var time: Double
    var snapshot: TrackingSnapshot
    var energy: EnergyObservation
    var hands: [CGPoint]
    var body: [CGPoint]
    var duration: Double
}

/// Runs face + body + hand pose on a small upright copy of the frame, on its own queue.
/// Drops frames while busy so it never backs up the capture queue.
final class VisionTracker {
    private let queue = DispatchQueue(label: "followcam.vision", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false

    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let bodyRequest = VNDetectHumanBodyPoseRequest()
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()

    var onResult: ((TrackingResult) -> Void)?

    var isBusy: Bool {
        lock.lock(); defer { lock.unlock() }
        return busy
    }

    /// Called on the vision queue with each small copy (for the debug thumbnail).
    var onSmall: ((CVPixelBuffer) -> Void)?

    /// `image` is the upright full frame; it is downscaled to ~640 px here, off the camera queue.
    func submit(_ image: CIImage, renderer: Renderer, time: Double, sourceSize: CGSize) {
        lock.lock()
        if busy { lock.unlock(); return }
        busy = true
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            let start = CFAbsoluteTimeGetCurrent()
            guard let small = renderer.downscale(image) else {
                self.lock.lock(); self.busy = false; self.lock.unlock()
                return
            }
            self.onSmall?(small)
            let handler = VNImageRequestHandler(cvPixelBuffer: small, orientation: .up, options: [:])
            try? handler.perform([self.faceRequest, self.bodyRequest, self.handRequest])
            let result = self.makeResult(time: time, size: sourceSize, duration: CFAbsoluteTimeGetCurrent() - start)
            self.lock.lock(); self.busy = false; self.lock.unlock()
            self.onResult?(result)
        }
    }

    private func makeResult(time: Double, size: CGSize, duration: Double) -> TrackingResult {
        let W = Double(size.width), H = Double(size.height)
        func toSource(_ p: CGPoint) -> CGPoint { CGPoint(x: Double(p.x) * W, y: (1 - Double(p.y)) * H) }

        // Largest face = the performer.
        let faces = faceRequest.results ?? []
        let face = faces.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }
        var faceRect: CGRect?
        if let b = face?.boundingBox {
            faceRect = CGRect(x: Double(b.minX) * W, y: (1 - Double(b.maxY)) * H,
                              width: Double(b.width) * W, height: Double(b.height) * H)
        }

        // Body closest to the face.
        var shoulderMid: CGPoint?
        var bodyPoints: [CGPoint] = []
        var lw: CGPoint?, rw: CGPoint?, le: CGPoint?, re: CGPoint?
        let bodies = bodyRequest.results ?? []
        let body = bodies.min { a, b in
            distanceToFace(a, faceRect, toSource) < distanceToFace(b, faceRect, toSource)
        }
        if let body, let pts = try? body.recognizedPoints(.all) {
            func joint(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let p = pts[name], p.confidence > 0.3 else { return nil }
                return toSource(p.location)
            }
            if let l = joint(.leftShoulder), let r = joint(.rightShoulder) {
                shoulderMid = CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
            }
            lw = joint(.leftWrist); rw = joint(.rightWrist)
            le = joint(.leftElbow); re = joint(.rightElbow)
            bodyPoints = [joint(.leftShoulder), joint(.rightShoulder), le, re, lw, rw].compactMap { $0 }
        }

        // Hands: fixed landmark order so MotionEnergy can diff them frame to frame.
        let order: [VNHumanHandPoseObservation.JointName] = [.wrist, .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
        var hands: [[CGPoint?]] = []
        var handPoints: [CGPoint] = []
        for obs in handRequest.results ?? [] {
            guard let pts = try? obs.recognizedPoints(.all) else { continue }
            let hand: [CGPoint?] = order.map { name in
                guard let p = pts[name], p.confidence > 0.3 else { return nil }
                return toSource(p.location)
            }
            if hand.contains(where: { $0 != nil }) {
                hands.append(hand)
                handPoints.append(contentsOf: hand.compactMap { $0 })
            }
        }

        let energy = EnergyObservation(
            time: time,
            faceCenter: faceRect.map { CGPoint(x: $0.midX, y: $0.midY) },
            faceHeight: faceRect.map { Double($0.height) },
            hands: hands,
            leftWrist: lw, rightWrist: rw, leftElbow: le, rightElbow: re
        )
        return TrackingResult(
            time: time,
            snapshot: TrackingSnapshot(time: time, face: faceRect, shoulderMid: shoulderMid),
            energy: energy,
            hands: handPoints,
            body: bodyPoints,
            duration: duration
        )
    }
}

private func distanceToFace(_ body: VNHumanBodyPoseObservation, _ face: CGRect?,
                            _ map: (CGPoint) -> CGPoint) -> Double {
    guard let face, let nose = try? body.recognizedPoint(.nose), nose.confidence > 0.1 else { return 0 }
    let p = map(nose.location)
    return hypot(Double(p.x - face.midX), Double(p.y - face.midY))
}
