// Generates Play store graphics: store/play/play-icon-512.png and store/play/feature-graphic-1024x500.png
// (run with the output directory store/play).
// Usage: storegen <outDir> <icon-1024.png>
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments[1]

func save(_ ctx: CGContext, _ name: String) {
    let url = URL(fileURLWithPath: out).appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    print("wrote \(name)")
}

func background(_ ctx: CGContext, _ w: Int, _ h: Int) {
    let colors = [CGColor(red: 0.07, green: 0.06, blue: 0.16, alpha: 1), CGColor(red: 0.30, green: 0.08, blue: 0.40, alpha: 1)] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
}

/// The app icon (FollowCam/Assets.xcassets/AppIcon.appiconset/icon-1024.png, made by
/// shared/tools/icon), drawn with an iOS-style rounded mask.
let iconImage: CGImage = {
    let url = URL(fileURLWithPath: CommandLine.arguments[2])
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(src, 0, nil)!
}()

func mark(_ ctx: CGContext, rect: CGRect, rounded: Bool) {
    ctx.saveGState()
    if rounded {
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: rect.width * 0.2237, cornerHeight: rect.height * 0.2237, transform: nil))
        ctx.clip()
    }
    ctx.interpolationQuality = .high
    ctx.draw(iconImage, in: rect)
    ctx.restoreGState()
}

func text(_ ctx: CGContext, _ s: String, size: CGFloat, weight: String, at p: CGPoint, alpha: CGFloat = 1) {
    let font = CTFontCreateWithName(weight as CFString, size, nil)
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: alpha),
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    ctx.textPosition = p
    CTLineDraw(line, ctx)
}

func context(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
}

// Play applies its own mask, so the icon goes in full-bleed.
let icon = context(512, 512)
mark(icon, rect: CGRect(x: 0, y: 0, width: 512, height: 512), rounded: false)
save(icon, "play-icon-512.png")

let fg = context(1024, 500)
background(fg, 1024, 500)
mark(fg, rect: CGRect(x: 90, y: 90, width: 320, height: 320), rounded: true)
text(fg, "Gimbless", size: 92, weight: "HelveticaNeue-Bold", at: CGPoint(x: 430, y: 265))
text(fg, "Your phone on a tripod.", size: 34, weight: "HelveticaNeue-Medium", at: CGPoint(x: 434, y: 205), alpha: 0.9)
text(fg, "A camera operator that follows you.", size: 34, weight: "HelveticaNeue-Medium", at: CGPoint(x: 434, y: 160), alpha: 0.9)
save(fg, "feature-graphic-1024x500.png")
