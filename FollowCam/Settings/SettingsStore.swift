import Foundation

/// UserDefaults keys shared by @AppStorage in the views and the capture pipeline.
enum SettingKey {
    static let mode = "mode"
    static let smoothness = "followSmoothness"
    static let deadZone = "deadZone"
    static let cropSize = "cropSize"
    static let framingHeight = "framingHeight"
    static let bounceStrength = "bounceStrength"
    static let wobble = "wobbleDegrees"
    static let zoomDecay = "punchZoomOut"
    static let energySensitivity = "energySensitivity"
    static let beatPunch = "beatPunch"
    static let pushInSeconds = "pushInSeconds"
    static let use60fps = "use60fps"
    static let hdrVideo = "hdrVideo"
    static let autoLowLightFps = "autoLowLightFps"
    static let mirrorSaved = "mirrorSaved"
    static let lockExposure = "lockExposure"
    static let keepMicAudio = "keepMicAudio"
    static let countdown = "countdown"
    static let showDebug = "showDebug"

    /// Keys that "Reset to defaults" clears (mode and debug toggle are left alone).
    static let tunables = [smoothness, deadZone, cropSize, framingHeight, bounceStrength, wobble, zoomDecay,
                           energySensitivity, beatPunch, pushInSeconds, use60fps, hdrVideo, autoLowLightFps, mirrorSaved,
                           lockExposure, keepMicAudio, countdown]
}

enum SettingDefault {
    static let mode = CaptureMode.follow.rawValue
    static let smoothness = 0.55
    static let deadZone = 0.04
    static let cropSize = 0.75
    static let framingHeight = 0.12
    static let bounceStrength = 0.6
    static let wobble = 1.2
    static let zoomDecay = 0.4
    static let energySensitivity = 1.0
    static let beatPunch = 0.6
    static let pushInSeconds = 15.0
    static let use60fps = false
    static let hdrVideo = true
    static let autoLowLightFps = true
    static let mirrorSaved = false
    static let lockExposure = true
    static let keepMicAudio = true
    static let countdown = true
    static let showDebug = false
}

/// Plain value copy of the settings for the capture queue.
struct SettingsSnapshot: Equatable {
    var mode: CaptureMode
    var solver: SolverParams
    var energySensitivity: Double
    var use60fps: Bool
    var hdrVideo: Bool
    var autoLowLightFps: Bool
    var mirrorSaved: Bool
    var lockExposure: Bool
    var keepMicAudio: Bool
    var countdown: Bool
}

enum SettingsStore {
    static func registerDefaults(_ defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            SettingKey.mode: SettingDefault.mode,
            SettingKey.smoothness: SettingDefault.smoothness,
            SettingKey.deadZone: SettingDefault.deadZone,
            SettingKey.cropSize: SettingDefault.cropSize,
            SettingKey.framingHeight: SettingDefault.framingHeight,
            SettingKey.bounceStrength: SettingDefault.bounceStrength,
            SettingKey.wobble: SettingDefault.wobble,
            SettingKey.zoomDecay: SettingDefault.zoomDecay,
            SettingKey.energySensitivity: SettingDefault.energySensitivity,
            SettingKey.beatPunch: SettingDefault.beatPunch,
            SettingKey.pushInSeconds: SettingDefault.pushInSeconds,
            SettingKey.use60fps: SettingDefault.use60fps,
            SettingKey.hdrVideo: SettingDefault.hdrVideo,
            SettingKey.autoLowLightFps: SettingDefault.autoLowLightFps,
            SettingKey.mirrorSaved: SettingDefault.mirrorSaved,
            SettingKey.lockExposure: SettingDefault.lockExposure,
            SettingKey.keepMicAudio: SettingDefault.keepMicAudio,
            SettingKey.countdown: SettingDefault.countdown,
            SettingKey.showDebug: SettingDefault.showDebug,
        ])
    }

    static func snapshot(_ d: UserDefaults = .standard) -> SettingsSnapshot {
        var p = SolverParams()
        p.smoothness = d.double(forKey: SettingKey.smoothness)
        p.deadZone = d.double(forKey: SettingKey.deadZone)
        p.cropSize = d.double(forKey: SettingKey.cropSize)
        p.headroom = d.double(forKey: SettingKey.framingHeight)
        p.bounceStrength = d.double(forKey: SettingKey.bounceStrength)
        p.wobbleDegrees = d.double(forKey: SettingKey.wobble)
        p.zoomDecay = d.double(forKey: SettingKey.zoomDecay)
        p.beatPunch = d.double(forKey: SettingKey.beatPunch)
        p.pushInSeconds = d.double(forKey: SettingKey.pushInSeconds)
        return SettingsSnapshot(
            mode: CaptureMode(rawValue: d.string(forKey: SettingKey.mode) ?? "") ?? .follow,
            solver: p,
            energySensitivity: d.double(forKey: SettingKey.energySensitivity),
            use60fps: d.bool(forKey: SettingKey.use60fps),
            hdrVideo: d.bool(forKey: SettingKey.hdrVideo),
            autoLowLightFps: d.bool(forKey: SettingKey.autoLowLightFps),
            mirrorSaved: d.bool(forKey: SettingKey.mirrorSaved),
            lockExposure: d.bool(forKey: SettingKey.lockExposure),
            keepMicAudio: d.bool(forKey: SettingKey.keepMicAudio),
            countdown: d.bool(forKey: SettingKey.countdown)
        )
    }

    static func resetToDefaults(_ d: UserDefaults = .standard) {
        for key in SettingKey.tunables { d.removeObject(forKey: key) }
    }
}
