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

    // Apple Music 经典珊瑚粉红渐变背景（从右上亮粉红 #FF5E7E 过渡到左下深玫红 #E0163B）
    let colors: [CGColor] = [
        CGColor(colorSpace: cs, components: [0xFF / 255.0, 0x5E / 255.0, 0x7E / 255.0, 1.0])!,
        CGColor(colorSpace: cs, components: [0xFA / 255.0, 0x2D / 255.0, 0x48 / 255.0, 1.0])!,
        CGColor(colorSpace: cs, components: [0xDE / 255.0, 0x14 / 255.0, 0x3A / 255.0, 1.0])!
    ]
    if let gradient = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0.0, 0.48, 1.0]) {
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: s * 0.2, y: s),
                               end: CGPoint(x: s * 0.8, y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    // 使用 TransparencyLayer 合并整个音符作为一个整体投射单一柔和阴影（消除横梁与竖杆接缝阴影）
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018),
                  blur: s * 0.045,
                  color: CGColor(colorSpace: cs, components: [0.32, 0, 0.08, 0.30])!)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)

    let stemW = 0.058 * s
    let leftX = 0.36 * s
    let rightX = 0.71 * s
    let leftBottomY = 0.28 * s
    let rightBottomY = 0.33 * s
    let leftTopY = 0.67 * s
    let rightTopY = 0.75 * s
    let beamThick = 0.10 * s
    let slope = (rightTopY - leftTopY) / (rightX - leftX)
    let rightOuterTopY = rightTopY + slope * stemW

    // 1. 倾斜横梁（右端与右竖杆外缘完全齐平）
    let beam = CGMutablePath()
    beam.move(to: CGPoint(x: leftX, y: leftTopY))
    beam.addLine(to: CGPoint(x: rightX + stemW, y: rightOuterTopY))
    beam.addLine(to: CGPoint(x: rightX + stemW, y: rightOuterTopY - beamThick))
    beam.addLine(to: CGPoint(x: leftX, y: leftTopY - beamThick))
    beam.closeSubpath()
    ctx.addPath(beam)
    ctx.fillPath()

    // 2. 左右竖杆（与倾斜横梁无缝衔接）
    ctx.fill(CGRect(x: leftX, y: leftBottomY, width: stemW, height: leftTopY - leftBottomY))
    ctx.fill(CGRect(x: rightX, y: rightBottomY, width: stemW, height: rightTopY - rightBottomY))

    // 3. 左右倾斜椭圆形符头
    func drawHead(cx: CGFloat, cy: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy)
        ctx.rotate(by: 16 * .pi / 180)
        ctx.fillEllipse(in: CGRect(x: -0.108 * s, y: -0.080 * s, width: 0.216 * s, height: 0.160 * s))
        ctx.restoreGState()
    }
    drawHead(cx: leftX - 0.048 * s, cy: leftBottomY)
    drawHead(cx: rightX - 0.048 * s, cy: rightBottomY)

    ctx.endTransparencyLayer()
    ctx.restoreGState()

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
