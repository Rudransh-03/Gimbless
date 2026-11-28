// Generates store graphics: store/play-icon-512.png and store/feature-graphic-1024x500.png.
// Same mark as the app icon (tilted yellow crop frame + red record dot).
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

func mark(_ ctx: CGContext, center: CGPoint, scale: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: -0.08)
    ctx.setStrokeColor(CGColor(red: 1, green: 0.85, blue: 0.2, alpha: 1))
    ctx.setLineWidth(34 * scale)
    let w = 430 * scale, h = 700 * scale
    ctx.stroke(CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
    ctx.setFillColor(CGColor(red: 1, green: 0.23, blue: 0.27, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: -110 * scale, y: -110 * scale, width: 220 * scale, height: 220 * scale))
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

let icon = context(512, 512)
background(icon, 512, 512)
mark(icon, center: CGPoint(x: 256, y: 256), scale: 0.5)
save(icon, "play-icon-512.png")

let fg = context(1024, 500)
background(fg, 1024, 500)
mark(fg, center: CGPoint(x: 230, y: 250), scale: 0.52)
text(fg, "Gimbless", size: 92, weight: "HelveticaNeue-Bold", at: CGPoint(x: 430, y: 265))
text(fg, "Your phone on a tripod.", size: 34, weight: "HelveticaNeue-Medium", at: CGPoint(x: 434, y: 205), alpha: 0.9)
text(fg, "A camera operator that follows you.", size: 34, weight: "HelveticaNeue-Medium", at: CGPoint(x: 434, y: 160), alpha: 0.9)
save(fg, "feature-graphic-1024x500.png")
