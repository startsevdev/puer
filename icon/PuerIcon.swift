// Draws Puer's app icon — a cream cup and saucer on Claude-orange.
//
// Vector, not a bitmap, and rendered fresh at every size the iconset needs, so
// the 16 pt copy in a Finder list is as crisp as the 1024 pt one in About.
// Nothing here is an SF Symbol: Apple's license allows symbols inside an app,
// not as its icon, so the cup is our own path.
//
//   swiftc -O PuerIcon.swift -o /tmp/puericon -framework AppKit
//   /tmp/puericon <output-dir>

import AppKit

// Claude's palette. The background is a soft vertical gradient rather than a
// flat fill — flat reads as a placeholder next to Apple's own icons.
let orangeTop    = NSColor(srgbRed: 0.898, green: 0.549, blue: 0.427, alpha: 1)  // #E58C6D
let orangeBottom = NSColor(srgbRed: 0.769, green: 0.384, blue: 0.235, alpha: 1)  // #C4623C
let cream        = NSColor(srgbRed: 0.965, green: 0.953, blue: 0.925, alpha: 1)  // #F6F3EC

// macOS icons are drawn on a 1024 grid; everything below is in that space and
// scaled at the end, so one set of numbers serves every size.
let G: CGFloat = 1024

// The cup sits left of centre: the handle sticks out to the right, and it is the
// cup *plus* handle that has to look centred.
let cupX: CGFloat = 462

// The macOS icon shape is a superellipse, not a rounded rectangle — a circular
// corner is visibly "fatter" beside the system's own icons. |x|^n + |y|^n = 1
// with n = 5 is the standard approximation.
func squircle(center: CGPoint, half: CGFloat, n: CGFloat = 5) -> NSBezierPath {
    let p = NSBezierPath()
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = half * pow(abs(c), 2 / n) * (c < 0 ? -1 : 1)
        let y = half * pow(abs(s), 2 / n) * (s < 0 ? -1 : 1)
        let pt = CGPoint(x: center.x + x, y: center.y + y)
        i == 0 ? p.move(to: pt) : p.line(to: pt)
    }
    p.close()
    return p
}

// The cup: a tapered body with a rounded base, a stroked handle, and a saucer
// it actually rests on (touching, not floating).
func cupPath() -> NSBezierPath {
    let cx = cupX
    let topY: CGFloat = 630, botY: CGFloat = 396
    let topHalf: CGFloat = 180, botHalf: CGFloat = 146
    let r: CGFloat = 62            // base corner radius

    let p = NSBezierPath()
    p.move(to: CGPoint(x: cx - topHalf, y: topY))
    p.line(to: CGPoint(x: cx + topHalf, y: topY))
    p.line(to: CGPoint(x: cx + botHalf, y: botY + r))
    p.curve(to: CGPoint(x: cx + botHalf - r, y: botY),
            controlPoint1: CGPoint(x: cx + botHalf, y: botY + r * 0.45),
            controlPoint2: CGPoint(x: cx + botHalf - r * 0.45, y: botY))
    p.line(to: CGPoint(x: cx - botHalf + r, y: botY))
    p.curve(to: CGPoint(x: cx - botHalf, y: botY + r),
            controlPoint1: CGPoint(x: cx - botHalf + r * 0.45, y: botY),
            controlPoint2: CGPoint(x: cx - botHalf, y: botY + r * 0.45))
    p.close()
    return p
}

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .calibratedRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: size / G, y: size / G)

    // Apple's grid: the art sits in an 824-wide square inside a 1024 canvas,
    // leaving the margin every other icon in the Dock has.
    let body = squircle(center: CGPoint(x: G / 2, y: G / 2), half: 412)

    // A shadow so the icon has the same weight as the system's, and only under
    // the shape — the margin must stay transparent.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26,
                  color: NSColor(white: 0, alpha: 0.28).cgColor)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    orangeBottom.setFill()
    body.fill()
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    ctx.saveGState()
    body.addClip()
    NSGradient(starting: orangeTop, ending: orangeBottom)!
        .draw(in: NSRect(x: 0, y: 0, width: G, height: G), angle: -90)
    ctx.restoreGState()

    // Centre the *art*, not the geometry: the saucer's own midpoint is at cupX,
    // and cup + steam together sit high in the square. Nudge the whole
    // composition right and down so the optical margins match on all four sides.
    ctx.saveGState()
    ctx.translateBy(x: 33, y: -78)

    // Steam. Skipped below 64 px, where three hairlines turn into a smudge and
    // the cup reads better on its own.
    if size >= 64 {
        cream.withAlphaComponent(0.62).setStroke()
        for (x, phase) in [(cupX - 92, CGFloat(1)), (cupX, -1), (cupX + 92, 1)] {
            let s = NSBezierPath()
            s.lineWidth = 26
            s.lineCapStyle = .round
            s.move(to: CGPoint(x: x, y: 688))
            s.curve(to: CGPoint(x: x, y: 848),
                    controlPoint1: CGPoint(x: x + 46 * phase, y: 738),
                    controlPoint2: CGPoint(x: x - 46 * phase, y: 798))
            s.stroke()
        }
    }

    cream.setFill()
    cream.setStroke()

    // Handle first, so where it meets the body there is no seam. The arc sweeps
    // well past vertical (±128°) so both ends finish *inside* the cup wall — a
    // narrower sweep leaves the handle floating beside the cup.
    let handle = NSBezierPath()
    handle.appendArc(withCenter: CGPoint(x: cupX + 172, y: 548), radius: 70,
                     startAngle: -112, endAngle: 112)
    handle.lineWidth = 38
    handle.lineCapStyle = .round
    handle.stroke()

    cupPath().fill()

    // Saucer — the cup's base sits exactly on its top edge.
    let saucer = NSBezierPath(roundedRect: NSRect(x: cupX - 268, y: 334, width: 536, height: 56),
                              xRadius: 28, yRadius: 28)
    saucer.fill()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
// (point size, @2x?) — iconutil wants both the 1x and 2x file for each slot.
let slots: [(Int, Bool)] = [(16, false), (16, true), (32, false), (32, true),
                            (128, false), (128, true), (256, false), (256, true),
                            (512, false), (512, true)]
for (pt, retina) in slots {
    let px = retina ? pt * 2 : pt
    let rep = drawIcon(size: CGFloat(px))
    let name = "icon_\(pt)x\(pt)\(retina ? "@2x" : "").png"
    guard let data = rep.representation(using: .png, properties: [:]) else { continue }
    try! data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
}
print("wrote \(slots.count) PNGs to \(outDir)")
