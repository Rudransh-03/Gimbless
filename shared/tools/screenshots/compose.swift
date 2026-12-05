// Composes App Store marketing screenshots (6.9", 1320x2868, no alpha): icon-matched gradient,
// bold headline with a highlighted phrase, subhead, and the raw app screen inside an iPhone frame.
// Usage: compose <raw-dir with 1.png..5.png> <out-dir>
import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let rawDir = URL(fileURLWithPath: CommandLine.arguments[1])
let outDir = URL(fileURLWithPath: CommandLine.arguments[2])
let W: CGFloat = 1320, H: CGFloat = 2868

struct Shot { let file: String; let out: String; let pre: String; let hi: String; let post: String; let sub: String }
let shots = [
    Shot(file: "1.png", out: "01-auto-follow.png", pre: "Your phone becomes a ", hi: "camera operator", post: "", sub: "Hands-free auto-follow framing for reels"),
    Shot(file: "2.png", out: "02-punch-ins.png", pre: "Punch-ins on\n", hi: "every hit", post: "", sub: "Tracks your face, hands and energy"),
    Shot(file: "3.png", out: "03-beat-sync.png", pre: "Synced to\n", hi: "your beat", post: "", sub: "Zooms land right on the drop"),
    Shot(file: "4.png", out: "04-4k-hdr.png", pre: "Shoot in\n", hi: "4K HDR", post: "", sub: "Camera-app quality, framed for you"),
    Shot(file: "5.png", out: "05-tune.png", pre: "Tune\n", hi: "every move", post: "", sub: "Smoothness, bounce and framing, your way"),
]

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func loadImage(_ url: URL) -> CGImage {
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(src, 0, nil)!
}

func save(_ img: CGImage, _ url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    CGImageDestinationFinalize(d)
}

/// Draws centred, wrapped text in `rect` (y-up CG coords); returns used height.
@discardableResult
func drawText(_ ctx: CGContext, _ s: NSAttributedString, in rect: CGRect) -> CGFloat {
    let fs = CTFramesetterCreateWithAttributedString(s)
    let size = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: rect.width, height: .greatestFiniteMagnitude), nil)
    let r = CGRect(x: rect.minX, y: rect.maxY - ceil(size.height), width: rect.width, height: ceil(size.height))
    let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: r, transform: nil), nil)
    CTFrameDraw(frame, ctx)
    return ceil(size.height)
}

func para(_ align: NSTextAlignment, lineHeight: CGFloat) -> NSParagraphStyle {
    let p = NSMutableParagraphStyle()
    p.alignment = align
    p.maximumLineHeight = lineHeight
    p.minimumLineHeight = lineHeight
    return p
}

for s in shots {
    let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    // Background: deep indigo -> purple, like the icon, with soft colour glows.
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [rgb(0x0d0a22), rgb(0x2b0f4d), rgb(0x150a2a)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
    for (x, y, r, c, a) in [(140.0, 2550.0, 620.0, 0x35e0ff as UInt32, 0.22), (1180.0, 2300.0, 560.0, 0xff3ea5, 0.20), (660.0, 600.0, 900.0, 0xffd21e, 0.10)] {
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [rgb(c, a), rgb(c, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }

    // Brand label, headline, subhead (top area).
    let label = NSAttributedString(string: "GIMBLESS", attributes: [
        .font: NSFont.systemFont(ofSize: 36, weight: .bold), .kern: 9.0,
        .foregroundColor: NSColor(cgColor: rgb(0xffd21e))!, .paragraphStyle: para(.center, lineHeight: 44)])
    drawText(ctx, label, in: CGRect(x: 80, y: 0, width: W - 160, height: H - 150))

    let headFont = NSFont.systemFont(ofSize: 104, weight: .heavy)
    let head = NSMutableAttributedString(string: s.pre, attributes: [.font: headFont, .foregroundColor: NSColor.white, .kern: -1.5])
    head.append(NSAttributedString(string: s.hi, attributes: [.font: headFont, .foregroundColor: NSColor(cgColor: rgb(0xffd21e))!, .kern: -1.5]))
    head.append(NSAttributedString(string: s.post, attributes: [.font: headFont, .foregroundColor: NSColor.white, .kern: -1.5]))
    head.addAttribute(.paragraphStyle, value: para(.center, lineHeight: 112), range: NSRange(location: 0, length: head.length))
    let hh = drawText(ctx, head, in: CGRect(x: 90, y: 0, width: W - 180, height: H - 230))

    let sub = NSAttributedString(string: s.sub, attributes: [
        .font: NSFont.systemFont(ofSize: 46, weight: .medium),
        .foregroundColor: NSColor(white: 1, alpha: 0.78), .paragraphStyle: para(.center, lineHeight: 56)])
    let subTop: CGFloat = H - 230 - hh - 34
    drawText(ctx, sub, in: CGRect(x: 100, y: 0, width: W - 200, height: subTop))

    // iPhone frame with the raw screen; it bleeds off the bottom edge.
    let raw = loadImage(rawDir.appendingPathComponent(s.file))
    let phoneW: CGFloat = 1000
    let screenW = phoneW - 2 * 26
    let screenH = screenW * CGFloat(raw.height) / CGFloat(raw.width)
    let phoneH = screenH + 2 * 26
    // Fixed phone position so all five line up (y-up coordinate of the phone's top edge).
    let phoneTop: CGFloat = H - 650
    let phone = CGRect(x: (W - phoneW) / 2, y: phoneTop - phoneH, width: phoneW, height: phoneH)
    let outerR: CGFloat = 148
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -30), blur: 90, color: rgb(0x000000, 0.65))
    ctx.addPath(CGPath(roundedRect: phone, cornerWidth: outerR, cornerHeight: outerR, transform: nil))
    ctx.setFillColor(rgb(0x0a0a10))
    ctx.fillPath()
    ctx.restoreGState()
    // Thin titanium edge.
    ctx.addPath(CGPath(roundedRect: phone.insetBy(dx: 2, dy: 2), cornerWidth: outerR - 2, cornerHeight: outerR - 2, transform: nil))
    ctx.setStrokeColor(rgb(0x5b5670, 0.9))
    ctx.setLineWidth(4)
    ctx.strokePath()
    let screen = phone.insetBy(dx: 26, dy: 26)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: screen, cornerWidth: outerR - 26, cornerHeight: outerR - 26, transform: nil))
    ctx.clip()
    ctx.draw(raw, in: screen)
    ctx.restoreGState()
    // Dynamic Island.
    let island = CGRect(x: screen.midX - 0.155 * screenW, y: screen.maxY - 34 - 0.093 * screenW, width: 0.31 * screenW, height: 0.093 * screenW)
    ctx.addPath(CGPath(roundedRect: island, cornerWidth: island.height / 2, cornerHeight: island.height / 2, transform: nil))
    ctx.setFillColor(rgb(0x000000))
    ctx.fillPath()

    save(ctx.makeImage()!, outDir.appendingPathComponent(s.out))
    print("wrote \(s.out)")
}
