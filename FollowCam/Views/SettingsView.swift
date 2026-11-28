import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(SettingKey.smoothness) private var smoothness = SettingDefault.smoothness
    @AppStorage(SettingKey.deadZone) private var deadZone = SettingDefault.deadZone
    @AppStorage(SettingKey.cropSize) private var cropSize = SettingDefault.cropSize
    @AppStorage(SettingKey.framingHeight) private var framingHeight = SettingDefault.framingHeight
    @AppStorage(SettingKey.bounceStrength) private var bounceStrength = SettingDefault.bounceStrength
    @AppStorage(SettingKey.wobble) private var wobble = SettingDefault.wobble
    @AppStorage(SettingKey.zoomDecay) private var zoomDecay = SettingDefault.zoomDecay
    @AppStorage(SettingKey.energySensitivity) private var energySensitivity = SettingDefault.energySensitivity
    @AppStorage(SettingKey.beatPunch) private var beatPunch = SettingDefault.beatPunch
    @AppStorage(SettingKey.pushInSeconds) private var pushInSeconds = SettingDefault.pushInSeconds
    @AppStorage(SettingKey.use60fps) private var use60fps = SettingDefault.use60fps
    @AppStorage(SettingKey.hdrVideo) private var hdrVideo = SettingDefault.hdrVideo
    @AppStorage(SettingKey.autoLowLightFps) private var autoLowLightFps = SettingDefault.autoLowLightFps
    @AppStorage(SettingKey.mirrorSaved) private var mirrorSaved = SettingDefault.mirrorSaved
    @AppStorage(SettingKey.lockExposure) private var lockExposure = SettingDefault.lockExposure
    @AppStorage(SettingKey.keepMicAudio) private var keepMicAudio = SettingDefault.keepMicAudio
    @AppStorage(SettingKey.countdown) private var countdown = SettingDefault.countdown

    var body: some View {
        NavigationStack {
            Form {
                Section("Follow") {
                    slider("Follow smoothness", $smoothness, 0...1, "%.2f", hint: "higher = floatier")
                    slider("Dead zone", $deadZone, 0...0.15, "%.2f", hint: "ignores small head bobs")
                    slider("Crop size", $cropSize, 0.5...0.85, "%.2f", hint: "share of the full frame (higher = wider shot)")
                    slider("Framing height", $framingHeight, 0...0.3, "%.2f", hint: "higher = face higher in shot, more body below")
                }
                Section("Bounce") {
                    slider("Bounce strength", $bounceStrength, 0...2, "%.2f", hint: "sway + punch size; above 1 = extra bouncy")
                    slider("Wobble", $wobble, 0...3, "%.1f°")
                    slider("Zoom ease-out", $zoomDecay, 0.2...1.0, "%.2f s", hint: "how fast a punch zooms back out")
                    slider("Energy sensitivity", $energySensitivity, 0.25...2, "%.2f")
                }
                Section("Beat Sync / Push-In") {
                    slider("Beat punch", $beatPunch, 0...1, "%.2f")
                    slider("Push-in length", $pushInSeconds, 5...60, "%.0f s")
                }
                Section("Capture") {
                    Toggle("60 fps (if supported)", isOn: $use60fps)
                    Toggle("HDR video (10-bit, like the Camera app)", isOn: $hdrVideo)
                    Toggle("Auto low-light FPS (like Camera app)", isOn: $autoLowLightFps)
                    Toggle("Mirror saved video", isOn: $mirrorSaved)
                    Toggle("Lock exposure while recording", isOn: $lockExposure)
                    Toggle("3-2-1 countdown", isOn: $countdown)
                    Toggle("Keep mic audio (sync reference)", isOn: $keepMicAudio)
                }
                Section {
                    Button("Reset to defaults", role: .destructive) { SettingsStore.resetToDefaults() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        _ format: String, hint: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
            if let hint { Text(hint).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}
