import UIKit
import AVFoundation
import ImageIO

// MARK: - 全局主题与通知常量（严格对齐规范 3.1，纯 iOS 12 静态颜色，零动态材质开销）

enum Theme {
    static let accent = UIColor(red: 0xFA / 255.0, green: 0x2D / 255.0, blue: 0x48 / 255.0, alpha: 1.0) // #FA2D48
    static let accentSoft = UIColor(red: 0xFE / 255.0, green: 0xEA / 255.0, blue: 0xEC / 255.0, alpha: 1.0) // #FEEAEC
    static let background = UIColor.white
    static let sidebarBackground = UIColor(red: 0xF7 / 255.0, green: 0xF7 / 255.0, blue: 0xF9 / 255.0, alpha: 1.0) // #F7F7F9
    static let barBackground = UIColor(red: 0xF7 / 255.0, green: 0xF7 / 255.0, blue: 0xF9 / 255.0, alpha: 1.0) // #F7F7F9，不透明
    static let separator = UIColor(red: 0xE5 / 255.0, green: 0xE5 / 255.0, blue: 0xEA / 255.0, alpha: 1.0) // #E5E5EA
    static let track = UIColor(red: 0xD8 / 255.0, green: 0xD8 / 255.0, blue: 0xDE / 255.0, alpha: 1.0) // #D8D8DE
    static let primaryText = UIColor.black
    static let secondaryText = UIColor(red: 0x6E / 255.0, green: 0x6E / 255.0, blue: 0x73 / 255.0, alpha: 1.0) // #6E6E73
    static let tertiaryText = UIColor(red: 0xAE / 255.0, green: 0xAE / 255.0, blue: 0xB2 / 255.0, alpha: 1.0) // #AEAEB2
    static let iconSecondary = UIColor(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0, alpha: 1.0) // #8E8E93
    static let success = UIColor(red: 0x1E / 255.0, green: 0x8E / 255.0, blue: 0x3E / 255.0, alpha: 1.0) // #1E8E3E
    static let buttonBackground = UIColor(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0, alpha: 1.0) // #F2F2F7
    static let chevronGray = UIColor(red: 0xAE / 255.0, green: 0xAE / 255.0, blue: 0xB2 / 255.0, alpha: 1.0) // #AEAEB2

    static let rowSingle: CGFloat = 48
    static let rowDouble: CGFloat = 60
    static let thumbRadius: CGFloat = 4
    static let cardRadius: CGFloat = 8

    /// 1px 物理细线（Retina 下为 0.5pt）
    static var hairline: CGFloat { return 1.0 / UIScreen.main.scale }

    static func makeHairlineView() -> UIView {
        let v = UIView()
        v.backgroundColor = separator
        v.isUserInteractionEnabled = false
        return v
    }

    /// 配置原生导航栏：纯色不透明白底（关闭内部 _UIBackdropView 模糊）、红色返回键、34pt Bold 大标题
    static func configureNavigationBar(_ bar: UINavigationBar) {
        bar.isTranslucent = false
        bar.barTintColor = background
        bar.backgroundColor = background
        bar.tintColor = accent
        bar.titleTextAttributes = [
            NSAttributedString.Key.font: UIFont.systemFont(ofSize: 17, weight: .semibold),
            NSAttributedString.Key.foregroundColor: primaryText
        ]
        bar.largeTitleTextAttributes = [
            NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 34),
            NSAttributedString.Key.foregroundColor: primaryText
        ]
        bar.setBackgroundImage(solidImage(background), for: .default)
        bar.shadowImage = hairlineImage()
    }

    static func solidImage(_ color: UIColor) -> UIImage {
        UIGraphicsBeginImageContextWithOptions(CGSize(width: 1, height: 1), true, 0)
        color.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let img = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return img ?? UIImage()
    }

    private static var cachedHairlineImage: UIImage?

    static func hairlineImage() -> UIImage {
        if let cached = cachedHairlineImage { return cached }
        let img = makeHairlineImageUncached()
        cachedHairlineImage = img
        return img
    }

    private static func makeHairlineImageUncached() -> UIImage {
        let h = hairline
        UIGraphicsBeginImageContextWithOptions(CGSize(width: 1, height: h), false, 0)
        separator.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: 1, height: h))
        let img = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return img ?? UIImage()
    }
}

// MARK: - 纯代码矢量图标库（替代 UIImage(systemName:)，原生支持 iOS 12 且可任意着色）

enum IconFactory {
    enum Kind {
        case library, libraryActive, playlist, playlistActive, search, searchActive, settings
        case play, pause, next, prev, prevDouble, nextDouble
        case shuffle, repeatAll, repeatOne
        case chevron, chevronDown, clock, person, album, musicNote
        case airplay, moreDots, volLow, volHigh
        case heart, heartSlash, cloudDown, playNext, addPlaylist, share, plus, dragHandle
        case heartOutline, lyrics, queue, addToEnd, close
    }

    private static var cache: [String: UIImage] = [:]

    private static let memoryWarningObserver: NSObjectProtocol? = {
        return NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            IconFactory.clearCache()
        }
    }()

    static func image(_ kind: Kind, size: CGFloat = 24) -> UIImage {
        _ = IconFactory.memoryWarningObserver
        let key = "\(kind)_\(Int((size * 10).rounded()))"
        if let cached = cache[key] { return cached }
        let rendered = renderUncached(kind, size: size)
        cache[key] = rendered
        return rendered
    }

    static func clearCache() {
        cache.removeAll(keepingCapacity: false)
    }

    private static func renderUncached(_ kind: Kind, size: CGFloat) -> UIImage {
        UIGraphicsBeginImageContextWithOptions(CGSize(width: size, height: size), false, 0)
        defer { UIGraphicsEndImageContext() }
        guard let ctx = UIGraphicsGetCurrentContext() else { return UIImage() }
        let s = size
        UIColor.black.setStroke()
        UIColor.black.setFill()
        let lw = max(1.5, s * 0.078)
        ctx.setLineWidth(lw)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        func strokePath(_ build: (UIBezierPath) -> Void) {
            let p = UIBezierPath()
            p.lineWidth = lw
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            build(p)
            p.stroke()
        }
        func fillRoundRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
            UIBezierPath(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: r * s).fill()
        }
        func fillTriangle(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x3: CGFloat, _ y3: CGFloat) {
            let p = UIBezierPath()
            p.move(to: CGPoint(x: x1 * s, y: y1 * s))
            p.addLine(to: CGPoint(x: x2 * s, y: y2 * s))
            p.addLine(to: CGPoint(x: x3 * s, y: y3 * s))
            p.close()
            p.lineJoinStyle = .round
            p.lineWidth = s * 0.07
            p.stroke()
            p.fill()
        }

        switch kind {
        case .library:
            // 精细化资料库图标（未选中态 1.5pt 锐利唱片盒 + 音符）
            strokePath { p in
                p.lineWidth = max(1.4, s * 0.062)
                p.move(to: CGPoint(x: 0.30 * s, y: 0.12 * s))
                p.addLine(to: CGPoint(x: 0.70 * s, y: 0.12 * s))
                p.append(UIBezierPath(roundedRect: CGRect(x: 0.19 * s, y: 0.22 * s, width: 0.62 * s, height: 0.64 * s), cornerRadius: 0.10 * s))
            }
            ctx.fillEllipse(in: CGRect(x: 0.34 * s, y: 0.59 * s, width: 0.13 * s, height: 0.10 * s))
            ctx.fillEllipse(in: CGRect(x: 0.54 * s, y: 0.55 * s, width: 0.13 * s, height: 0.10 * s))
            strokePath { p in
                p.lineWidth = max(1.3, s * 0.056)
                p.move(to: CGPoint(x: 0.45 * s, y: 0.63 * s))
                p.addLine(to: CGPoint(x: 0.45 * s, y: 0.39 * s))
                p.addLine(to: CGPoint(x: 0.65 * s, y: 0.35 * s))
                p.addLine(to: CGPoint(x: 0.65 * s, y: 0.59 * s))
            }
        case .libraryActive:
            // 选中态实心唱片盒 + 镂空音符
            strokePath { p in
                p.lineWidth = max(1.6, s * 0.068)
                p.move(to: CGPoint(x: 0.30 * s, y: 0.12 * s))
                p.addLine(to: CGPoint(x: 0.70 * s, y: 0.12 * s))
            }
            UIBezierPath(roundedRect: CGRect(x: 0.19 * s, y: 0.22 * s, width: 0.62 * s, height: 0.64 * s), cornerRadius: 0.10 * s).fill()
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: CGRect(x: 0.34 * s, y: 0.59 * s, width: 0.14 * s, height: 0.10 * s))
            ctx.fillEllipse(in: CGRect(x: 0.54 * s, y: 0.55 * s, width: 0.14 * s, height: 0.10 * s))
            strokePath { p in
                p.lineWidth = max(1.5, s * 0.062)
                p.move(to: CGPoint(x: 0.45 * s, y: 0.63 * s))
                p.addLine(to: CGPoint(x: 0.45 * s, y: 0.39 * s))
                p.addLine(to: CGPoint(x: 0.65 * s, y: 0.35 * s))
                p.addLine(to: CGPoint(x: 0.65 * s, y: 0.59 * s))
            }
            ctx.setBlendMode(.normal)
        case .playlist, .playlistActive:
            let lineW = (kind == .playlistActive) ? max(1.9, s * 0.082) : max(1.4, s * 0.062)
            strokePath { p in
                p.lineWidth = lineW
                p.move(to: CGPoint(x: 0.15 * s, y: 0.27 * s))
                p.addLine(to: CGPoint(x: 0.66 * s, y: 0.27 * s))
                p.move(to: CGPoint(x: 0.15 * s, y: 0.49 * s))
                p.addLine(to: CGPoint(x: 0.66 * s, y: 0.49 * s))
                p.move(to: CGPoint(x: 0.15 * s, y: 0.71 * s))
                p.addLine(to: CGPoint(x: 0.48 * s, y: 0.71 * s))
                p.move(to: CGPoint(x: 0.78 * s, y: 0.72 * s))
                p.addLine(to: CGPoint(x: 0.78 * s, y: 0.44 * s))
                p.addLine(to: CGPoint(x: 0.89 * s, y: 0.41 * s))
            }
            ctx.fillEllipse(in: CGRect(x: 0.62 * s, y: 0.65 * s, width: 0.18 * s, height: 0.14 * s))
        case .search, .searchActive:
            let ringW = (kind == .searchActive) ? max(2.0, s * 0.088) : max(1.5, s * 0.065)
            let handleW = (kind == .searchActive) ? max(2.3, s * 0.098) : max(1.8, s * 0.078)
            strokePath { p in
                p.lineWidth = ringW
                p.addArc(withCenter: CGPoint(x: 0.44 * s, y: 0.44 * s), radius: 0.27 * s, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            }
            strokePath { p in
                p.lineWidth = handleW
                p.move(to: CGPoint(x: 0.64 * s, y: 0.64 * s))
                p.addLine(to: CGPoint(x: 0.86 * s, y: 0.86 * s))
            }
        case .settings:
            strokePath { p in
                p.addArc(withCenter: CGPoint(x: 0.5 * s, y: 0.5 * s), radius: 0.23 * s, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            }
            strokePath { p in
                p.lineWidth = s * 0.10
                for i in 0..<8 {
                    let a = CGFloat(i) * .pi / 4
                    let r1: CGFloat = 0.28 * s, r2: CGFloat = 0.39 * s
                    p.move(to: CGPoint(x: 0.5 * s + cos(a) * r1, y: 0.5 * s + sin(a) * r1))
                    p.addLine(to: CGPoint(x: 0.5 * s + cos(a) * r2, y: 0.5 * s + sin(a) * r2))
                }
            }
            strokePath { p in
                p.addArc(withCenter: CGPoint(x: 0.5 * s, y: 0.5 * s), radius: 0.085 * s, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            }
        case .play:
            fillTriangle(0.28, 0.18, 0.28, 0.82, 0.84, 0.50)
        case .pause:
            fillRoundRect(0.24, 0.19, 0.17, 0.62, 0.04)
            fillRoundRect(0.59, 0.19, 0.17, 0.62, 0.04)
        case .next:
            fillTriangle(0.17, 0.21, 0.17, 0.79, 0.63, 0.50)
            fillRoundRect(0.70, 0.20, 0.11, 0.60, 0.04)
        case .prev:
            fillTriangle(0.83, 0.21, 0.83, 0.79, 0.37, 0.50)
            fillRoundRect(0.19, 0.20, 0.11, 0.60, 0.04)
        case .shuffle:
            strokePath { p in
                p.lineWidth = max(1.6, s * 0.082)
                p.move(to: CGPoint(x: 0.10 * s, y: 0.30 * s))
                p.addCurve(to: CGPoint(x: 0.78 * s, y: 0.70 * s),
                           controlPoint1: CGPoint(x: 0.42 * s, y: 0.30 * s),
                           controlPoint2: CGPoint(x: 0.54 * s, y: 0.70 * s))
                p.move(to: CGPoint(x: 0.10 * s, y: 0.70 * s))
                p.addCurve(to: CGPoint(x: 0.78 * s, y: 0.30 * s),
                           controlPoint1: CGPoint(x: 0.42 * s, y: 0.70 * s),
                           controlPoint2: CGPoint(x: 0.54 * s, y: 0.30 * s))
            }
            for (tipY, aY, bY) in [(CGFloat(0.30), CGFloat(0.18), CGFloat(0.42)), (0.70, 0.58, 0.82)] {
                let tri = UIBezierPath()
                tri.move(to: CGPoint(x: 0.74 * s, y: aY * s))
                tri.addLine(to: CGPoint(x: 0.94 * s, y: tipY * s))
                tri.addLine(to: CGPoint(x: 0.74 * s, y: bY * s))
                tri.close()
                tri.fill()
            }
        case .repeatAll, .repeatOne:
            strokePath { p in
                p.lineWidth = max(1.6, s * 0.082)
                // 顶部向右圆角折线
                p.move(to: CGPoint(x: 0.16 * s, y: 0.44 * s))
                p.addLine(to: CGPoint(x: 0.16 * s, y: 0.34 * s))
                p.addQuadCurve(to: CGPoint(x: 0.30 * s, y: 0.22 * s), controlPoint: CGPoint(x: 0.16 * s, y: 0.22 * s))
                p.addLine(to: CGPoint(x: 0.76 * s, y: 0.22 * s))
                // 底部向左圆角折线
                p.move(to: CGPoint(x: 0.84 * s, y: 0.56 * s))
                p.addLine(to: CGPoint(x: 0.84 * s, y: 0.66 * s))
                p.addQuadCurve(to: CGPoint(x: 0.70 * s, y: 0.78 * s), controlPoint: CGPoint(x: 0.84 * s, y: 0.78 * s))
                p.addLine(to: CGPoint(x: 0.24 * s, y: 0.78 * s))
            }
            let topArr = UIBezierPath()
            topArr.move(to: CGPoint(x: 0.72 * s, y: 0.11 * s))
            topArr.addLine(to: CGPoint(x: 0.92 * s, y: 0.22 * s))
            topArr.addLine(to: CGPoint(x: 0.72 * s, y: 0.33 * s))
            topArr.close()
            topArr.fill()

            let botArr = UIBezierPath()
            botArr.move(to: CGPoint(x: 0.28 * s, y: 0.67 * s))
            botArr.addLine(to: CGPoint(x: 0.08 * s, y: 0.78 * s))
            botArr.addLine(to: CGPoint(x: 0.28 * s, y: 0.89 * s))
            botArr.close()
            botArr.fill()

            if kind == .repeatOne {
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: s * 0.34),
                    NSAttributedString.Key.foregroundColor: UIColor.black
                ]
                let str = NSString(string: "1")
                let sz = str.size(withAttributes: attrs)
                str.draw(at: CGPoint(x: (s - sz.width) / 2, y: (s - sz.height) / 2), withAttributes: attrs)
            }
        case .chevron:
            strokePath { p in
                p.lineWidth = s * 0.11
                p.move(to: CGPoint(x: 0.38 * s, y: 0.22 * s))
                p.addLine(to: CGPoint(x: 0.66 * s, y: 0.50 * s))
                p.addLine(to: CGPoint(x: 0.38 * s, y: 0.78 * s))
            }
        case .chevronDown:
            strokePath { p in
                p.lineWidth = s * 0.11
                p.move(to: CGPoint(x: 0.22 * s, y: 0.38 * s))
                p.addLine(to: CGPoint(x: 0.50 * s, y: 0.66 * s))
                p.addLine(to: CGPoint(x: 0.78 * s, y: 0.38 * s))
            }
        case .clock:
            strokePath { p in
                p.addArc(withCenter: CGPoint(x: 0.5 * s, y: 0.5 * s), radius: 0.36 * s, startAngle: 0, endAngle: .pi * 2, clockwise: true)
                p.move(to: CGPoint(x: 0.5 * s, y: 0.5 * s))
                p.addLine(to: CGPoint(x: 0.5 * s, y: 0.28 * s))
                p.move(to: CGPoint(x: 0.5 * s, y: 0.5 * s))
                p.addLine(to: CGPoint(x: 0.66 * s, y: 0.57 * s))
            }
        case .person:
            ctx.fillEllipse(in: CGRect(x: 0.34 * s, y: 0.14 * s, width: 0.32 * s, height: 0.32 * s))
            let body = UIBezierPath()
            body.move(to: CGPoint(x: 0.16 * s, y: 0.85 * s))
            body.addCurve(to: CGPoint(x: 0.84 * s, y: 0.85 * s), controlPoint1: CGPoint(x: 0.16 * s, y: 0.53 * s), controlPoint2: CGPoint(x: 0.84 * s, y: 0.53 * s))
            body.close()
            body.fill()
        case .album:
            strokePath { p in
                p.append(UIBezierPath(roundedRect: CGRect(x: 0.15 * s, y: 0.15 * s, width: 0.7 * s, height: 0.7 * s), cornerRadius: 0.10 * s))
                p.move(to: CGPoint(x: 0.61 * s, y: 0.5 * s))
                p.addArc(withCenter: CGPoint(x: 0.5 * s, y: 0.5 * s), radius: 0.11 * s, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            }
        case .musicNote:
            for cx in [CGFloat(0.27), 0.64] {
                ctx.saveGState()
                ctx.translateBy(x: cx * s, y: 0.71 * s)
                ctx.rotate(by: -20 * .pi / 180)
                ctx.fillEllipse(in: CGRect(x: -0.13 * s, y: -0.095 * s, width: 0.26 * s, height: 0.19 * s))
                ctx.restoreGState()
            }
            fillRoundRect(0.36, 0.22, 0.045, 0.49, 0.01)
            fillRoundRect(0.73, 0.22, 0.045, 0.49, 0.01)
            fillRoundRect(0.36, 0.22, 0.415, 0.09, 0.01)
        case .prevDouble:
            fillTriangle(0.50, 0.25, 0.50, 0.75, 0.08, 0.50)
            fillTriangle(0.92, 0.25, 0.92, 0.75, 0.50, 0.50)
        case .nextDouble:
            fillTriangle(0.08, 0.25, 0.08, 0.75, 0.50, 0.50)
            fillTriangle(0.50, 0.25, 0.50, 0.75, 0.92, 0.50)
        case .airplay:
            for r in [CGFloat(0.13), 0.255, 0.38] {
                strokePath { p in
                    p.lineWidth = max(1.6, s * 0.075)
                    p.addArc(withCenter: CGPoint(x: 0.50 * s, y: 0.50 * s), radius: r * s,
                             startAngle: 0.78 * .pi, endAngle: 2.22 * .pi, clockwise: true)
                }
            }
            fillTriangle(0.50, 0.58, 0.31, 0.86, 0.69, 0.86)
        case .moreDots:
            for cx in [CGFloat(0.22), 0.50, 0.78] {
                ctx.fillEllipse(in: CGRect(x: (cx - 0.09) * s, y: 0.41 * s, width: 0.18 * s, height: 0.18 * s))
            }
        case .volLow:
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 0.18 * s, y: 0.38 * s))
            p.addLine(to: CGPoint(x: 0.38 * s, y: 0.38 * s))
            p.addLine(to: CGPoint(x: 0.62 * s, y: 0.20 * s))
            p.addLine(to: CGPoint(x: 0.62 * s, y: 0.80 * s))
            p.addLine(to: CGPoint(x: 0.38 * s, y: 0.62 * s))
            p.addLine(to: CGPoint(x: 0.18 * s, y: 0.62 * s))
            p.close()
            p.fill()
        case .volHigh:
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 0.08 * s, y: 0.38 * s))
            p.addLine(to: CGPoint(x: 0.26 * s, y: 0.38 * s))
            p.addLine(to: CGPoint(x: 0.46 * s, y: 0.20 * s))
            p.addLine(to: CGPoint(x: 0.46 * s, y: 0.80 * s))
            p.addLine(to: CGPoint(x: 0.26 * s, y: 0.62 * s))
            p.addLine(to: CGPoint(x: 0.08 * s, y: 0.62 * s))
            p.close()
            p.fill()
            for r in [CGFloat(0.16), 0.29, 0.42] {
                strokePath { arc in
                    arc.lineWidth = max(1.3, s * 0.068)
                    arc.addArc(withCenter: CGPoint(x: 0.48 * s, y: 0.50 * s), radius: r * s,
                               startAngle: -0.28 * .pi, endAngle: 0.28 * .pi, clockwise: true)
                }
            }
        case .heart, .heartSlash, .heartOutline:
            let hp = UIBezierPath()
            hp.move(to: CGPoint(x: 0.50 * s, y: 0.84 * s))
            hp.addCurve(to: CGPoint(x: 0.12 * s, y: 0.38 * s),
                        controlPoint1: CGPoint(x: 0.22 * s, y: 0.66 * s),
                        controlPoint2: CGPoint(x: 0.12 * s, y: 0.52 * s))
            hp.addArc(withCenter: CGPoint(x: 0.31 * s, y: 0.36 * s), radius: 0.19 * s, startAngle: .pi, endAngle: 0, clockwise: true)
            hp.addArc(withCenter: CGPoint(x: 0.69 * s, y: 0.36 * s), radius: 0.19 * s, startAngle: .pi, endAngle: 0, clockwise: true)
            hp.addCurve(to: CGPoint(x: 0.50 * s, y: 0.84 * s),
                        controlPoint1: CGPoint(x: 0.88 * s, y: 0.52 * s),
                        controlPoint2: CGPoint(x: 0.78 * s, y: 0.66 * s))
            hp.close()
            if kind == .heartOutline {
                hp.lineWidth = lw
                hp.lineJoinStyle = .round
                hp.stroke()
            } else {
                hp.fill()
            }
            if kind == .heartSlash {
                ctx.setBlendMode(.clear)
                strokePath { sp in
                    sp.lineWidth = s * 0.14
                    sp.move(to: CGPoint(x: 0.14 * s, y: 0.14 * s))
                    sp.addLine(to: CGPoint(x: 0.86 * s, y: 0.86 * s))
                }
                ctx.setBlendMode(.normal)
                strokePath { sp in
                    sp.lineWidth = s * 0.075
                    sp.move(to: CGPoint(x: 0.16 * s, y: 0.16 * s))
                    sp.addLine(to: CGPoint(x: 0.84 * s, y: 0.84 * s))
                }
            }
        case .cloudDown:
            strokePath { p in
                p.addArc(withCenter: CGPoint(x: 0.30 * s, y: 0.56 * s), radius: 0.16 * s, startAngle: 0.5 * .pi, endAngle: 1.55 * .pi, clockwise: true)
                p.addArc(withCenter: CGPoint(x: 0.52 * s, y: 0.42 * s), radius: 0.20 * s, startAngle: 1.15 * .pi, endAngle: 1.95 * .pi, clockwise: true)
                p.addArc(withCenter: CGPoint(x: 0.73 * s, y: 0.56 * s), radius: 0.14 * s, startAngle: 1.5 * .pi, endAngle: 0.5 * .pi, clockwise: true)
                p.move(to: CGPoint(x: 0.50 * s, y: 0.48 * s))
                p.addLine(to: CGPoint(x: 0.50 * s, y: 0.84 * s))
                p.move(to: CGPoint(x: 0.37 * s, y: 0.71 * s))
                p.addLine(to: CGPoint(x: 0.50 * s, y: 0.84 * s))
                p.addLine(to: CGPoint(x: 0.63 * s, y: 0.71 * s))
            }
        case .playNext:
            for y in [CGFloat(0.25), 0.48, 0.71] {
                strokePath { p in
                    p.move(to: CGPoint(x: 0.14 * s, y: y * s))
                    p.addLine(to: CGPoint(x: (y < 0.3 ? 0.84 : 0.56) * s, y: y * s))
                }
            }
            fillTriangle(0.68, 0.44, 0.68, 0.78, 0.92, 0.61)
        case .addPlaylist:
            ctx.fillEllipse(in: CGRect(x: 0.08 * s, y: 0.28 * s, width: 0.44 * s, height: 0.44 * s))
            ctx.setBlendMode(.clear)
            strokePath { p in
                p.lineWidth = s * 0.08
                p.move(to: CGPoint(x: 0.30 * s, y: 0.38 * s))
                p.addLine(to: CGPoint(x: 0.30 * s, y: 0.62 * s))
                p.move(to: CGPoint(x: 0.18 * s, y: 0.50 * s))
                p.addLine(to: CGPoint(x: 0.42 * s, y: 0.50 * s))
            }
            ctx.setBlendMode(.normal)
            for y in [CGFloat(0.32), 0.50, 0.68] {
                strokePath { p in
                    p.move(to: CGPoint(x: 0.60 * s, y: y * s))
                    p.addLine(to: CGPoint(x: 0.90 * s, y: y * s))
                }
            }
        case .share:
            strokePath { p in
                p.move(to: CGPoint(x: 0.50 * s, y: 0.62 * s))
                p.addLine(to: CGPoint(x: 0.50 * s, y: 0.16 * s))
                p.move(to: CGPoint(x: 0.34 * s, y: 0.32 * s))
                p.addLine(to: CGPoint(x: 0.50 * s, y: 0.16 * s))
                p.addLine(to: CGPoint(x: 0.66 * s, y: 0.32 * s))
                p.move(to: CGPoint(x: 0.30 * s, y: 0.42 * s))
                p.addLine(to: CGPoint(x: 0.18 * s, y: 0.42 * s))
                p.addLine(to: CGPoint(x: 0.18 * s, y: 0.86 * s))
                p.addLine(to: CGPoint(x: 0.82 * s, y: 0.86 * s))
                p.addLine(to: CGPoint(x: 0.82 * s, y: 0.42 * s))
                p.addLine(to: CGPoint(x: 0.70 * s, y: 0.42 * s))
            }
        case .plus:
            strokePath { p in
                p.lineWidth = max(1.8, s * 0.10)
                p.move(to: CGPoint(x: 0.50 * s, y: 0.20 * s))
                p.addLine(to: CGPoint(x: 0.50 * s, y: 0.80 * s))
                p.move(to: CGPoint(x: 0.20 * s, y: 0.50 * s))
                p.addLine(to: CGPoint(x: 0.80 * s, y: 0.50 * s))
            }
        case .lyrics:
            // Apple Music `quote.bubble` 风格：粗圆角对话框（左下竖直+45°斜边尖角）+ 居中实心双引号
            strokePath { p in
                p.lineWidth = max(2.0, s * 0.095)
                let l = 0.12 * s, r = 0.88 * s, t = 0.16 * s, b = 0.72 * s, cr = 0.15 * s
                p.move(to: CGPoint(x: l + cr, y: t))
                p.addLine(to: CGPoint(x: r - cr, y: t))
                p.addQuadCurve(to: CGPoint(x: r, y: t + cr), controlPoint: CGPoint(x: r, y: t))
                p.addLine(to: CGPoint(x: r, y: b - cr))
                p.addQuadCurve(to: CGPoint(x: r - cr, y: b), controlPoint: CGPoint(x: r, y: b))
                p.addLine(to: CGPoint(x: 0.48 * s, y: b))
                p.addLine(to: CGPoint(x: 0.30 * s, y: 0.88 * s))
                p.addLine(to: CGPoint(x: 0.30 * s, y: b))
                p.addLine(to: CGPoint(x: l + cr, y: b))
                p.addQuadCurve(to: CGPoint(x: l, y: b - cr), controlPoint: CGPoint(x: l, y: b))
                p.addLine(to: CGPoint(x: l, y: t + cr))
                p.addQuadCurve(to: CGPoint(x: l + cr, y: t), controlPoint: CGPoint(x: l, y: t))
                p.close()
            }
            for cx in [CGFloat(0.39), 0.61] {
                let rad = 0.075 * s
                let cy = 0.40 * s
                ctx.fillEllipse(in: CGRect(x: cx * s - rad, y: cy - rad, width: rad * 2, height: rad * 2))
                let tail = UIBezierPath()
                tail.move(to: CGPoint(x: cx * s + rad * 0.95, y: cy + rad * 0.10))
                tail.addCurve(to: CGPoint(x: cx * s - rad * 0.55, y: 0.57 * s),
                              controlPoint1: CGPoint(x: cx * s + rad * 1.05, y: 0.51 * s),
                              controlPoint2: CGPoint(x: cx * s + rad * 0.25, y: 0.57 * s))
                tail.addLine(to: CGPoint(x: cx * s - rad * 0.65, y: 0.525 * s))
                tail.addCurve(to: CGPoint(x: cx * s + rad * 0.25, y: cy + rad * 0.55),
                              controlPoint1: CGPoint(x: cx * s - rad * 0.05, y: 0.52 * s),
                              controlPoint2: CGPoint(x: cx * s + rad * 0.28, y: 0.49 * s))
                tail.close()
                tail.fill()
            }
        case .queue:
            fillTriangle(0.14, 0.21, 0.14, 0.45, 0.34, 0.33)
            strokePath { p in
                p.lineWidth = max(1.7, s * 0.08)
                p.move(to: CGPoint(x: 0.44 * s, y: 0.26 * s))
                p.addLine(to: CGPoint(x: 0.86 * s, y: 0.26 * s))
                p.move(to: CGPoint(x: 0.44 * s, y: 0.42 * s))
                p.addLine(to: CGPoint(x: 0.86 * s, y: 0.42 * s))
                p.move(to: CGPoint(x: 0.14 * s, y: 0.59 * s))
                p.addLine(to: CGPoint(x: 0.86 * s, y: 0.59 * s))
                p.move(to: CGPoint(x: 0.14 * s, y: 0.76 * s))
                p.addLine(to: CGPoint(x: 0.86 * s, y: 0.76 * s))
            }
        case .addToEnd:
            for y in [CGFloat(0.25), 0.48, 0.71] {
                strokePath { p in
                    p.move(to: CGPoint(x: 0.14 * s, y: y * s))
                    p.addLine(to: CGPoint(x: (y > 0.6 ? 0.84 : 0.56) * s, y: y * s))
                }
            }
            fillTriangle(0.68, 0.18, 0.68, 0.52, 0.92, 0.35)
        case .close:
            strokePath { p in
                p.lineWidth = max(1.6, s * 0.10)
                p.move(to: CGPoint(x: 0.28 * s, y: 0.28 * s))
                p.addLine(to: CGPoint(x: 0.72 * s, y: 0.72 * s))
                p.move(to: CGPoint(x: 0.72 * s, y: 0.28 * s))
                p.addLine(to: CGPoint(x: 0.28 * s, y: 0.72 * s))
            }
        case .dragHandle:
            for y in [CGFloat(0.32), 0.50, 0.68] {
                strokePath { p in
                    p.lineWidth = max(1.6, s * 0.085)
                    p.move(to: CGPoint(x: 0.18 * s, y: y * s))
                    p.addLine(to: CGPoint(x: 0.82 * s, y: y * s))
                }
            }
        }

        let result = UIGraphicsGetImageFromCurrentImageContext()
        return (result ?? UIImage()).withRenderingMode(.alwaysTemplate)
    }
}

// MARK: - 轻触觉反馈与 3 柱纯 CALayer 动态音律条（零 CPU/Timer 开销）

enum Haptic {
    static func light() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }
}

final class SoundWaveIndicatorView: UIView {
    private let bars: [CALayer] = [CALayer(), CALayer(), CALayer()]
    private var isAnimating = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        for bar in bars {
            bar.backgroundColor = Theme.accent.cgColor
            bar.cornerRadius = 1.0
            bar.anchorPoint = CGPoint(x: 0.5, y: 1.0)
            layer.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        let barW: CGFloat = 2.5
        let gap: CGFloat = 2.5
        let totalW = barW * 3 + gap * 2
        let startX = (w - totalW) / 2
        let staticRatios: [CGFloat] = [0.42, 0.78, 0.55]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let x = startX + CGFloat(i) * (barW + gap) + barW / 2
            bar.position = CGPoint(x: x, y: h)
            bar.bounds = CGRect(x: 0, y: 0, width: barW, height: max(3, h * staticRatios[i]))
        }
        CATransaction.commit()
        if isAnimating { startAnimations() }
    }

    func setAnimating(_ animating: Bool) {
        isAnimating = animating
        if animating {
            startAnimations()
        } else {
            for bar in bars { bar.removeAllAnimations() }
        }
    }

    private func startAnimations() {
        let h = max(10, bounds.height)
        let durations: [CFTimeInterval] = [0.46, 0.58, 0.42]
        let fromH: [CGFloat] = [h * 0.25, h * 0.40, h * 0.20]
        let toH: [CGFloat] = [h * 0.92, h * 0.98, h * 0.85]
        for (i, bar) in bars.enumerated() {
            let anim = CABasicAnimation(keyPath: "bounds.size.height")
            anim.fromValue = fromH[i]
            anim.toValue = toH[i]
            anim.duration = durations[i]
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            bar.add(anim, forKey: "wave")
        }
    }
}

// MARK: - 个人资料持久化与圆形头像控件（显示于资料库右上角，点击进入设置）

final class UserProfileStore {
    static let shared = UserProfileStore()

    static let presetColors: [UIColor] = [
        UIColor(red: 0xFA / 255.0, green: 0x2D / 255.0, blue: 0x48 / 255.0, alpha: 1.0), // 珊瑚红
        UIColor(red: 0x00 / 255.0, green: 0x7A / 255.0, blue: 0xFF / 255.0, alpha: 1.0), // 晴空蓝
        UIColor(red: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1.0), // 暮光紫
        UIColor(red: 0x34 / 255.0, green: 0xC7 / 255.0, blue: 0x59 / 255.0, alpha: 1.0), // 薄荷绿
        UIColor(red: 0x2C / 255.0, green: 0x2C / 255.0, blue: 0x2E / 255.0, alpha: 1.0)  // 曜石黑
    ]

    private let nameKey = "mm_profile_name"
    private let colorKey = "mm_profile_color_index"
    private var cachedAvatar: UIImage?

    private var avatarFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return docs.appendingPathComponent("profile_avatar.jpg", isDirectory: false)
    }

    var displayName: String {
        get {
            let saved = UserDefaults.standard.string(forKey: nameKey) ?? ""
            if !saved.isEmpty { return saved }
            let user = SubsonicAPI.shared.username
            return user.isEmpty ? "MiniMusic" : user
        }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: nameKey)
            NotificationCenter.default.post(name: .mmProfileChanged, object: nil)
        }
    }

    var colorIndex: Int {
        get {
            let idx = UserDefaults.standard.integer(forKey: colorKey)
            return max(0, min(idx, UserProfileStore.presetColors.count - 1))
        }
        set {
            UserDefaults.standard.set(max(0, min(newValue, UserProfileStore.presetColors.count - 1)), forKey: colorKey)
            NotificationCenter.default.post(name: .mmProfileChanged, object: nil)
        }
    }

    var presetColor: UIColor {
        return UserProfileStore.presetColors[colorIndex]
    }

    var initialText: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "M" }
        return String(first).uppercased()
    }

    func avatarImage() -> UIImage? {
        if let c = cachedAvatar { return c }
        let url = avatarFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 120
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        let img = renderCircularAvatar(cg: cg, side: 120)
        cachedAvatar = img
        return img
    }

    func saveAvatarImage(_ image: UIImage) {
        guard let cg = image.cgImage else { return }
        // 下采样为 120×120 正方形 JPEG（< 15KB），不占内存
        let side = 120
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs, bitmapInfo: info) else { return }
        ctx.interpolationQuality = .high
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let scale = max(CGFloat(side) / w, CGFloat(side) / h)
        let dw = w * scale, dh = h * scale
        ctx.draw(cg, in: CGRect(x: (CGFloat(side) - dw) / 2, y: (CGFloat(side) - dh) / 2, width: dw, height: dh))
        guard let cropped = ctx.makeImage() else { return }

        if let dest = CGImageDestinationCreateWithURL(avatarFileURL as CFURL, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cropped, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            CGImageDestinationFinalize(dest)
        }
        cachedAvatar = renderCircularAvatar(cg: cropped, side: side)
        NotificationCenter.default.post(name: .mmProfileChanged, object: nil)
    }

    func clearAvatarImage() {
        cachedAvatar = nil
        try? FileManager.default.removeItem(at: avatarFileURL)
        NotificationCenter.default.post(name: .mmProfileChanged, object: nil)
    }

    private func renderCircularAvatar(cg: CGImage, side: Int) -> UIImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs, bitmapInfo: info) else {
            return UIImage(cgImage: cg)
        }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        ctx.addEllipse(in: rect)
        ctx.clip()
        ctx.draw(cg, in: rect)
        guard let out = ctx.makeImage() else { return UIImage(cgImage: cg) }
        return UIImage(cgImage: out, scale: UIScreen.main.scale, orientation: .up)
    }
}

final class ProfileAvatarButton: UIControl {
    private let imageView = UIImageView()
    private let initialLabel = UILabel()
    private let diameter: CGFloat

    init(diameter: CGFloat = 34) {
        self.diameter = diameter
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        imageView.contentMode = .scaleAspectFill
        initialLabel.textAlignment = .center
        initialLabel.textColor = .white
        initialLabel.font = UIFont.boldSystemFont(ofSize: round(diameter * 0.44))
        initialLabel.isUserInteractionEnabled = false
        imageView.isUserInteractionEnabled = false

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "设置"
        layer.cornerRadius = diameter / 2
        layer.masksToBounds = false
        addSubview(imageView)
        addSubview(initialLabel)

        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .mmProfileChanged, object: nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.65 : 1.0 }
    }

    @objc func refresh() {
        if let img = UserProfileStore.shared.avatarImage() {
            imageView.image = img
            imageView.isHidden = false
            initialLabel.isHidden = true
            backgroundColor = .clear
        } else {
            imageView.image = nil
            imageView.isHidden = true
            initialLabel.isHidden = false
            initialLabel.text = UserProfileStore.shared.initialText
            backgroundColor = UserProfileStore.shared.presetColor
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (44 - bounds.width) / 2)
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.width / 2
        imageView.frame = bounds
        initialLabel.frame = bounds
    }
}

// MARK: - 全局轻提示（挂在主窗口顶部，覆盖弹窗且不被键盘遮挡）

enum Toast {
    private static var current: ToastView?
    private static var hideWork: DispatchWorkItem?

    static var mainWindow: UIWindow? { return (UIApplication.shared.delegate as? AppDelegate)?.window }

    static func show(_ message: String, retry: (() -> Void)? = nil) {
        guard let window = mainWindow else { return }
        hideWork?.cancel()
        current?.removeFromSuperview()

        let toast = ToastView(message: message, retry: retry)
        let maxW = min(window.bounds.width - 32, 420)
        let size = toast.fittingSize(maxWidth: maxW)
        let top = max(20, window.safeAreaInsets.top) + 10
        toast.frame = CGRect(x: (window.bounds.width - size.width) / 2, y: top, width: size.width, height: size.height)
        toast.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleBottomMargin]
        toast.alpha = 0
        window.addSubview(toast)
        current = toast
        UIView.animate(withDuration: 0.18) { toast.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: message)

        let work = DispatchWorkItem { hide() }
        hideWork = work
        var delay: TimeInterval = retry == nil ? 1.8 : 5.0
        if UIAccessibility.isVoiceOverRunning { delay += 4 }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    static func hide() {
        hideWork?.cancel()
        hideWork = nil
        guard let toast = current else { return }
        current = nil
        UIView.animate(withDuration: 0.18, animations: { toast.alpha = 0 }, completion: { _ in toast.removeFromSuperview() })
    }
}

private final class ToastView: UIView, UIGestureRecognizerDelegate {
    private let label = UILabel()
    private let retryButton = UIButton(type: .custom)
    private let retry: (() -> Void)?

    init(message: String, retry: (() -> Void)?) {
        self.retry = retry
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.13, alpha: 0.94)
        layer.cornerRadius = 12
        label.text = message
        label.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.numberOfLines = 2
        label.textAlignment = retry == nil ? .center : .left
        addSubview(label)
        if retry != nil {
            retryButton.setTitle("重试", for: .normal)
            retryButton.setTitleColor(UIColor(red: 1, green: 0.55, blue: 0.6, alpha: 1), for: .normal)
            retryButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 14)
            retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
            addSubview(retryButton)
            let tap = UITapGestureRecognizer(target: self, action: #selector(dismissTapped))
            tap.delegate = self
            addGestureRecognizer(tap)
        } else {
            isUserInteractionEnabled = false
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return !(touch.view?.isDescendant(of: retryButton) ?? false)
    }

    func fittingSize(maxWidth: CGFloat) -> CGSize {
        let extra: CGFloat = retry == nil ? 32 : 16 + 76
        let t = label.sizeThatFits(CGSize(width: maxWidth - extra, height: 60))
        return CGSize(width: min(maxWidth, ceil(t.width) + extra), height: max(retry == nil ? 40 : 44, ceil(t.height) + 20))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let extra: CGFloat = retry == nil ? 32 : 92
        label.frame = CGRect(x: 16, y: 0, width: max(0, bounds.width - extra), height: bounds.height)
        retryButton.frame = CGRect(x: bounds.width - 68, y: 0, width: 60, height: bounds.height)
    }

    @objc private func retryTapped() {
        Toast.hide()
        retry?()
    }

    @objc private func dismissTapped() { Toast.hide() }
}

// MARK: - 输入法组字检测（iOS 12 没有 searchTextField，遍历子视图查找）

extension UISearchBar {
    var mmTextField: UITextField? {
        func find(_ v: UIView) -> UITextField? {
            for sub in v.subviews {
                if let tf = sub as? UITextField { return tf }
                if let tf = find(sub) { return tf }
            }
            return nil
        }
        return find(self)
    }

    /// 拼音等输入法仍在组字时返回 true
    var mmIsComposing: Bool {
        guard let tf = mmTextField, let range = tf.markedTextRange else { return false }
        return tf.position(from: range.start, offset: 0) != nil
    }
}

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        guard let window = window else { return false }
        window.backgroundColor = Theme.background
        window.tintColor = Theme.accent

        // 全局导航栏与标签栏外观（关闭毛玻璃，纯色高不透明度）
        Theme.configureNavigationBar(UINavigationBar.appearance())
        UITabBar.appearance().tintColor = Theme.accent
        UITabBar.appearance().unselectedItemTintColor = Theme.iconSecondary

        // 后台音频会话：playback 类别（锁屏/切后台持续播放）
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            AudioEngine.shared.noteAudioSessionActivatedExternally()
        } catch {
            print("[MiniMusic] AVAudioSession setup error: \(error.localizedDescription)")
        }

        // 规范 3.5：启动后延迟 5 秒在 .background 队列扫描 Covers 磁盘缩略图缓存（>50MB 清至 <30MB）
        ImageDownsampler.shared.scheduleStartupDiskCacheCleanup()

        // 纯代码根容器：内部按 userInterfaceIdiom 切换 iPhone 4-Tab / iPad SplitView
        NotificationCenter.default.addObserver(forName: .mmPlaybackFailed, object: nil, queue: .main) { _ in
            let title = AudioEngine.shared.currentSong?.title ?? "歌曲"
            Toast.show("无法播放“\(title)”") { AudioEngine.shared.retryPlayback() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { FavoritesStore.shared.refresh() }

        window.rootViewController = MainContainerController()
        window.makeKeyAndVisible()
        return true
    }
}
