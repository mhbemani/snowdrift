// Packs the Santa-visit SVGs into one sprite atlas, for both apps:
//   windows/assets/visit-atlas.png + windows/src/atlas.rs   (Direct3D texture, UV rects)
//   macos/Sources/Snowdrift/VisitAtlas.swift                 (same PNG, base64, + rects)
// Run from assets/visit after make.py:  swift make-atlas.swift
// Art is drawn at 1.2 px per SVG unit: the sprites show at 0.6 pt per unit, so that's Retina 2x.
import AppKit

let pxPerUnit: CGFloat = 1.2
let names = ["sleigh", "reindeer-0", "reindeer-1", "reindeer-2", "parachute", "sparkle",
             "snow-bottom", "snow-head", "splat-0", "splat-1", "smear", "snowball", "star", "streak",
             "candy-cane", "tap-burst", "glitter-0", "glitter-1", "glitter-2", "glitter-3",
             "snow-loose-bottom", "snow-loose-mid", "snow-buttons", "snow-scarf", "snow-hat",
             "snow-eyes", "snow-eyes-round", "snow-carrot", "snow-carrot-stub", "snow-carrot-up", "snow-carrot-down",
             "snow-hat-red", "snow-hat-top", "snow-scarf-pine", "snow-scarf-gold",
             "snow-twig-fork", "snow-twig-crook", "snow-twig-sprig", "snow-twig-bud", "snow-twig-sweep"]
    + (0..<4).flatMap { s in (0..<6).map { "gift-\(s)-\($0)" } }      // shape × wrapping
    + ["caption"]                     // "Make a wish", drawn here (Windows has no rounded font to draw it with)
    + ["sliding-snow", "melt-drop"]   // append to keep gift and caption indices stable
    + ["splash-flecks"]               // snow islands left at the impact, separate from the sliding mass
    + (0..<5).map { "snow-chip-\($0)" } // individual shrinking splash fragments
let pad = 2, atlasW = 1024

struct Entry { let name: String; let image: NSImage; let w: Int; let h: Int; var x = 0, y = 0 }
/// The wishing star's caption at 2 px per point: 52 pt rounded bold, cream, with a warm glow (as VisitView draws it).
func caption() -> NSImage {
    let base = NSFont.systemFont(ofSize: 104, weight: .bold)
    let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 104) } ?? base
    let shadow = NSShadow(); shadow.shadowColor = NSColor(calibratedRed: 1, green: 0.85, blue: 0.5, alpha: 0.7); shadow.shadowBlurRadius = 28
    let text = NSAttributedString(string: "Make a wish", attributes: [.font: font, .foregroundColor: NSColor(calibratedRed: 1, green: 0.96, blue: 0.88, alpha: 1), .shadow: shadow])
    let size = text.size(), glow: CGFloat = 40
    let (w, h) = (Int((size.width + 2 * glow).rounded(.up)), Int((size.height + 2 * glow).rounded(.up)))
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    text.draw(at: NSPoint(x: glow, y: glow))
    NSGraphicsContext.restoreGraphicsState()
    let img = NSImage(size: NSSize(width: CGFloat(w) / pxPerUnit, height: CGFloat(h) / pxPerUnit))   // so the packer sizes it w × h px
    img.addRepresentation(rep)
    return img
}

var entries = names.map { n -> Entry in
    if n == "caption" { let img = caption(); return Entry(name: n, image: img, w: Int((img.size.width * pxPerUnit).rounded()), h: Int((img.size.height * pxPerUnit).rounded())) }
    guard let img = NSImage(contentsOfFile: "\(n).svg") else { fatalError("can't read \(n).svg") }
    return Entry(name: n, image: img, w: Int((img.size.width * pxPerUnit).rounded(.up)), h: Int((img.size.height * pxPerUnit).rounded(.up)))
}
// Shelf packing, tallest first; a 4×4 white block for ropes goes last.
var order = entries.indices.sorted { entries[$0].h > entries[$1].h }
var (x, y, shelf) = (pad, pad, 0)
for i in order {
    if x + entries[i].w + pad > atlasW { x = pad; y += shelf + pad; shelf = 0 }
    entries[i].x = x; entries[i].y = y
    x += entries[i].w + pad; shelf = max(shelf, entries[i].h)
}
if x + 4 + pad > atlasW { x = pad; y += shelf + pad; shelf = 0 }
let white = (x: x, y: y)
let atlasH = (y + max(shelf, 4) + pad + 7) / 8 * 8      // no power-of-two padding: every GPU we target takes any size

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: atlasW, pixelsHigh: atlasH, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor.clear.setFill(); NSRect(x: 0, y: 0, width: atlasW, height: atlasH).fill()
for e in entries {   // AppKit is y-up: flip each entry's rect
    e.image.draw(in: NSRect(x: e.x, y: atlasH - e.y - e.h, width: e.w, height: e.h))
}
NSColor.white.setFill(); NSRect(x: white.x, y: atlasH - white.y - 4, width: 4, height: 4).fill()
NSGraphicsContext.restoreGraphicsState()
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: "../../windows/assets/visit-atlas.png"))

// Rects in pixels (x, y, w, h), y down; the white block is sampled at its centre.
let rects = entries.map { "\($0.x), \($0.y), \($0.w), \($0.h)" }
var rs = "//! Generated by assets/visit/make-atlas.swift: don't edit. Rects in the atlas, pixels: x, y, w, h.\n"
rs += "pub const ATLAS_SIZE: [f32; 2] = [\(atlasW).0, \(atlasH).0];\n"
rs += "pub const PX_PER_UNIT: f32 = \(pxPerUnit);\n"
rs += "pub const WHITE: [f32; 2] = [\(white.x + 2).0, \(white.y + 2).0];\n"
rs += "pub const RECTS: [[f32; 4]; \(entries.count)] = [\n"
for (e, r) in zip(entries, rects) { rs += "    [\(r.split(separator: ",").map { "\($0.trimmingCharacters(in: .whitespaces)).0" }.joined(separator: ", "))],   // \(e.name)\n" }
rs += "];\n"
try! rs.write(toFile: "../../windows/src/atlas.rs", atomically: true, encoding: .utf8)

var sw = "// Generated by assets/visit/make-atlas.swift: don't edit. The Santa-visit sprite atlas (PNG) and\n"
sw += "// each sprite's rect in it, pixels: x, y, w, h (y down). Order: \(names.joined(separator: ", ")).\n"
sw += "import CoreGraphics\n\nenum VisitAtlas {\n"
sw += "    static let pxPerUnit: CGFloat = \(pxPerUnit)\n"
sw += "    static let rects: [CGRect] = [\n"
for (e, r) in zip(entries, rects) { sw += "        CGRect(x: \(e.x), y: \(e.y), width: \(e.w), height: \(e.h)),   // \(e.name) (\(r))\n" }
sw += "    ]\n"
sw += "    static let png = \"\(png.base64EncodedString())\"\n}\n"
try! sw.write(toFile: "../../macos/Sources/Snowdrift/VisitAtlas.swift", atomically: true, encoding: .utf8)
print("atlas \(atlasW)×\(atlasH), \(png.count) bytes")
