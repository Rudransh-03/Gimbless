import CoreImage
import CoreVideo
import Metal

/// Core Image on Metal: crops/rotates/scales the upright source into 1080x1920 buffers
/// (shared by preview and writer) and makes the small copy Vision runs on.
///
/// Two output kinds:
/// - HDR: 10-bit 4:2:0 ('x420'), BT.2020 primaries, HLG transfer, like the Camera app's HDR video.
/// - SDR: 8-bit BGRA tagged BT.709.
final class Renderer {
    static let outputSize = CGSize(width: 1080, height: 1920)

    let device: MTLDevice?
    let context: CIContext
    private var sdrPool: CVPixelBufferPool?
    private var hdrPool: CVPixelBufferPool?
    private var smallPool: CVPixelBufferPool?
    private var smallSize: CGSize = .zero
    private let sdrSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
    private let hlgSpace = CGColorSpace(name: CGColorSpace.itur_2100_HLG) ?? CGColorSpaceCreateDeviceRGB()

    init() {
        device = MTLCreateSystemDefaultDevice()
        // Half-float working format keeps HDR highlights and 10-bit precision through the crop.
        let options: [CIContextOption: Any] = [
            .cacheIntermediates: false,
            .name: "FollowCam",
            .workingFormat: CIFormat.RGBAh,
        ]
        if let device {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
        sdrPool = Self.makePool(size: Self.outputSize, format: kCVPixelFormatType_32BGRA, minCount: 8)
        hdrPool = Self.makePool(size: Self.outputSize, format: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, minCount: 8)
    }

    private static func makePool(size: CGSize, format: OSType, minCount: Int) -> CVPixelBufferPool? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: minCount] as CFDictionary,
                                attrs as CFDictionary, &pool)
        return pool
    }

    /// True for 10-bit camera buffers (the HLG HDR formats).
    static func isHDR(_ buffer: CVPixelBuffer) -> Bool {
        let f = CVPixelBufferGetPixelFormatType(buffer)
        return f == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || f == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    /// Upright CIImage with its extent at the origin.
    static func upright(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CIImage {
        var img = CIImage(cvPixelBuffer: buffer)
        if orientation != .up { img = img.oriented(orientation) }
        let o = img.extent.origin
        if o != .zero { img = img.transformed(by: CGAffineTransform(translationX: -o.x, y: -o.y)) }
        return img
    }

    /// The crop window (top-left source pixels) mapped onto the 1080x1920 output.
    /// Lanczos for the downscale (sharper than bilinear), then the small roll at output size.
    static func cropped(_ image: CIImage, window: CropWindow, mirror: Bool) -> CIImage {
        let out = outputSize
        let H = Double(image.extent.height)
        let s = Double(out.width) / Double(window.size.width)

        // Bounding box of the rotated window in Core Image (y-up) coordinates, plus a margin
        // for the filter kernel.
        let ys = window.corners.map { H - Double($0.y) }, xs = window.corners.map { Double($0.x) }
        let bbox = CGRect(x: xs.min()! - 8, y: ys.min()! - 8,
                          width: xs.max()! - xs.min()! + 16, height: ys.max()! - ys.min()! + 16)

        var img = image.clampedToExtent().cropped(to: bbox)
        img = img.transformed(by: CGAffineTransform(translationX: -window.center.x, y: -(H - Double(window.center.y))))
        img = img.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: s,
            kCIInputAspectRatioKey: 1.0,
        ])
        // Core Image is y-up; a clockwise angle in y-down space is counter-clockwise here.
        var t = CGAffineTransform(rotationAngle: window.angle)
        if mirror { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        t = t.concatenating(CGAffineTransform(translationX: out.width / 2, y: out.height / 2))
        let rect = CGRect(origin: .zero, size: out)
        return img.transformed(by: t)
            .composited(over: CIImage(color: .black).cropped(to: rect))
            .cropped(to: rect)
    }

    /// Starts rendering on the GPU and returns immediately. Call `task.waitUntilCompleted()`
    /// (off the camera queue) before using the buffer.
    func render(_ image: CIImage, window: CropWindow, mirror: Bool, hdr: Bool) -> (CVPixelBuffer, CIRenderTask)? {
        guard let pool = hdr ? hdrPool : sdrPool else { return nil }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let out = pb else { return nil }
        if hdr { tagHLG(out) } else { tag709(out) }
        let rect = CGRect(origin: .zero, size: Self.outputSize)
        let dest = CIRenderDestination(pixelBuffer: out)
        dest.colorSpace = hdr ? hlgSpace : sdrSpace
        guard let task = try? context.startTask(toRender: Self.cropped(image, window: window, mirror: mirror),
                                                from: rect, to: dest, at: .zero) else { return nil }
        return (out, task)
    }

    /// Upright 8-bit copy with the long side at `longSide` px, for Vision. Vision queue only.
    func downscale(_ image: CIImage, longSide: CGFloat = 640) -> CVPixelBuffer? {
        let e = image.extent
        let scale = longSide / max(e.width, e.height)
        let size = CGSize(width: (e.width * scale).rounded(), height: (e.height * scale).rounded())
        if size != smallSize || smallPool == nil {
            smallPool = Self.makePool(size: size, format: kCVPixelFormatType_32BGRA, minCount: 3)
            smallSize = size
        }
        guard let pool = smallPool else { return nil }
        var pb: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let out = pb else { return nil }
        let img = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dest = CIRenderDestination(pixelBuffer: out)
        dest.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        do {
            let task = try context.startTask(toRender: img, from: CGRect(origin: .zero, size: size), to: dest, at: .zero)
            _ = try task.waitUntilCompleted()
        } catch {
            return nil
        }
        return out
    }

    func cgImage(from buffer: CVPixelBuffer) -> CGImage? {
        let img = CIImage(cvPixelBuffer: buffer)
        return context.createCGImage(img, from: img.extent)
    }

    private func tag709(_ pb: CVPixelBuffer) {
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    private func tagHLG(_ pb: CVPixelBuffer) {
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
    }
}
