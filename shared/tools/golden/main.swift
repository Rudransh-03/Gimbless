// Golden data generator: runs the Swift core (FollowCam/Core) through fixed, deterministic
// scenarios and writes the results to shared/golden/*.json. The Android unit tests replay the
// same scenarios through the Kotlin port and must match. Run: shared/tools/gen_golden.sh
import CoreGraphics
import Foundation

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])

func write(_ name: String, _ obj: Any) {
    let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    try! data.write(to: outDir.appendingPathComponent(name))
    print("wrote \(name) (\(data.count) bytes)")
}

// MARK: CropSolver scenarios (inputs are formulas both languages compute identically)

func face(at t: Double) -> CGRect {
    let fx = 1080 + 260 * sin(1.3 * t) + 40 * sin(7 * t)
    let fy = 1300 + 120 * sin(0.9 * t) + 30 * sin(9 * t)
    let w = 340 + 60 * sin(0.5 * t)
    let h = w * 1.18
    return CGRect(x: fx - w / 2, y: fy - h / 2, width: w, height: h)
}

func energy(at t: Double) -> Double {
    let spike = fmod(t, 1.7) < 0.12 ? 1.0 : 0.0
    return max(spike, 0.3 + 0.3 * sin(5 * t))
}

func faceVisible(_ t: Double) -> Bool { !(t >= 5.0 && t < 6.6) && !(t >= 9.0 && t < 9.4) }

let hot: [String: Double] = ["smoothness": 0.3, "deadZone": 0.06, "cropSize": 0.7, "bounceStrength": 1.5,
                             "wobbleDegrees": 2.5, "zoomDecay": 0.35, "beatPunch": 0.9, "pushInSeconds": 4, "headroom": 0.2]

func params(_ p: [String: Double]) -> SolverParams {
    var s = SolverParams()
    if let v = p["smoothness"] { s.smoothness = v }
    if let v = p["deadZone"] { s.deadZone = v }
    if let v = p["cropSize"] { s.cropSize = v }
    if let v = p["bounceStrength"] { s.bounceStrength = v }
    if let v = p["wobbleDegrees"] { s.wobbleDegrees = v }
    if let v = p["zoomDecay"] { s.zoomDecay = v }
    if let v = p["beatPunch"] { s.beatPunch = v }
    if let v = p["pushInSeconds"] { s.pushInSeconds = v }
    if let v = p["headroom"] { s.headroom = v }
    return s
}

var scenarios: [[String: Any]] = []
let modes: [CaptureMode] = [.follow, .bounce, .beatSync, .pushIn]
for (pname, p) in [("default", [String: Double]()), ("hot", hot)] {
    for mode in modes {
        for fps in [30.0, 60.0] {
            var solver = CropSolver(frameSize: CGSize(width: 2160, height: 3840), params: params(p))
            solver.mode = mode
            solver.beats = stride(from: 0.0, to: 20, by: 0.45).enumerated().map { Beat(time: $1, strength: $0 % 2 == 0 ? 1 : 0.6) }
            var frames: [[Double]] = []
            var snap: TrackingSnapshot?
            var i = 0
            var t = 0.0
            while t < 12 {
                if i == Int(fps) { solver.startTake(at: t) }        // take starts at 1 s
                if i % Int(fps / 15) == 0 {                           // tracker updates at 15 Hz
                    let shoulder = Int(t * 2) % 3 == 0 ? nil : CGPoint(x: face(at: t).midX + 50, y: face(at: t).maxY + 300)
                    snap = TrackingSnapshot(time: t, face: faceVisible(t) ? face(at: t) : nil, shoulderMid: shoulder)
                }
                let w = solver.step(time: t, tracking: snap, energy: energy(at: t))
                frames.append([Double(w.center.x), Double(w.center.y), Double(w.size.width), Double(w.size.height), w.angle, w.zoom])
                i += 1
                t = Double(i) / fps
            }
            scenarios.append(["params": p, "paramsName": pname, "mode": mode.rawValue, "fps": fps, "frames": frames])
        }
    }
}
write("crop_solver.json", ["frameWidth": 2160, "frameHeight": 3840, "scenarios": scenarios])

// MARK: MotionEnergy scenario

func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
var me = MotionEnergy(sensitivity: 1.3)
var energyOut: [[Double]] = []
var t = 0.0
var k = 0
while t < 8 {
    if k % 3 == 0 && !(t > 5.5 && t < 6.5) {
        let wx = 900 + 300 * sin(t * 6), wy = 2400 + 200 * sin(t * 4)
        var obs = EnergyObservation(time: t, faceCenter: pt(1080 + 30 * sin(t), 1300), faceHeight: 420)
        if !(t > 2.5 && t < 3.5) {
            obs.hands = [[pt(wx, wy), pt(wx + 40, wy - 60), nil, pt(wx + 10, wy - 90), pt(wx - 10, wy - 85), nil]]
        }
        if !(t > 3.2 && t < 4.2) {
            obs.rightWrist = pt(wx, wy + 10)
            obs.leftElbow = pt(700 + 50 * sin(t * 3), 2600)
        }
        me.ingest(obs, frameHeight: 3840)
    }
    let v = me.step(time: t)
    let src: Double = { switch me.source { case .hands: return 0; case .body: return 1; case .face: return 2; case .none: return 3 } }()
    energyOut.append([v, src])
    k += 1
    t = Double(k) / 60
}
write("motion_energy.json", ["sensitivity": 1.3, "steps": energyOut])

// MARK: BeatDetector (deterministic click tracks, no random noise)

func clickTrack(bpm: Double, seconds: Double, sr: Double) -> [Float] {
    var s = (0..<Int(seconds * sr)).map { i in Float(0.01 * sin(Double(i) * 0.731) * sin(Double(i) * 0.0123)) }
    var c = 0.5
    while c < seconds - 0.1 {
        let i0 = Int(c * sr)
        for j in 0..<Int(0.02 * sr) where i0 + j < s.count {
            s[i0 + j] += Float(exp(-Double(j) / (0.003 * sr)) * sin(2 * .pi * 1800 * Double(j) / sr) * 0.8)
        }
        c += 60 / bpm
    }
    return s
}

var beatCases: [[String: Any]] = []
for (bpm, sr) in [(90.0, 22050.0), (140.0, 22050.0), (122.0, 44100.0)] {
    let a = BeatDetector.analyze(samples: clickTrack(bpm: bpm, seconds: 20, sr: sr), sampleRate: sr)
    beatCases.append(["bpm": bpm, "sampleRate": sr, "seconds": 20, "detectedBpm": a.bpm,
                      "beats": a.beats.map { [$0.time, $0.strength] }])
}
write("beat_detector.json", ["cases": beatCases])
