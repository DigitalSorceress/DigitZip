// Draws DigitZip's app icon (a black "D" with a zipper pull on a light tile) and writes the
// AppIcon set into App/Assets.xcassets, plus the matching Finder menu image (the D and pull
// alone) into FinderExtension/Assets.xcassets. The icon is drawn in code so it can be tweaked and
// regenerated: edit the constants below, then run from the repo root:
//
//   swift scripts/make-icon.swift            # writes the AppIcon and MenuIcon sets
//   swift scripts/make-icon.swift preview.png  # also writes a preview sheet at several sizes
import AppKit

/// Everything is laid out on Apple's 1024-pt icon grid: an 824-pt rounded tile, centered.
enum Design {
    static let canvas: CGFloat = 1024
    static let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    static let tileRadius: CGFloat = 185
    static let tileTop = NSColor(white: 1.0, alpha: 1)
    static let tileBottom = NSColor(white: 0.90, alpha: 1)
    static let tileEdge = NSColor(white: 0.0, alpha: 0.12)
    static let ink = NSColor(white: 0.07, alpha: 1)
    /// Height of the "D" (cap height) and where its center sits (pulled up to make room for the pull).
    static let letterHeight: CGFloat = 400
    static let letterCenter = CGPoint(x: 512, y: 598)
}

func drawIcon(in context: CGContext, pixels: CGFloat) {
    let scale = pixels / Design.canvas
    context.saveGState()
    context.scaleBy(x: scale, y: scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

    // Tile with a soft drop shadow and a gentle top-to-bottom shade.
    let tile = NSBezierPath(roundedRect: Design.tile, xRadius: Design.tileRadius, yRadius: Design.tileRadius)
    context.saveGState()
    // Shadows ignore the scale transform, so scale them by hand.
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale,
                      color: NSColor(white: 0, alpha: 0.3).cgColor)
    Design.tileBottom.setFill()
    tile.fill()
    context.restoreGState()
    NSGradient(starting: Design.tileTop, ending: Design.tileBottom)!.draw(in: tile, angle: -90)
    Design.tileEdge.setStroke()
    tile.lineWidth = 3
    tile.stroke()

    // The "D" and its zipper pull.
    let mark = Mark()
    context.setFillColor(Design.ink.cgColor)
    // One at a time: filled together, overlaps would cancel out (the glyph winds the other way).
    for shape in mark.shapes { context.addPath(shape); context.fillPath() }
    if pixels >= 64 { // the slot just turns to mush at small sizes
        context.setFillColor(NSColor(white: 0.93, alpha: 1).cgColor)
        context.addPath(mark.slot)
        context.fillPath()
    }

    NSGraphicsContext.restoreGraphicsState()
    context.restoreGState()
}

/// The black "D" with a zipper pull hanging from its bottom (a slider, a short neck, and a tab
/// with a slot), in 1024-pt icon coordinates.
struct Mark {
    let shapes: [CGPath]
    let slot: CGPath
    var bounds: CGRect { shapes.reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) } }

    /// `small` is for menu size: a sturdier, shorter pull, so it still reads as one at 16 pt.
    init(small: Bool = false) {
        // The "D", as a glyph outline so it can be measured and centered exactly.
        let font = NSFont.systemFont(ofSize: 100, weight: .heavy) as CTFont
        var glyph = CGGlyph(0)
        var character = UniChar(("D" as Character).asciiValue!)
        CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        let outline = CTFontCreatePathForGlyph(font, glyph, nil)!
        let outlineBox = outline.boundingBoxOfPath
        let letterScale = Design.letterHeight / outlineBox.height
        var transform = CGAffineTransform(translationX: Design.letterCenter.x, y: Design.letterCenter.y)
            .scaledBy(x: letterScale, y: letterScale)
            .translatedBy(x: -outlineBox.midX, y: -outlineBox.midY)
        let letter = outline.copy(using: &transform)!
        let letterBox = letter.boundingBoxOfPath

        let pullX = letterBox.minX + letterBox.width * 0.64
        let slider = CGRect(x: pullX - 42, y: letterBox.minY - 34, width: 84, height: 44)
        let neckWidth: CGFloat = small ? 40 : 24
        let neck = CGRect(x: pullX - neckWidth / 2, y: slider.minY - 22, width: neckWidth, height: 26)
        let tabSize = small ? CGSize(width: 100, height: 96) : CGSize(width: 80, height: 128)
        let tab = CGRect(x: pullX - tabSize.width / 2, y: neck.minY - tabSize.height + 4,
                         width: tabSize.width, height: tabSize.height)
        shapes = [letter,
                  CGPath(roundedRect: slider, cornerWidth: 14, cornerHeight: 14, transform: nil),
                  CGPath(rect: neck, transform: nil),
                  CGPath(roundedRect: tab, cornerWidth: 30, cornerHeight: 30, transform: nil)]
        slot = CGPath(roundedRect: CGRect(x: pullX - 14, y: tab.minY + 26, width: 28, height: 62),
                      cornerWidth: 14, cornerHeight: 14, transform: nil)
    }
}

/// The Finder menu image: just the mark, black on transparent, fitted into a 16-pt square.
/// It's a template image, so macOS recolors it for dark mode and highlighted rows.
func renderMenuImage(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let mark = Mark(small: true)
    let bounds = mark.bounds
    let size = CGFloat(pixels)
    let fit = size * 0.94 / max(bounds.width, bounds.height)
    context.translateBy(x: size / 2, y: size / 2)
    context.scaleBy(x: fit, y: fit)
    context.translateBy(x: -bounds.midX, y: -bounds.midY)
    context.setFillColor(NSColor.black.cgColor)
    // One at a time: filled together, overlaps would cancel out (the glyph winds the other way).
    for shape in mark.shapes { context.addPath(shape); context.fillPath() }
    return rep
}

func render(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    context.interpolationQuality = .high
    drawIcon(in: context, pixels: CGFloat(pixels))
    return rep
}

func png(_ rep: NSBitmapImageRep) -> Data { rep.representation(using: .png, properties: [:])! }

// MARK: Write the icon set

let setFolder = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: setFolder, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try png(render(pixels: pixels)).write(to: setFolder.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: setFolder.appendingPathComponent("Contents.json"))
try #"{"info":{"author":"xcode","version":1}}"#.data(using: .utf8)!
    .write(to: setFolder.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Wrote \(setFolder.path)")

// MARK: Write the Finder menu image

let menuFolder = URL(fileURLWithPath: "FinderExtension/Assets.xcassets/MenuIcon.imageset", isDirectory: true)
try FileManager.default.createDirectory(at: menuFolder, withIntermediateDirectories: true)
var menuImages: [[String: String]] = []
for scale in [1, 2] {
    let name = "menu_icon\(scale == 2 ? "@2x" : "").png"
    try png(renderMenuImage(pixels: 16 * scale)).write(to: menuFolder.appendingPathComponent(name))
    menuImages.append(["idiom": "universal", "scale": "\(scale)x", "filename": name])
}
let menuContents: [String: Any] = ["images": menuImages, "info": ["version": 1, "author": "xcode"],
                                   "properties": ["template-rendering-intent": "template"]]
try JSONSerialization.data(withJSONObject: menuContents, options: [.prettyPrinted, .sortedKeys])
    .write(to: menuFolder.appendingPathComponent("Contents.json"))
try #"{"info":{"author":"xcode","version":1}}"#.data(using: .utf8)!
    .write(to: menuFolder.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Wrote \(menuFolder.path)")

// MARK: Optional preview sheet: sizes as they appear, on light and dark backgrounds

if CommandLine.arguments.count > 1 {
    let sizes: [CGFloat] = [256, 128, 64, 32, 16]
    let sheet = NSImage(size: NSSize(width: 1100, height: 640))
    sheet.lockFocus()
    for (row, background) in [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.16, alpha: 1)].enumerated() {
        background.setFill()
        NSRect(x: 0, y: CGFloat(1 - row) * 320, width: 1100, height: 320).fill()
        var x: CGFloat = 30
        for size in sizes {
            let rep = render(pixels: Int(size * 2)) // Retina
            let image = NSImage(size: NSSize(width: size, height: size))
            image.addRepresentation(rep)
            image.draw(in: NSRect(x: x, y: CGFloat(1 - row) * 320 + (320 - size) / 2, width: size, height: size))
            x += size + 60
        }
    }
    sheet.unlockFocus()
    let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
    try png(rep).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    print("Wrote preview \(CommandLine.arguments[1])")
}
