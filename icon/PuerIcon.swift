// Draws Puer's app icon — the tea bowl from tea.png, in cream, on Claude-orange.
//
// The background (squircle, gradient, shadow) is drawn here; the glyph comes
// from tea.png and is recoloured, so only its silhouette is used and the artwork
// can be swapped by dropping in a new PNG. Every size in the iconset is composed
// separately rather than downscaled from one big image.
//
//   swiftc -O PuerIcon.swift -o /tmp/puericon -framework AppKit
//   /tmp/puericon <output-dir> [glyph.png]

import AppKit

// Claude's palette. The background is a soft vertical gradient rather than a
// flat fill — flat reads as a placeholder next to Apple's own icons.
let orangeTop    = NSColor(srgbRed: 0.898, green: 0.549, blue: 0.427, alpha: 1)  // #E58C6D
let orangeBottom = NSColor(srgbRed: 0.769, green: 0.384, blue: 0.235, alpha: 1)  // #C4623C
let cream        = NSColor(srgbRed: 0.965, green: 0.953, blue: 0.925, alpha: 1)  // #F6F3EC

// macOS icons are drawn on a 1024 grid; everything below is in that space and
// scaled at the end, so one set of numbers serves every size.
let G: CGFloat = 1024

// The glyph, loaded once. Its own margins are trimmed to the ink, so the icon's
// composition is decided here rather than by whatever whitespace the PNG shipped
// with — swap in a differently-padded file and it still lands in the same place.
let glyphPath = CommandLine.arguments.count > 2
    ? CommandLine.arguments[2]
    : (URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appendingPathComponent("tea.png").path)

func loadGlyph() -> (image: CGImage, ink: CGRect)? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: glyphPath)),
          let rep = NSBitmapImageRep(data: data),
          let cg = rep.cgImage else { return nil }
    var minX = rep.pixelsWide, maxX = 0, minY = rep.pixelsHigh, maxY = 0
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.04 {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, maxY >= minY else { return nil }
    // colorAt() counts rows from the top; CGImage drawing works bottom-up.
    let ink = CGRect(x: CGFloat(minX), y: CGFloat(rep.pixelsHigh - 1 - maxY),
                     width: CGFloat(maxX - minX + 1), height: CGFloat(maxY - minY + 1))
    return (cg, ink)
}

let glyph = loadGlyph()

// Paint the glyph's silhouette in one flat colour: draw it, then flood the layer
// through its own alpha. The source art's colour is irrelevant — only its shape
// is used, so a black PNG and a navy one give the same icon.
func drawGlyph(_ ctx: CGContext, in box: CGRect, color: NSColor) {
    guard let g = glyph else { return }
    // Fit the ink box into `box` without distorting it, then work out where the
    // whole image has to go for that ink to land there.
    let scale = min(box.width / g.ink.width, box.height / g.ink.height)
    let full = CGSize(width: CGFloat(g.image.width) * scale, height: CGFloat(g.image.height) * scale)
    let origin = CGPoint(x: box.midX - (g.ink.midX * scale) + 0,
                         y: box.midY - (g.ink.midY * scale) + 0)
    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.interpolationQuality = .high
    ctx.draw(g.image, in: CGRect(origin: origin, size: full))
    ctx.setBlendMode(.sourceIn)
    ctx.setFillColor(color.cgColor)
    ctx.fill(CGRect(origin: origin, size: full))
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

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

    // The glyph covers ~52% of the canvas — the proportion Apple's own icons use
    // for a single centred symbol. Nudged up a touch: the bowl is bottom-heavy,
    // so geometric centring reads as sitting low.
    drawGlyph(ctx, in: CGRect(x: 0, y: 0, width: G, height: G)
                        .insetBy(dx: G * 0.24, dy: G * 0.24)
                        .offsetBy(dx: 0, dy: G * 0.015),
              color: cream)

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
