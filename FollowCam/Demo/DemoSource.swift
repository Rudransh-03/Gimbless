#if DEBUG
import AVFoundation
import CoreImage
import UIKit

/// Debug-only stand-in for the camera, used to capture App Store screenshots in the simulator
/// without filming anyone: an illustrated performer (no real face) in a neon studio, animated
/// with a head bob and hand hits. Frames go through the real FramePipeline (solver, effects,
/// renderer); tracking is fed from the known drawing positions instead of Vision.
///
/// Launch arguments: -FCDemo (required), -FCDemoVideo <path> (real footage instead of the
/// illustration), -FCDemoSong (Beat Sync with a generated beat), -FCDemoRecord (start a take),
/// -FCDemoShowSettings (open settings).
final class DemoSource {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-FCDemo") }
    static func has(_ arg: String) -> Bool { ProcessInfo.processInfo.arguments.contains(arg) }

    /// `-FCDemoVideo <path>`: play a real (stock) video through the pipeline instead of the
    /// illustration; tracking then comes from the real Vision tracker.
    static var videoPath: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-FCDemoVideo"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    let size = CGSize(width: 2160, height: 3840)
    private let queue = DispatchQueue(label: "followcam.demo", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let context = CIContext()
    private var pool: CVPixelBufferPool?
    private let background: CIImage
    private let body: CIImage
    private let head: CIImage
    private let hand: CIImage
    private var frame = 0

    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    var onTracking: ((TrackingResult) -> Void)?

    init() {
        background = Self.render(size) { ctx, s in Self.drawStudio(ctx, s) }
        body = Self.render(CGSize(width: 1500, height: 1500)) { ctx, s in Self.drawBody(ctx, s) }
        head = Self.render(CGSize(width: 620, height: 760)) { ctx, s in Self.drawHead(ctx, s) }
        hand = Self.render(CGSize(width: 260, height: 260)) { ctx, s in Self.drawHand(ctx, s) }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 30)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); timer = nil }

    // MARK: animation

    private func tick() {
        let time = Double(frame) / 30
        frame += 1
        // Performer: slow sway, head bob on the beat (~96 BPM), hand hits every ~1.6 s.
        let sway = 150 * sin(time * 0.7)
        let bob = 38 * abs(sin(time * .pi * 1.6))
        let cx = Double(size.width) / 2 + sway
        let headTop = 1120 + bob
        let hit = fmod(time, 1.6) < 0.25
        let handLift = hit ? 520 * sin(fmod(time, 1.6) / 0.25 * .pi) : 0
        let rightHand = CGPoint(x: cx + 520 + 60 * sin(time * 3), y: 2650 - handLift)
        let leftHand = CGPoint(x: cx - 560 + 40 * sin(time * 2.2 + 1), y: 2780 - 0.4 * handLift)

        guard let pool, let pb = Self.buffer(pool) else { return }
        var img = background
        img = body.transformed(by: CGAffineTransform(translationX: cx - 750, y: Double(size.height) - (headTop + 640) - 1500)).composited(over: img)
        img = head.transformed(by: CGAffineTransform(translationX: cx - 310, y: Double(size.height) - headTop - 760)).composited(over: img)
        for p in [rightHand, leftHand] {
            img = hand.transformed(by: CGAffineTransform(translationX: p.x - 130, y: Double(size.height) - p.y - 130)).composited(over: img)
        }
        context.render(img, to: pb)

        let ts = CMTime(value: CMTimeValue(frame), timescale: 30)
        if frame % 2 == 0 {
            let face = CGRect(x: cx - 230, y: headTop + 150, width: 460, height: 560)
            let shoulders = CGPoint(x: cx, y: headTop + 930)
            func handPts(_ p: CGPoint) -> [CGPoint?] { [p, CGPoint(x: p.x - 60, y: p.y - 70), CGPoint(x: p.x, y: p.y - 110), nil, nil, CGPoint(x: p.x + 60, y: p.y - 80)] }
            let energy = EnergyObservation(time: ts.seconds, faceCenter: CGPoint(x: face.midX, y: face.midY), faceHeight: Double(face.height),
                                           hands: [handPts(rightHand), handPts(leftHand)], leftWrist: leftHand, rightWrist: rightHand)
            onTracking?(TrackingResult(time: ts.seconds,
                                       snapshot: TrackingSnapshot(time: ts.seconds, face: face, shoulderMid: shoulders),
                                       energy: energy, hands: [rightHand, leftHand],
                                       body: [CGPoint(x: cx - 520, y: shoulders.y), CGPoint(x: cx + 520, y: shoulders.y), rightHand, leftHand],
                                       duration: 0.012))
        }
        onFrame?(pb, ts)
    }

    /// A generated 20 s, 128 BPM beat for the Beat Sync screenshot (analysed by the real detector).
    static func demoSongAnalysis() -> BeatAnalysis {
        let sr = 22_050.0
        var s = [Float](repeating: 0, count: Int(20 * sr))
        var t = 0.25
        var n = 0
        while t < 19.8 {
            let i0 = Int(t * sr)
            let amp: Float = n % 4 == 0 ? 0.9 : 0.55
            for j in 0..<Int(0.12 * sr) where i0 + j < s.count {
                let x = Double(j) / sr
                s[i0 + j] += amp * Float(sin(2 * .pi * (55 + 90 * exp(-x / 0.03)) * x) * exp(-x / 0.07))
            }
            t += 60.0 / 128
            n += 1
        }
        return BeatDetector.analyze(samples: s, sampleRate: sr)
    }

    // MARK: drawing (illustrated, no real person)

    private static func render(_ size: CGSize, _ draw: (CGContext, CGSize) -> Void) -> CIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext, size) }
        return CIImage(cgImage: img.cgImage!)
    }

    private static func buffer(_ pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        return pb
    }

    private static func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
    }

    private static func drawStudio(_ c: CGContext, _ s: CGSize) {
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(0x0e0b24), color(0x2a0f45), color(0x120a1f)] as CFArray, locations: [0, 0.55, 1])!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: s.width, y: s.height), options: [])
        // Neon strips.
        c.setLineCap(.round)
        for (i, col) in [0xff3ea5, 0x35e0ff, 0xffd21e].enumerated() {
            c.setStrokeColor(color(UInt32(col), 0.85))
            c.setLineWidth(26)
            let y = 520 + CGFloat(i) * 260
            c.move(to: CGPoint(x: -100, y: y + 300))
            c.addLine(to: CGPoint(x: s.width + 100, y: y - 200))
            c.strokePath()
            c.setStrokeColor(color(UInt32(col), 0.18))
            c.setLineWidth(110)
            c.move(to: CGPoint(x: -100, y: y + 300))
            c.addLine(to: CGPoint(x: s.width + 100, y: y - 200))
            c.strokePath()
        }
        // Bokeh lights.
        for i in 0..<26 {
            let x = CGFloat((i * 397) % 2160), y = CGFloat(200 + (i * 613) % 1600)
            let r = CGFloat(40 + (i * 37) % 90)
            c.setFillColor(color(i % 2 == 0 ? 0xff63c3 : 0x5ad8ff, 0.16))
            c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        // Speakers and a floor.
        c.setFillColor(color(0x07060f))
        c.fill(CGRect(x: 0, y: 3300, width: s.width, height: 540))
        for x in [120.0, 1720.0] {
            c.setFillColor(color(0x16132a))
            c.fill(CGRect(x: x, y: 2300, width: 320, height: 1000))
            c.setFillColor(color(0x26213f))
            c.fillEllipse(in: CGRect(x: x + 50, y: 2420, width: 220, height: 220))
            c.fillEllipse(in: CGRect(x: x + 30, y: 2780, width: 260, height: 260))
        }
    }

    private static func drawBody(_ c: CGContext, _ s: CGSize) {
        // Hoodie torso + neck.
        c.setFillColor(color(0xc98b62))
        c.fill(CGRect(x: 650, y: 0, width: 200, height: 160))
        let hoodie = UIBezierPath(roundedRect: CGRect(x: 170, y: 120, width: 1160, height: 1500), cornerRadius: 420)
        c.setFillColor(color(0x1d1d24))
        c.addPath(hoodie.cgPath)
        c.fillPath()
        c.setStrokeColor(color(0xffd21e))
        c.setLineWidth(18)
        c.strokeEllipse(in: CGRect(x: 560, y: 160, width: 380, height: 380)) // chain
        c.setFillColor(color(0xffd21e))
        c.fillEllipse(in: CGRect(x: 705, y: 500, width: 90, height: 90))
        c.setFillColor(color(0x2c2c38))
        c.fill(CGRect(x: 735, y: 700, width: 30, height: 600)) // zip
    }

    private static func drawHead(_ c: CGContext, _ s: CGSize) {
        // Stylised character: cap, shades, beard. Deliberately not a realistic face.
        c.setFillColor(color(0xc98b62))
        c.fillEllipse(in: CGRect(x: 80, y: 120, width: 460, height: 560))
        c.setFillColor(color(0x3a2418))
        c.fillEllipse(in: CGRect(x: 150, y: 470, width: 320, height: 220)) // beard
        c.setFillColor(color(0xc98b62))
        c.fillEllipse(in: CGRect(x: 230, y: 470, width: 160, height: 90))
        c.setFillColor(color(0x8a4b3a))
        c.fill(CGRect(x: 260, y: 545, width: 100, height: 22)) // mouth
        c.setFillColor(color(0x0b0b10))
        c.addPath(UIBezierPath(roundedRect: CGRect(x: 120, y: 330, width: 380, height: 110), cornerRadius: 40).cgPath)
        c.fillPath() // shades
        c.setFillColor(color(0x35e0ff, 0.5))
        c.fill(CGRect(x: 160, y: 350, width: 120, height: 18))
        c.setFillColor(color(0xff3ea5))
        c.addPath(UIBezierPath(roundedRect: CGRect(x: 60, y: 60, width: 500, height: 240), cornerRadius: 120).cgPath)
        c.fillPath() // cap
        c.fill(CGRect(x: 300, y: 230, width: 320, height: 60)) // brim
    }

    private static func drawHand(_ c: CGContext, _ s: CGSize) {
        c.setFillColor(color(0x1d1d24))
        c.fillEllipse(in: CGRect(x: 30, y: 150, width: 200, height: 110)) // sleeve
        c.setFillColor(color(0xc98b62))
        c.fillEllipse(in: CGRect(x: 50, y: 20, width: 160, height: 180))
    }
}
/// Tracking recorded offline on the Mac (shared/tools/screenshots/track.swift), replayed in sync
/// with `-FCDemoVideo` footage because Vision returns nothing in the iOS Simulator.
/// `-FCDemoTrack <json>`.
final class DemoTrack {
    private struct Sample { let t: Double; let result: (Double) -> TrackingResult }
    private var samples: [Sample] = []
    private(set) var duration: Double = 0
    private var lastIndex = -1

    static var path: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-FCDemoTrack"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    init?(path: String) {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let frames = json["frames"] as? [[String: Any]] else { return nil }
        duration = json["duration"] as? Double ?? 0
        func pt(_ v: Any?) -> CGPoint? {
            guard let a = v as? [Double], a.count == 2 else { return nil }
            return CGPoint(x: a[0], y: a[1])
        }
        for f in frames {
            guard let t = f["t"] as? Double else { continue }
            let face: CGRect? = (f["face"] as? [Double]).map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
            let shoulder = pt(f["shoulder"])
            let lw = pt(f["lw"]), rw = pt(f["rw"]), le = pt(f["le"]), re = pt(f["re"])
            let hands: [[CGPoint?]] = (f["hands"] as? [[Any]] ?? []).map { $0.map { pt($0) } }
            samples.append(Sample(t: t) { now in
                let energy = EnergyObservation(time: now, faceCenter: face.map { CGPoint(x: $0.midX, y: $0.midY) },
                                               faceHeight: face.map { Double($0.height) }, hands: hands,
                                               leftWrist: lw, rightWrist: rw, leftElbow: le, rightElbow: re)
                return TrackingResult(time: now, snapshot: TrackingSnapshot(time: now, face: face, shoulderMid: shoulder),
                                      energy: energy, hands: hands.flatMap { $0.compactMap { $0 } },
                                      body: [lw, rw, le, re, shoulder].compactMap { $0 }, duration: 0.02)
            })
        }
    }

    /// The tracking result for video time `rel` (seconds into the clip), or nil if unchanged.
    func result(rel: Double, now: Double) -> TrackingResult? {
        var lo = 0, hi = samples.count - 1, idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if samples[mid].t <= rel { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard idx >= 0, idx != lastIndex else { return nil }
        lastIndex = idx
        return samples[idx].result(now)
    }
}
#endif
