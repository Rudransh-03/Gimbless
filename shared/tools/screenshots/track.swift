// Offline tracking for screenshot footage: runs Apple Vision (face + body + hand pose) on a
// video at 15 Hz on the Mac and writes JSON the app's DEBUG demo mode replays in sync
// (`-FCDemoTrack <json>`), because Vision returns nothing in the iOS Simulator.
// Usage: track <video> <out.json>
import AVFoundation
import Foundation
import Vision

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let asset = AVURLAsset(url: input)
let track = asset.tracks(withMediaType: .video)[0]
let natural = track.naturalSize.applying(track.preferredTransform)
let W = abs(natural.width), H = abs(natural.height)
let reader = try! AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(out)
reader.startReading()

func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
    switch Int((atan2(t.b, t.a) * 180 / .pi).rounded()) {
    case 90: return .right
    case -90: return .left
    case 180, -180: return .down
    default: return .up
    }
}
let orient = orientation(track.preferredTransform)

var frames: [[String: Any]] = []
var lastT = -1.0
while let sb = out.copyNextSampleBuffer() {
    let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
    guard t - lastT >= 1.0 / 15 - 0.001, let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
    lastT = t
    let face = VNDetectFaceRectanglesRequest()
    let body = VNDetectHumanBodyPoseRequest()
    let hands = VNDetectHumanHandPoseRequest()
    hands.maximumHandCount = 2
    try? VNImageRequestHandler(cvPixelBuffer: pb, orientation: orient).perform([face, body, hands])
    func px(_ p: CGPoint) -> [Double] { [Double(p.x * W), Double((1 - p.y) * H)] }
    var f: [String: Any] = ["t": t]
    if let b = (face.results ?? []).max(by: { $0.boundingBox.width < $1.boundingBox.width })?.boundingBox {
        f["face"] = [Double(b.minX * W), Double((1 - b.maxY) * H), Double(b.width * W), Double(b.height * H)]
    }
    if let pose = body.results?.first, let pts = try? pose.recognizedPoints(.all) {
        func j(_ n: VNHumanBodyPoseObservation.JointName) -> [Double]? {
            guard let p = pts[n], p.confidence > 0.3 else { return nil }
            return px(p.location)
        }
        if let l = j(.leftShoulder), let r = j(.rightShoulder) { f["shoulder"] = [(l[0] + r[0]) / 2, (l[1] + r[1]) / 2] }
        f["lw"] = j(.leftWrist); f["rw"] = j(.rightWrist); f["le"] = j(.leftElbow); f["re"] = j(.rightElbow)
    }
    var hs: [[Any]] = []
    for h in hands.results ?? [] {
        guard let pts = try? h.recognizedPoints(.all) else { continue }
        let order: [VNHumanHandPoseObservation.JointName] = [.wrist, .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
        hs.append(order.map { n -> Any in
            guard let p = pts[n], p.confidence > 0.3 else { return NSNull() }
            return px(p.location)
        })
    }
    f["hands"] = hs
    frames.append(f)
}
let json: [String: Any] = ["width": Double(W), "height": Double(H), "duration": asset.duration.seconds, "frames": frames]
try! JSONSerialization.data(withJSONObject: json).write(to: output)
let withFace = frames.filter { $0["face"] != nil }.count
print("\(input.lastPathComponent): \(frames.count) samples, face in \(withFace), \(Int(W))x\(Int(H))")
