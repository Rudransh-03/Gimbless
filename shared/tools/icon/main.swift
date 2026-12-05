// Gimbless icon generator. Usage: icon <outDir> [concept]
// Writes concept-A/B/C at 1024 plus a preview sheet with small sizes, or (with a concept
// letter) just icon-1024.png for that concept.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let only = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func ctx(_ size: Int) -> CGContext {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    // Work in a y-down 1024 design space.
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    return c
}

func save(_ img: CGImage, _ name: String) {
    let d = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    CGImageDestinationFinalize(d)
}

func background(_ c: CGContext) {
    // Deep night purple -> magenta glow, lit from the top-right.
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                       colors: [rgb(0x2B0F5C), rgb(0x150A33), rgb(0x0B0718)] as CFArray, locations: [0, 0.55, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 1024, y: 0), end: CGPoint(x: 0, y: 1024), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [rgb(0xFF3EA5, 0.55), rgb(0xFF3EA5, 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(glow, startCenter: CGPoint(x: 820, y: 180), startRadius: 0, endCenter: CGPoint(x: 820, y: 180), endRadius: 720, options: [])
    let glow2 = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [rgb(0x35E0FF, 0.28), rgb(0x35E0FF, 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(glow2, startCenter: CGPoint(x: 150, y: 930), startRadius: 0, endCenter: CGPoint(x: 150, y: 930), endRadius: 620, options: [])
}

/// Thick rounded viewfinder corners around `r`.
func brackets(_ c: CGContext, _ r: CGRect, len: CGFloat, width: CGFloat, color: CGColor) {
    c.setStrokeColor(color)
    c.setLineWidth(width)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    let pts: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: r.minX, y: r.minY + len), CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.minX + len, y: r.minY)),
        (CGPoint(x: r.maxX - len, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.minY + len)),
        (CGPoint(x: r.maxX, y: r.maxY - len), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX - len, y: r.maxY)),
        (CGPoint(x: r.minX + len, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY - len)),
    ]
    for (a, b, d) in pts {
        let p = CGMutablePath()
        p.move(to: a)
        p.addArc(tangent1End: b, tangent2End: d, radius: width * 0.9)
        p.addLine(to: d)
        c.addPath(p)
        c.strokePath()
    }
}

/// Head-and-shoulders silhouette (a person, no face).
func person(_ c: CGContext, center: CGPoint, scale s: CGFloat, color: CGColor) {
    c.setFillColor(color)
    c.fillEllipse(in: CGRect(x: center.x - 92 * s, y: center.y - 210 * s, width: 184 * s, height: 184 * s))
    let p = CGMutablePath()
    let w: CGFloat = 330 * s, top = center.y + 0 * s, bot = center.y + 210 * s
    p.move(to: CGPoint(x: center.x - w / 2, y: bot))
    p.addLine(to: CGPoint(x: center.x - w / 2, y: top + 110 * s))
    p.addQuadCurve(to: CGPoint(x: center.x, y: top), control: CGPoint(x: center.x - w / 2, y: top))
    p.addQuadCurve(to: CGPoint(x: center.x + w / 2, y: top + 110 * s), control: CGPoint(x: center.x + w / 2, y: top))
    p.addLine(to: CGPoint(x: center.x + w / 2, y: bot))
    p.closeSubpath()
    c.addPath(p)
    c.fillPath()
}

let yellow = rgb(0xFFD21E), red = rgb(0xFF3B47), white = rgb(0xFFFFFF)

// A: viewfinder brackets framing a person, record dot, motion arc (the "follow").
func conceptA(_ c: CGContext) {
    background(c)
    // Motion arc under the subject: the camera's path.
    c.setStrokeColor(rgb(0x35E0FF, 0.9))
    c.setLineWidth(30)
    c.setLineCap(.round)
    c.addArc(center: CGPoint(x: 512, y: 470), radius: 330, startAngle: .pi * 0.18, endAngle: .pi * 0.82, clockwise: false)
    c.strokePath()
    person(c, center: CGPoint(x: 512, y: 560), scale: 1.12, color: white)
    brackets(c, CGRect(x: 190, y: 190, width: 644, height: 644), len: 150, width: 58, color: yellow)
    c.setFillColor(red)
    c.fillEllipse(in: CGRect(x: 676, y: 236, width: 110, height: 110))
}

// B: bold "G" made of a viewfinder ring + bar, record dot at the centre.
func conceptB(_ c: CGContext) {
    background(c)
    c.setStrokeColor(yellow)
    c.setLineWidth(118)
    c.setLineCap(.round)
    let ring = CGMutablePath()
    ring.addArc(center: CGPoint(x: 512, y: 512), radius: 285, startAngle: -.pi * 0.25, endAngle: .pi * 0.02, clockwise: true)
    c.addPath(ring)
    c.strokePath()
    c.move(to: CGPoint(x: 560, y: 512))
    c.addLine(to: CGPoint(x: 790, y: 512))
    c.strokePath()
    c.setFillColor(red)
    c.fillEllipse(in: CGRect(x: 420, y: 420, width: 184, height: 184))
}

// A2: refined A. The viewfinder is rolled a few degrees (the gimbal's handheld feel) around an
// upright person, with motion ticks on the leading side and the record dot.
func conceptA2(_ c: CGContext) {
    background(c)
    // Soft halo behind the subject.
    let halo = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(0xFFFFFF, 0.16), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(halo, startCenter: CGPoint(x: 512, y: 520), startRadius: 0, endCenter: CGPoint(x: 512, y: 520), endRadius: 380, options: [])
    // Motion ticks (the frame is moving with you).
    c.setStrokeColor(rgb(0x35E0FF))
    c.setLineCap(.round)
    for (y, len, w) in [(390.0, 120.0, 34.0), (512.0, 170.0, 34.0), (634.0, 120.0, 34.0)] {
        c.setLineWidth(w)
        c.move(to: CGPoint(x: 118, y: y))
        c.addLine(to: CGPoint(x: 118 + len, y: y))
        c.strokePath()
    }
    person(c, center: CGPoint(x: 540, y: 590), scale: 1.0, color: white)
    c.saveGState()
    c.translateBy(x: 540, y: 512)
    c.rotate(by: -0.14)
    brackets(c, CGRect(x: -300, y: -320, width: 600, height: 640), len: 150, width: 60, color: yellow)
    c.setFillColor(red)
    c.fillEllipse(in: CGRect(x: 150, y: -265, width: 96, height: 96))
    c.restoreGState()
}

// C: a tilted 9:16 frame with a motion trail and record dot (evolution of the first icon).
func conceptC(_ c: CGContext) {
    background(c)
    let r = CGRect(x: -150, y: -255, width: 300, height: 510)
    for (i, a) in [(2, 0.18), (1, 0.38)] {
        c.saveGState()
        c.translateBy(x: 512 - CGFloat(i) * 70, y: 512 + CGFloat(i) * 18)
        c.rotate(by: -0.20 - CGFloat(i) * 0.07)
        c.setStrokeColor(rgb(0xFFD21E, a))
        c.setLineWidth(52)
        c.addPath(CGPath(roundedRect: r, cornerWidth: 70, cornerHeight: 70, transform: nil))
        c.strokePath()
        c.restoreGState()
    }
    c.saveGState()
    c.translateBy(x: 540, y: 500)
    c.rotate(by: -0.12)
    c.setStrokeColor(yellow)
    c.setLineWidth(62)
    c.addPath(CGPath(roundedRect: r, cornerWidth: 70, cornerHeight: 70, transform: nil))
    c.strokePath()
    person(c, center: CGPoint(x: 0, y: 70), scale: 0.62, color: white)
    c.setFillColor(red)
    c.fillEllipse(in: CGRect(x: 40, y: -200, width: 80, height: 80))
    c.restoreGState()
}

let concepts: [(String, (CGContext) -> Void)] = [("A", conceptA), ("A2", conceptA2), ("B", conceptB), ("C", conceptC)]

func render(_ draw: (CGContext) -> Void, size: Int) -> CGImage {
    let c = ctx(size)
    draw(c)
    return c.makeImage()!
}

if let only, let pick = concepts.first(where: { $0.0 == only }) {
    save(render(pick.1, size: 1024), "icon-1024.png")
    save(render(pick.1, size: 512), "icon-512.png")
    exit(0)
}

// Preview sheet: each concept at 360 (masked like iOS), 120 and 60, on light and dark.
let sheetW = 4 * 600, sheetH = 760
let sheet = CGContext(data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
sheet.setFillColor(rgb(0xE9E9EE)); sheet.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH / 2))
sheet.setFillColor(rgb(0x1C1C1E)); sheet.fill(CGRect(x: 0, y: sheetH / 2, width: sheetW, height: sheetH / 2))
for (i, (name, draw)) in concepts.enumerated() {
    let big = render(draw, size: 1024)
    save(big, "concept-\(name).png")
    let x0 = CGFloat(i * 600 + 40)
    func place(_ s: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        sheet.saveGState()
        sheet.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: s, height: s), cornerWidth: s * 0.2237, cornerHeight: s * 0.2237, transform: nil))
        sheet.clip()
        sheet.interpolationQuality = .high
        sheet.draw(big, in: CGRect(x: x, y: y, width: s, height: s))
        sheet.restoreGState()
    }
    place(300, x0, 420)
    place(120, x0 + 330, 520)
    place(60, x0 + 470, 550)
    place(120, x0 + 330, 80)
    place(60, x0 + 470, 110)
    place(29, x0 + 540, 125)
}
save(sheet.makeImage()!, "sheet.png")
