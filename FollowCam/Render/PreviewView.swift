import CoreImage
import MetalKit
import SwiftUI

/// Latest rendered output buffer, handed from the capture queue to the preview.
final class FrameBox {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var serial: UInt64 = 0

    func put(_ pb: CVPixelBuffer) {
        lock.lock(); buffer = pb; serial &+= 1; lock.unlock()
    }

    func get() -> (CVPixelBuffer?, UInt64) {
        lock.lock(); defer { lock.unlock() }
        return (buffer, serial)
    }

    func clear() {
        lock.lock(); buffer = nil; serial &+= 1; lock.unlock()
    }
}

/// MTKView that draws the exact buffers being recorded (aspect-fit), mirrored like a selfie.
struct PreviewView: UIViewRepresentable {
    let box: FrameBox
    let renderer: Renderer
    /// Flip horizontally on screen (true when the saved file is not mirrored).
    var flip: Bool
    /// Camera frame rate; each frame is held on screen for exactly one frame period.
    var fps: Int = 30

    func makeCoordinator() -> Coordinator { Coordinator(box: box, renderer: renderer) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.framebufferOnly = false
        // Extended dynamic range: HDR highlights use the screen's extra brightness, like the
        // Camera app's viewfinder. SDR content renders the same as before.
        view.colorPixelFormat = .rgba16Float
        if let layer = view.layer as? CAMetalLayer {
            layer.wantsExtendedDynamicRangeContent = true
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        }
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.backgroundColor = .black
        view.delegate = context.coordinator
        context.coordinator.queue = renderer.device?.makeCommandQueue()
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.flip = flip
        context.coordinator.fps = fps
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let box: FrameBox
        let renderer: Renderer
        var queue: MTLCommandQueue?
        var flip = true
        var fps = 30
        private let displaySpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        private var drawnSerial: UInt64 = .max
        private var drawnFlip = true
        private var sizeChanged = true

        init(box: FrameBox, renderer: Renderer) {
            self.box = box
            self.renderer = renderer
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { sizeChanged = true }

        func draw(in view: MTKView) {
            let (buffer, serial) = box.get()
            guard serial != drawnSerial || flip != drawnFlip || sizeChanged else { return }
            guard let queue, let drawable = view.currentDrawable,
                  let cb = queue.makeCommandBuffer() else { return }
            drawnSerial = serial
            drawnFlip = flip
            sizeChanged = false

            let ds = view.drawableSize
            let dest = CIRenderDestination(width: Int(ds.width), height: Int(ds.height),
                                           pixelFormat: view.colorPixelFormat, commandBuffer: cb) { drawable.texture }
            dest.colorSpace = displaySpace
            var image = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: ds))
            if let buffer {
                let src = CIImage(cvPixelBuffer: buffer)
                let e = src.extent
                let s = min(ds.width / e.width, ds.height / e.height)
                var t = CGAffineTransform(translationX: -e.width / 2, y: -e.height / 2)
                t = t.concatenating(CGAffineTransform(scaleX: flip ? -s : s, y: s))
                t = t.concatenating(CGAffineTransform(translationX: ds.width / 2, y: ds.height / 2))
                image = src.transformed(by: t).composited(over: image)
            }
            _ = try? renderer.context.startTask(toRender: image, from: CGRect(origin: .zero, size: ds), to: dest, at: .zero)
            // Even pacing: hold every frame for one full camera frame period, so frames that
            // arrive a little early or late don't show for 1 or 3 refreshes (judder).
            #if targetEnvironment(simulator)
            cb.present(drawable)
            #else
            let hold = 1.0 / Double(max(fps, 1))
            cb.addScheduledHandler { _ in drawable.present(afterMinimumDuration: hold) }
            #endif
            cb.commit()
        }
    }
}
