// Records a USB-connected iPhone's screen (and audio) on the Mac through the
// CoreMediaIO screen-capture device QuickTime uses. Used for App Review demo videos.
//
//   swiftc -O scripts/iphone-screen-record.swift -o /tmp/iphone-rec
//   /tmp/iphone-rec out.mov [stopfile] [maxSeconds]
//   IPHONE_REC_AUDIO=1 /tmp/iphone-rec ...   # also capture the phone's audio
//
// Audio capture makes the Mac an audio route for the phone, which iOS announces
// with a "connecting headphones?" prompt and which can drop an xcodebuild/XCUITest
// connection mid-run, so it is off by default.
// Writes H.264 (+ AAC) at the phone's native resolution. Recording stops when
// `stopfile` appears, on SIGINT/SIGTERM, or after maxSeconds (default 600).
// Needs the terminal app to have Camera permission; the phone must be unlocked.
import AVFoundation
import CoreMediaIO
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: iphone-rec out.mov [stopfile] [maxSeconds]")
    exit(2)
}
let outURL = URL(fileURLWithPath: args[1])
let stopFile = args.count > 2 && !args[2].isEmpty ? args[2] : nil
let maxSeconds = args.count > 3 ? Double(args[3]) ?? 600 : 600

// Opt in to iOS screen-capture devices; they show up a few seconds later.
var prop = CMIOObjectPropertyAddress(
    mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
var allow: UInt32 = 1
CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &prop, 0, nil,
                          UInt32(MemoryLayout<UInt32>.size), &allow)

func screenDevice() -> AVCaptureDevice? {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices.first
}
var device: AVCaptureDevice?
let deadline = Date().addingTimeInterval(30)
while device == nil && Date() < deadline {
    device = screenDevice()
    if device == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
}
guard let device else { print("no iPhone screen-capture device (USB connected and unlocked?)"); exit(1) }
print("device: \(device.localizedName)")

let wantsAudio = ProcessInfo.processInfo.environment["IPHONE_REC_AUDIO"] == "1"

final class Writer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let url: URL
    let queue = DispatchQueue(label: "writer")
    var writer: AVAssetWriter?
    var video: AVAssetWriterInput?
    var audio: AVAssetWriterInput?
    var started = false
    var stopping = false
    var frames = 0

    init(url: URL) { self.url = url }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopping else { return }
        if output is AVCaptureVideoDataOutput {
            if writer == nil, let ib = CMSampleBufferGetImageBuffer(sb) { setUp(width: CVPixelBufferGetWidth(ib), height: CVPixelBufferGetHeight(ib)) }
            guard let writer, let video else { return }
            if !started {
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb))
                started = true
                print("recording started")
            }
            if video.isReadyForMoreMediaData, video.append(sb) { frames += 1 }
        } else if started, let audio, audio.isReadyForMoreMediaData {
            audio.append(sb)
        }
    }

    private func setUp(width: Int, height: Int) {
        try? FileManager.default.removeItem(at: url)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]])
        v.expectsMediaDataInRealTime = true
        let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000,
            AVEncoderBitRateKey: 160_000])
        a.expectsMediaDataInRealTime = true
        w.add(v)
        if wantsAudio { w.add(a) }
        guard w.startWriting() else { print("writer failed: \(String(describing: w.error))"); return }
        writer = w; video = v; audio = wantsAudio ? a : nil
        print("writing \(width)x\(height)")
    }

    func finish(_ done: @escaping () -> Void) {
        queue.async {
            self.stopping = true
            guard let writer = self.writer, self.started else { done(); return }
            self.video?.markAsFinished(); self.audio?.markAsFinished()
            writer.finishWriting {
                if writer.status != .completed { print("finish error: \(String(describing: writer.error))") }
                done()
            }
        }
    }
}

let session = AVCaptureSession()
guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { print("cannot add input"); exit(1) }
session.addInput(input)
let sink = Writer(url: outURL)
let videoOut = AVCaptureVideoDataOutput()
videoOut.alwaysDiscardsLateVideoFrames = false
videoOut.setSampleBufferDelegate(sink, queue: sink.queue)
session.addOutput(videoOut)
let audioOut = AVCaptureAudioDataOutput()
if ProcessInfo.processInfo.environment["IPHONE_REC_AUDIO"] == "1", session.canAddOutput(audioOut) {
    audioOut.setSampleBufferDelegate(sink, queue: sink.queue)
    session.addOutput(audioOut)
}
session.startRunning()

var stopRequested = false
signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
let signalSources = [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { stopRequested = true }
    s.resume()
    return s
}
_ = signalSources

let start = Date()
while !stopRequested && Date().timeIntervalSince(start) < maxSeconds {
    if let stopFile, FileManager.default.fileExists(atPath: stopFile) { break }
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
}
var finished = false
sink.finish { finished = true }
while !finished { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
session.stopRunning()
print("saved \(outURL.path): \(sink.frames) frames, \(Int(Date().timeIntervalSince(start))) s")
