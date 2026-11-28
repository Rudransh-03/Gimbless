import SwiftUI

/// Full-frame thumbnail with the crop rectangle, face box, hand/body points and energy.
struct DebugOverlayView: View {
    let info: DebugInfo
    let syncErrorMs: Double?

    private let thumbWidth: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            thumbnail
            energyBar
            Group {
                Text(String(format: "vision %.0f Hz  %.0f ms", info.visionHz, info.visionMs))
                Text(String(format: "render %.0f fps  zoom %.2f/%.2f", info.renderFps, info.window?.zoom ?? 1, info.zoomCap))
                Text("energy src: \(info.energySource.rawValue)")
                if let s = syncErrorMs { Text(String(format: "sync err %+.1f ms", s)) }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.white.opacity(0.85))
        }
        .padding(8)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    }

    private var thumbHeight: CGFloat {
        guard info.sourceSize.width > 0 else { return thumbWidth * 16 / 9 }
        return thumbWidth * info.sourceSize.height / info.sourceSize.width
    }

    private var thumbnail: some View {
        ZStack(alignment: .topLeading) {
            if let img = info.thumbnail {
                Image(decorative: img, scale: 1).resizable()
            } else {
                Color.gray.opacity(0.3)
            }
            Canvas { ctx, size in
                guard info.sourceSize.width > 0 else { return }
                let k = size.width / info.sourceSize.width
                func map(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }

                if let w = info.window {
                    var path = Path()
                    let c = w.corners.map(map)
                    path.move(to: c[0])
                    for p in c.dropFirst() { path.addLine(to: p) }
                    path.closeSubpath()
                    ctx.stroke(path, with: .color(.yellow), lineWidth: 1.5)
                }
                if let f = info.face {
                    let r = CGRect(x: f.minX * k, y: f.minY * k, width: f.width * k, height: f.height * k)
                    ctx.stroke(Path(r), with: .color(.green), lineWidth: 1.2)
                }
                for p in info.body {
                    let q = map(p)
                    ctx.fill(Path(ellipseIn: CGRect(x: q.x - 1.5, y: q.y - 1.5, width: 3, height: 3)), with: .color(.cyan))
                }
                for p in info.hands {
                    let q = map(p)
                    ctx.fill(Path(ellipseIn: CGRect(x: q.x - 1.5, y: q.y - 1.5, width: 3, height: 3)), with: .color(.pink))
                }
            }
        }
        .frame(width: thumbWidth, height: thumbHeight)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var energyBar: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.15))
            Capsule().fill(LinearGradient(colors: [.green, .yellow, .red], startPoint: .leading, endPoint: .trailing))
                .frame(width: thumbWidth * CGFloat(min(max(info.energy, 0), 1)))
        }
        .frame(width: thumbWidth, height: 6)
    }
}
