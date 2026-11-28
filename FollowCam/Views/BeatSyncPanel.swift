import SwiftUI
import UniformTypeIdentifiers

struct BeatSyncPanel: View {
    @EnvironmentObject private var model: AppModel
    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "music.note")
                Text(model.songTitle ?? "No song picked")
                    .lineLimit(1)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button(model.songTitle == nil ? "Pick song" : "Change") { picking = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if model.analyzing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding beats…").font(.caption)
                }
            } else if let a = model.analysis {
                HStack {
                    Text("beats found: \(a.beats.count), BPM: \(String(format: "%.1f", a.bpm))")
                        .font(.caption.monospaced())
                    Spacer()
                    Button {
                        model.previewTick()
                    } label: {
                        Label("Tick", systemImage: "metronome")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Text("Song starts with the take. Video frame 0 = song 0:00.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { model.songPicked(url) }
        }
    }
}
