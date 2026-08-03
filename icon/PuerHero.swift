// Renders the two banners the GitHub page needs, from the same artwork as the
// app icon:
//
//   docs/hero.png    1280x440 — the header of README.md
//   docs/social.png  1280x640 — the repo's social preview card (the picture that
//                               shows up when the link is pasted anywhere)
//
// Both are drawn, not photographed, so they can be re-rendered at any size and
// never go stale against the app.
//
//   swiftc -O PuerHero.swift -o /tmp/puerhero -framework AppKit
//   /tmp/puerhero <out-dir> <glyph.png>

import AppKit

let orangeTop    = NSColor(srgbRed: 0.898, green: 0.549, blue: 0.427, alpha: 1)  // #E58C6D
let orangeBottom = NSColor(srgbRed: 0.722, green: 0.329, blue: 0.192, alpha: 1)  // #B85431
let cream        = NSColor(srgbRed: 0.965, green: 0.953, blue: 0.925, alpha: 1)  // #F6F3EC

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let glyphPath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "tea.png"
// The outlined drawing doubles as the watermark: as a solid shape at 7% white it
// reads as a smudge, but its outline holds together at any size.
let markPath = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "tea-off.png"

// Only the silhouette of the glyph is used, so the art's own colour is irrelevant.
func drawGlyph(_ ctx: CGContext, box: CGRect, color: NSColor, path: String? = nil) {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path ?? glyphPath)),
          let rep = NSBitmapImageRep(data: data), let cg = rep.cgImage else { return }
    let k = min(box.width / CGFloat(cg.width), box.height / CGFloat(cg.height))
    let size = CGSize(width: CGFloat(cg.width) * k, height: CGFloat(cg.height) * k)
    let r = CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                   width: size.width, height: size.height)
    ctx.saveGState()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: r)
    ctx.setBlendMode(.sourceIn)
    ctx.setFillColor(color.cgColor)
    ctx.fill(r)
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func text(_ s: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
    NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
}

func banner(width: CGFloat, height: CGFloat, big: Bool) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(height),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let full = NSRect(x: 0, y: 0, width: width, height: height)

    NSGradient(colorsAndLocations: (orangeTop, 0), (orangeBottom, 1))!.draw(in: full, angle: -75)

    // Depth comes from the diagonal gradient alone. Two other ideas were tried and
    // cut: a giant bowl bled off the edge (cropped that hard, its rim lines read
    // as stray bars) and a radial glow (its bounding rect left a visible seam).

    // The mark and the words share one optical block, centred as a whole.
    let markH  = big ? height * 0.42 : height * 0.50
    let title  = text("Puer", .systemFont(ofSize: big ? 108 : 88, weight: .semibold), cream)
    let tag    = text("Close the lid. Let it keep working.",
                      .systemFont(ofSize: big ? 34 : 28, weight: .regular),
                      cream.withAlphaComponent(0.92))
    let foot   = text("macOS menu bar app  ·  Apple Silicon  ·  MIT",
                      .systemFont(ofSize: big ? 22 : 18, weight: .medium),
                      cream.withAlphaComponent(0.62))

    let gap: CGFloat = big ? 52 : 40
    let blockW = markH + gap + max(title.size().width, max(tag.size().width, foot.size().width))
    let left = (width - blockW) / 2

    drawGlyph(ctx, box: NSRect(x: left, y: (height - markH) / 2, width: markH, height: markH),
              color: cream)

    // Stack the three lines around the vertical centre, by their own heights, so
    // the spacing holds at either banner size.
    let textX = left + markH + gap
    let lineGap: CGFloat = big ? 18 : 14
    let stackH = title.size().height + tag.size().height + foot.size().height + lineGap * 2
    var y = (height + stackH) / 2 - title.size().height
    title.draw(at: NSPoint(x: textX, y: y))
    y -= tag.size().height + lineGap
    tag.draw(at: NSPoint(x: textX, y: y))
    y -= foot.size().height + lineGap
    foot.draw(at: NSPoint(x: textX, y: y))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (name, w, h, big) in [("hero.png", CGFloat(1280), CGFloat(440), false),
                          ("social.png", CGFloat(1280), CGFloat(640), true)] {
    let rep = banner(width: w, height: h, big: big)
    try! rep.representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    print("\(name) \(Int(w))x\(Int(h))")
}
