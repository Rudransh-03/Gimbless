import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct RecordView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(SettingKey.mode) private var modeRaw = SettingDefault.mode
    @AppStorage(SettingKey.showDebug) private var showDebug = SettingDefault.showDebug
    @AppStorage(SettingKey.mirrorSaved) private var mirrorSaved = SettingDefault.mirrorSaved
    @AppStorage(SettingKey.use60fps) private var use60fps = SettingDefault.use60fps

    @State private var showSettings = false
    @State private var replayItem: PhotosPickerItem?
    @State private var loadingReplay = false

    private var mode: CaptureMode { CaptureMode(rawValue: modeRaw) ?? .follow }

    /// Stock screenshot footage frames faces high; the placement hint isn't meant for it.
    private var hideEdgeHint: Bool {
        #if DEBUG
        return DemoSource.videoPath != nil
        #else
        return false
        #endif
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PreviewView(box: model.pipeline.preview, renderer: model.renderer, flip: !mirrorSaved,
                        fps: model.formatInfo?.fps ?? 30)
                .aspectRatio(9.0 / 16.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()

            cameraMessage

            VStack(spacing: 10) {
                topBar
                if let hint = model.debug.edgeHint, !model.isRecording, !hideEdgeHint {
                    Label(hint, systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.orange.opacity(0.85), in: Capsule())
                        .foregroundStyle(.black)
                }
                if showDebug {
                    HStack {
                        DebugOverlayView(info: model.debug, syncErrorMs: model.syncErrorMs)
                        Spacer()
                    }
                }
                Spacer()
                if mode == .beatSync, !model.isRecording {
                    BeatSyncPanel()
                }
                bottomBar
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if let n = model.countdown {
                Text("\(n)")
                    .font(.system(size: 140, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(radius: 12)
                    .transition(.scale)
                    .id(n)
            }

            if let toast = model.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 150)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.countdown)
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .statusBarHidden(model.isRecording)
        .persistentSystemOverlays(model.isRecording ? .hidden : .automatic)
        .sheet(isPresented: $showSettings) { SettingsView() }
        .onAppear {
            model.onAppear()
            #if DEBUG
            if DemoSource.has("-FCDemoShowSettings") { showSettings = true }
            #endif
        }
        .onChange(of: replayItem) { _, item in
            guard let item else { return }
            loadingReplay = true
            Task {
                let movie = try? await item.loadTransferable(type: PickedMovie.self)
                loadingReplay = false
                replayItem = nil
                if let movie { model.startReplay(url: movie.url) } else { model.showToast("Could not load that video") }
            }
        }
    }

    // MARK: pieces

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { showSettings = true } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 36, height: 36)
            }
            .disabled(model.isRecording)

            Picker("Mode", selection: $modeRaw) {
                ForEach(CaptureMode.allCases) { m in Text(m.title).tag(m.rawValue) }
            }
            .pickerStyle(.segmented)
            .disabled(model.isRecording || model.countdown != nil)

            Button { showDebug.toggle() } label: {
                Image(systemName: showDebug ? "ladybug.fill" : "ladybug").frame(width: 36, height: 36)
            }
        }
        .tint(.white)
        .opacity(model.isRecording ? 0.35 : 1)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if model.isRecording {
                    Circle().fill(.red).frame(width: 8, height: 8)
                }
                Text(timeString(model.elapsed))
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .foregroundStyle(model.isRecording ? .white : .white.opacity(0.6))
                statusChips
            }

            HStack {
                replayButton.frame(width: 64)
                Spacer()
                RecordButton(recording: model.isRecording, armed: model.countdown != nil) {
                    model.recordTapped()
                }
                .disabled(model.replayActive || model.cameraState != .running)
                Spacer()
                Button {
                    use60fps.toggle()
                } label: {
                    Text(use60fps ? "60" : "30")
                        .font(.system(.headline, design: .rounded).weight(.bold))
                        .frame(width: 48, height: 48)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .tint(.white)
                .disabled(model.isRecording)
                .frame(width: 64)
            }
        }
    }

    @ViewBuilder private var statusChips: some View {
        if let f = model.formatInfo {
            // verbatim: a plain interpolated Int would be localised ("3,840p").
            Text(verbatim: "\(max(f.width, f.height))p·\(f.fps)\(f.hdr ? " HDR" : "")")
                .font(.caption2.monospaced())
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.white.opacity(0.12), in: Capsule())
        }
        if model.thermal == .serious || model.thermal == .critical {
            Label(model.thermal == .critical ? "Hot" : "Warm", systemImage: "thermometer.high")
                .font(.caption2)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.orange.opacity(0.35), in: Capsule())
        }
    }

    @ViewBuilder private var replayButton: some View {
        if model.replayActive {
            Button { model.stopReplay() } label: {
                Image(systemName: "xmark.circle.fill").font(.title)
            }
            .tint(.white)
        } else {
            PhotosPicker(selection: $replayItem, matching: .videos) {
                if loadingReplay {
                    ProgressView()
                } else {
                    Image(systemName: "film.stack").font(.title2)
                }
            }
            .tint(.white)
            .disabled(model.isRecording)
        }
    }

    @ViewBuilder private var cameraMessage: some View {
        switch model.cameraState {
        case .denied:
            message("Camera access is off.", action: "Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        case .unavailable where !model.replayActive:
            message("No camera here. Use Replay (film icon) to run tracking on a video.", action: nil, perform: nil)
        case .failed(let why):
            message("Camera failed: \(why)", action: nil, perform: nil)
        default:
            EmptyView()
        }
    }

    private func message(_ text: String, action: String?, perform: (() -> Void)?) -> some View {
        VStack(spacing: 12) {
            Text(text).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.8))
            if let action, let perform { Button(action, action: perform).buttonStyle(.borderedProminent) }
        }
        .padding(32)
    }

    private func timeString(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d.%d", s / 60, s % 60, Int((t - Double(s)) * 10))
    }
}

struct RecordButton: View {
    var recording: Bool
    var armed: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(.white, lineWidth: 5).frame(width: 82, height: 82)
                RoundedRectangle(cornerRadius: recording ? 8 : 34)
                    .fill(armed ? .orange : .red)
                    .frame(width: recording ? 34 : 68, height: recording ? 34 : 68)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: recording)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recording ? "Stop recording" : "Start recording")
    }
}

/// Video picked from Photos, copied into the sandbox.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("replay-" + received.file.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}
