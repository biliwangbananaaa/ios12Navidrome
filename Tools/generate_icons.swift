import CoreGraphics
import Foundation
import ImageIO

// Generates AppIcon PNGs without external dependencies (pure CoreGraphics + ImageIO).
// Usage: swift Tools/generate_icons.swift

struct IconSpec {
    let idiom: String
    let size: String
    let scale: String
    let pixels: Int
}

let specs: [IconSpec] = [
    IconSpec(idiom: "iphone", size: "20x20", scale: "2x", pixels: 40),
    IconSpec(idiom: "iphone", size: "20x20", scale: "3x", pixels: 60),
    IconSpec(idiom: "iphone", size: "29x29", scale: "1x", pixels: 29),
    IconSpec(idiom: "iphone", size: "29x29", scale: "2x", pixels: 58),
    IconSpec(idiom: "iphone", size: "29x29", scale: "3x", pixels: 87),
    IconSpec(idiom: "iphone", size: "40x40", scale: "2x", pixels: 80),
    IconSpec(idiom: "iphone", size: "40x40", scale: "3x", pixels: 120),
    IconSpec(idiom: "iphone", size: "60x60", scale: "2x", pixels: 120),
    IconSpec(idiom: "iphone", size: "60x60", scale: "3x", pixels: 180),
    IconSpec(idiom: "ipad", size: "20x20", scale: "1x", pixels: 20),
    IconSpec(idiom: "ipad", size: "20x20", scale: "2x", pixels: 40),
    IconSpec(idiom: "ipad", size: "29x29", scale: "1x", pixels: 29),
    IconSpec(idiom: "ipad", size: "29x29", scale: "2x", pixels: 58),
    IconSpec(idiom: "ipad", size: "40x40", scale: "1x", pixels: 40),
    IconSpec(idiom: "ipad", size: "40x40", scale: "2x", pixels: 80),
    IconSpec(idiom: "ipad", size: "76x76", scale: "1x", pixels: 76),
    IconSpec(idiom: "ipad", size: "76x76", scale: "2x", pixels: 152),
    IconSpec(idiom: "ipad", size: "83.5x83.5", scale: "2x", pixels: 167),
    IconSpec(idiom: "ios-marketing", size: "1024x1024", scale: "1x", pixels: 1024)
]

func renderIcon(pixels: Int) -> CGImage? {
    let s = CGFloat(pixels)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    // Apple Music red #FA2D48
    ctx.setFillColor(red: 0xFA / 255.0, green: 0x2D / 255.0, blue: 0x48 / 255.0, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))

    func drawHead(cx: CGFloat, cy: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: cx * s, y: cy * s)
        ctx.rotate(by: -20 * .pi / 180)
        ctx.fillEllipse(in: CGRect(x: -0.118 * s, y: -0.086 * s, width: 0.236 * s, height: 0.172 * s))
        ctx.restoreGState()
    }

    // Left & right note heads
    drawHead(cx: 0.31, cy: 0.30)
    drawHead(cx: 0.67, cy: 0.30)

    // Stems and beam
    ctx.fill(CGRect(x: 0.382 * s, y: 0.30 * s, width: 0.042 * s, height: 0.43 * s))
    ctx.fill(CGRect(x: 0.742 * s, y: 0.30 * s, width: 0.042 * s, height: 0.43 * s))
    ctx.fill(CGRect(x: 0.382 * s, y: 0.655 * s, width: 0.402 * s, height: 0.075 * s))

    return ctx.makeImage()
}

let scriptURL = URL(fileURLWithPath: #filePath)
let rootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let iconDir = rootURL.appendingPathComponent("MiniMusic/Assets.xcassets/AppIcon.appiconset")

var imagesJSON: [[String: String]] = []
var usedNames: [String: String] = [:]

for spec in specs {
    let key = "\(spec.idiom)-\(spec.size)-\(spec.scale)"
    let fileName = "icon_\(spec.idiom)_\(spec.size.replacingOccurrences(of: ".", with: "_"))_\(spec.scale).png"
    if let existing = usedNames[key] {
        print("Duplicate spec: \(key)")
        _ = existing
        continue
    }
    usedNames[key] = fileName
    guard let img = renderIcon(pixels: spec.pixels) else {
        fatalError("Failed to render \(key)")
    }
    let fileURL = iconDir.appendingPathComponent(fileName)
    guard let dest = CGImageDestinationCreateWithURL(fileURL as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("Cannot create destination \(fileURL)")
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Cannot finalize PNG \(fileURL)")
    }
    imagesJSON.append([
        "idiom": spec.idiom,
        "size": spec.size,
        "scale": spec.scale,
        "filename": fileName
    ])
}

let contents: [String: Any] = [
    "images": imagesJSON,
    "info": ["author": "xcode", "version": 1]
]
let jsonData = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try jsonData.write(to: iconDir.appendingPathComponent("Contents.json"))
print("Generated \(imagesJSON.count) icons in \(iconDir.path)")
