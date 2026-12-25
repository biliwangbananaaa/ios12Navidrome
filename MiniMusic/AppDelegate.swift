import UIKit
import AVFoundation

// MARK: - 全局主题与通知常量（严格对齐规范 3.1，纯 iOS 12 静态颜色，零动态材质开销）

enum Theme {
    static let accent = UIColor(red: 0xFA / 255.0, green: 0x2D / 255.0, blue: 0x48 / 255.0, alpha: 1.0) // #FA2D48
    static let background = UIColor.white
    static let sidebarBackground = UIColor(red: 0xF9 / 255.0, green: 0xF9 / 255.0, blue: 0xF9 / 255.0, alpha: 1.0) // #F9F9F9
    static let barBackground = UIColor(white: 0.98, alpha: 1.0) // 100% 不透明纯色，消除底部播放条 GPU Alpha 混合
    static let separator = UIColor(red: 0xE5 / 255.0, green: 0xE5 / 255.0, blue: 0xEA / 255.0, alpha: 1.0) // #E5E5EA
    static let primaryText = UIColor.black
    static let secondaryText = UIColor(red: 0x8E / 255.0, green: 0x8E / 255.0, blue: 0x93 / 255.0, alpha: 1.0) // #8E8E93
    static let buttonBackground = UIColor(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0, alpha: 1.0) // #F2F2F7
    static let chevronGray = UIColor(red: 0xC7 / 255.0, green: 0xC7 / 255.0, blue: 0xCC / 255.0, alpha: 1.0)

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
            NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 17),
            NSAttributedString.Key.foregroundColor: primaryText
        ]
        bar.largeTitleTextAttributes = [
            NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 34),
            NSAttributedString.Key.foregroundColor: primaryText
        ]
        bar.shadowImage = hairlineImage()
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
        case library, playlist, search, settings
        case play, pause, next, prev, shuffle, repeatAll, repeatOne
        case chevron, chevronDown, clock, person, album, musicNote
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
            for col in 0..<2 {
                for row in 0..<2 {
                    let r = CGRect(x: (0.13 + CGFloat(col) * 0.41) * s, y: (0.13 + CGFloat(row) * 0.41) * s,
                                   width: 0.33 * s, height: 0.33 * s)
                    let p = UIBezierPath(roundedRect: r, cornerRadius: 0.07 * s)
                    p.lineWidth = lw
                    p.stroke()
                }
            }
        case .playlist:
            for y in [CGFloat(0.25), 0.50, 0.75] {
                strokePath { p in
                    p.move(to: CGPoint(x: 0.32 * s, y: y * s))
                    p.addLine(to: CGPoint(x: 0.88 * s, y: y * s))
                }
                ctx.fillEllipse(in: CGRect(x: 0.12 * s, y: (y - 0.045) * s, width: 0.09 * s, height: 0.09 * s))
            }
        case .search:
            strokePath { p in
                p.addArc(withCenter: CGPoint(x: 0.45 * s, y: 0.45 * s), radius: 0.28 * s, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            }
            strokePath { p in
                p.lineWidth = s * 0.10
                p.move(to: CGPoint(x: 0.65 * s, y: 0.65 * s))
                p.addLine(to: CGPoint(x: 0.88 * s, y: 0.88 * s))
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
                p.move(to: CGPoint(x: 0.08 * s, y: 0.29 * s))
                p.addCurve(to: CGPoint(x: 0.80 * s, y: 0.71 * s), controlPoint1: CGPoint(x: 0.42 * s, y: 0.29 * s), controlPoint2: CGPoint(x: 0.56 * s, y: 0.71 * s))
                p.move(to: CGPoint(x: 0.08 * s, y: 0.71 * s))
                p.addCurve(to: CGPoint(x: 0.80 * s, y: 0.29 * s), controlPoint1: CGPoint(x: 0.42 * s, y: 0.71 * s), controlPoint2: CGPoint(x: 0.56 * s, y: 0.29 * s))
            }
            fillTriangle(0.75, 0.18, 0.75, 0.40, 0.96, 0.29)
            fillTriangle(0.75, 0.60, 0.75, 0.82, 0.96, 0.71)
        case .repeatAll, .repeatOne:
            strokePath { p in
                p.move(to: CGPoint(x: 0.14 * s, y: 0.48 * s))
                p.addCurve(to: CGPoint(x: 0.86 * s, y: 0.48 * s), controlPoint1: CGPoint(x: 0.14 * s, y: 0.22 * s), controlPoint2: CGPoint(x: 0.86 * s, y: 0.22 * s))
                p.move(to: CGPoint(x: 0.86 * s, y: 0.52 * s))
                p.addCurve(to: CGPoint(x: 0.14 * s, y: 0.52 * s), controlPoint1: CGPoint(x: 0.86 * s, y: 0.78 * s), controlPoint2: CGPoint(x: 0.14 * s, y: 0.78 * s))
            }
            fillTriangle(0.75, 0.42, 0.97, 0.42, 0.86, 0.60)
            fillTriangle(0.03, 0.58, 0.25, 0.58, 0.14, 0.40)
            if kind == .repeatOne {
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: s * 0.30),
                    NSAttributedString.Key.foregroundColor: UIColor.black
                ]
                let str = NSString(string: "1")
                let sz = str.size(withAttributes: attrs)
                str.draw(at: CGPoint(x: (s - sz.width) / 2, y: (s - sz.height) / 2 + s * 0.01), withAttributes: attrs)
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
        }

        let result = UIGraphicsGetImageFromCurrentImageContext()
        return (result ?? UIImage()).withRenderingMode(.alwaysTemplate)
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
        UITabBar.appearance().unselectedItemTintColor = Theme.secondaryText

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
        window.rootViewController = MainContainerController()
        window.makeKeyAndVisible()
        return true
    }
}
