import UIKit
import ImageIO
import Darwin

// MARK: - 可取消的图片加载句柄

final class ImageLoadToken {
    private weak var owner: ImageDownsampler?
    private let memKey: String
    private let id: UUID

    init(memKey: String, id: UUID, owner: ImageDownsampler) {
        self.memKey = memKey
        self.id = id
        self.owner = owner
    }

    func cancel() {
        (owner ?? ImageDownsampler.shared).cancelLoad(memKey: memKey, id: id)
    }
}

private final class InFlightRequest {
    var callbacks: [UUID: (UIImage?) -> Void] = [:]
    var dataTask: URLSessionDataTask?
    var decodeOperation: BlockOperation?
    var isCancelled: Bool = false
}

// MARK: - ImageIO 双级缓存下采样器（规范 2.2 / 3.4 / 3.5）
// 内存：NSCache countLimit=100、totalCostLimit=8MB（cost = width*height*4），内存警告立即清空
// 磁盘：Library/Caches/Covers/<coverArtId>_<size>.jpg（JPEG 0.8），启动延迟 5s 后台扫描 >50MB 清至 <30MB
// 架构优化：受控 2 并发解码队列 + 独立无 URLCache 网络会话 + 滚动真取消 + CGImageDestination 零拷贝落盘

final class ImageDownsampler {
    static let shared = ImageDownsampler()

    let cache = NSCache<NSString, UIImage>()

    /// 仅供离线测试注入临时目录；生产恒为 nil（即 Library/Caches/Covers）
    var diskCacheDirectoryOverride: URL?

    private var placeholders: [String: UIImage] = [:]
    /// 相同 key 的在途请求合并（主线程读写），支持订阅者全部取消时真取消网络与解码任务
    private var inFlight: [String: InFlightRequest] = [:]

    /// 独立无 URLCache 的图片下载会话，避免封面在 URLCache 与 Covers/ 存两份，也不污染 JSON 缓存
    private let imageSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    /// 受控并发解码队列（贴合 iPhone 6 双核 A8，避免快滑时瞬时内存尖峰）
    private let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.minimusic.image.decode"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    /// 磁盘缩略图缓存硬上限：超过 50MB 清理至 30MB 以下
    private let diskMaxBytes = 50 * 1024 * 1024
    private let diskTargetBytes = 30 * 1024 * 1024

    private var coversDirectory: URL {
        if let overrideURL = diskCacheDirectoryOverride { return overrideURL }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("Covers", isDirectory: true)
    }

    private init() {
        cache.countLimit = 100
        cache.totalCostLimit = 8 * 1024 * 1024

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(clearMemoryCache),
                       name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        nc.addObserver(self, selector: #selector(clearMemoryCache),
                       name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(serverConfigChanged),
                       name: .mmServerConfigChanged, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc func clearMemoryCache() {
        cache.removeAllObjects()
    }

    @objc private func serverConfigChanged() {
        cache.removeAllObjects()
    }

    /// App 启动时调用：延迟 5 秒在低优先级 .background 队列执行磁盘扫描清理
    func scheduleStartupDiskCacheCleanup() {
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.cleanupDiskCacheIfNeeded()
        }
    }

    /// 超过 50MB 时，按 contentModificationDateKey 从旧到新删除至 30MB 以下
    func cleanupDiskCacheIfNeeded() {
        let fm = FileManager.default
        let dir = coversDirectory
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, date: Date, size: Int)] = []
        var totalSize = 0
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { continue }
            let size = values.fileSize ?? 0
            let date = values.contentModificationDate ?? Date.distantPast
            entries.append((file, date, size))
            totalSize += size
        }

        guard totalSize > diskMaxBytes else { return }
        entries.sort { $0.date < $1.date } // 从旧到新

        for entry in entries {
            if totalSize < diskTargetBytes { break }
            if (try? fm.removeItem(at: entry.url)) != nil {
                totalSize -= entry.size
            }
        }
    }

    /// 清空内存 + 磁盘缩略图缓存（供设置页“清除封面与接口缓存”使用）
    func clearAllCaches() {
        clearMemoryCache()
        let dir = coversDirectory
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: 缓存查询与可取消加载主流程

    private func cacheKey(coverArtID: String, pixelSize: Int, radius: CGFloat) -> String {
        return "\(coverArtID)_p\(pixelSize)_r\(Int(radius))"
    }

    /// 同步查询内存缓存（供 CoverImageView 复用时零闪烁直接赋值）
    func cachedImage(coverArtID: String?, pixelSize: Int, radius: CGFloat) -> UIImage? {
        guard let id = coverArtID, !id.isEmpty else { return nil }
        let key = cacheKey(coverArtID: id, pixelSize: pixelSize, radius: radius)
        return cache.object(forKey: key as NSString)
    }

    /// 主线程调用；命中内存缓存时同步回调 completion 并返回 nil；未命中返回可取消 ImageLoadToken
    @discardableResult
    func load(coverArtID: String?, serverSize: Int, pixelSize: Int, radius: CGFloat,
              completion: @escaping (UIImage?) -> Void) -> ImageLoadToken? {
        guard let id = coverArtID, !id.isEmpty,
              let url = SubsonicAPI.shared.coverArtURL(id: id, size: serverSize) else {
            if Thread.isMainThread {
                completion(nil)
            } else {
                DispatchQueue.main.async { completion(nil) }
            }
            return nil
        }

        let key = cacheKey(coverArtID: id, pixelSize: pixelSize, radius: radius)
        let tokenID = UUID()
        let token = ImageLoadToken(memKey: key, id: tokenID, owner: self)

        if Thread.isMainThread {
            return startLoadOnMain(coverArtID: id, downloadURL: url, pixelSize: pixelSize,
                                   radius: radius, key: key, tokenID: tokenID,
                                   completion: completion) ? token : nil
        }
        DispatchQueue.main.async {
            _ = self.startLoadOnMain(coverArtID: id, downloadURL: url, pixelSize: pixelSize,
                                     radius: radius, key: key, tokenID: tokenID,
                                     completion: completion)
        }
        return token
    }

    func cancelLoad(memKey: String, id: UUID) {
        if Thread.isMainThread {
            cancelLoadOnMain(memKey: memKey, id: id)
        } else {
            DispatchQueue.main.async {
                self.cancelLoadOnMain(memKey: memKey, id: id)
            }
        }
    }

    private func startLoadOnMain(coverArtID: String, downloadURL: URL, pixelSize: Int,
                                 radius: CGFloat, key: String, tokenID: UUID,
                                 completion: @escaping (UIImage?) -> Void) -> Bool {
        if let cached = cache.object(forKey: key as NSString) {
            completion(cached)
            return false
        }

        if let existing = inFlight[key], !existing.isCancelled {
            existing.callbacks[tokenID] = completion
            return true
        }

        let request = InFlightRequest()
        request.callbacks[tokenID] = completion
        inFlight[key] = request

        let diskURL = diskFileURL(coverArtID: coverArtID, pixelSize: pixelSize)
        startDiskRead(key: key, request: request, downloadURL: downloadURL,
                      diskURL: diskURL, pixelSize: pixelSize, radius: radius)
        return true
    }

    private func cancelLoadOnMain(memKey: String, id: UUID) {
        guard let request = inFlight[memKey] else { return }
        request.callbacks.removeValue(forKey: id)
        guard request.callbacks.isEmpty else { return }

        request.isCancelled = true
        request.dataTask?.cancel()
        request.decodeOperation?.cancel()
        request.dataTask = nil
        request.decodeOperation = nil
        inFlight.removeValue(forKey: memKey)
    }

    private func isCurrent(key: String, request: InFlightRequest) -> Bool {
        guard let current = inFlight[key] else { return false }
        return current === request && !request.isCancelled
    }

    private func finishOnMain(key: String, request: InFlightRequest, image: UIImage?, cost: Int) {
        guard isCurrent(key: key, request: request) else { return }
        inFlight.removeValue(forKey: key)
        request.dataTask = nil
        request.decodeOperation = nil

        if let img = image {
            cache.setObject(img, forKey: key as NSString, cost: cost)
        }
        let callbacks = Array(request.callbacks.values)
        request.callbacks.removeAll()
        for handler in callbacks {
            handler(image)
        }
    }

    private func startDiskRead(key: String, request: InFlightRequest, downloadURL: URL,
                               diskURL: URL, pixelSize: Int, radius: CGFloat) {
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let self = self, let op = op, !op.isCancelled else { return }
            var decodedImage: UIImage?
            var cost = 0
            autoreleasepool {
                if FileManager.default.fileExists(atPath: diskURL.path),
                   let cg = self.decodeDiskCGImage(at: diskURL) {
                    guard !op.isCancelled else { return }
                    cost = cg.width * cg.height * 4
                    decodedImage = self.makeDisplayImage(from: cg, pixelSize: pixelSize, radius: radius)
                }
            }
            guard !op.isCancelled else { return }
            if let img = decodedImage {
                DispatchQueue.main.async { [weak self] in
                    self?.finishOnMain(key: key, request: request, image: img, cost: cost)
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.startNetwork(key: key, request: request, downloadURL: downloadURL,
                                       diskURL: diskURL, pixelSize: pixelSize, radius: radius)
                }
            }
        }
        request.decodeOperation = op
        decodeQueue.addOperation(op)
    }

    private func startNetwork(key: String, request: InFlightRequest, downloadURL: URL,
                              diskURL: URL, pixelSize: Int, radius: CGFloat) {
        guard isCurrent(key: key, request: request) else { return }
        request.decodeOperation = nil

        let task = imageSession.dataTask(with: downloadURL) { [weak self] data, response, error in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isCurrent(key: key, request: request) else { return }
                request.dataTask = nil
                guard error == nil,
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data = data, !data.isEmpty else {
                    self.finishOnMain(key: key, request: request, image: nil, cost: 0)
                    return
                }
                self.startNetworkDecode(data: data, key: key, request: request,
                                        diskURL: diskURL, pixelSize: pixelSize, radius: radius)
            }
        }
        request.dataTask = task
        task.resume()
    }

    private func startNetworkDecode(data: Data, key: String, request: InFlightRequest,
                                    diskURL: URL, pixelSize: Int, radius: CGFloat) {
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let self = self, let op = op, !op.isCancelled else { return }
            var finalImage: UIImage?
            var cost = 0
            autoreleasepool {
                guard let cg = self.makeThumbnailCGImage(data: data, maxPixel: pixelSize) else { return }
                guard !op.isCancelled else { return }
                cost = cg.width * cg.height * 4
                // 下采样后的直角小图以 JPEG 0.8 原子落盘（3KB~15KB，无透明黑角问题）
                self.writeDiskJPEG(cg: cg, to: diskURL)
                guard !op.isCancelled else { return }
                finalImage = self.makeDisplayImage(from: cg, pixelSize: pixelSize, radius: radius)
            }
            guard !op.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                self?.finishOnMain(key: key, request: request, image: finalImage, cost: cost)
            }
        }
        request.decodeOperation = op
        decodeQueue.addOperation(op)
    }

    // MARK: ImageIO 硬解与位图绘制（全程不使用 UIImage(data:)）

    /// 磁盘缩略图已是目标尺寸，直接 ImageIO 硬解，避免二次缩略图重采样
    private func decodeDiskCGImage(at url: URL) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let decodeOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, decodeOptions)
    }

    private func makeThumbnailCGImage(data: Data, maxPixel: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    private func makeDisplayImage(from cg: CGImage, pixelSize: Int, radius: CGFloat) -> UIImage {
        let pointSize = CGFloat(pixelSize) / max(UIScreen.main.scale, 1.0)
        let scaleFactor = CGFloat(cg.width) / pointSize
        if radius <= 0 {
            return UIImage(cgImage: cg, scale: scaleFactor, orientation: .up)
        }
        let w = cg.width, h = cg.height
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs, bitmapInfo: bitmapInfo) else {
            return UIImage(cgImage: cg)
        }
        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let maxR = min(CGFloat(w), CGFloat(h)) / 2.0
        let r = min(radius * scaleFactor, maxR)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.clip()
        ctx.draw(cg, in: rect)
        ctx.restoreGState()

        // 后台位图预绘 0.5pt 极细描边，彻底免除主线程 CALayer.borderWidth / cornerRadius 合成开销
        let strokeW = max(1.0, Theme.hairline * scaleFactor)
        let insetRect = rect.insetBy(dx: strokeW * 0.5, dy: strokeW * 0.5)
        let strokeR = max(0, r - strokeW * 0.5)
        ctx.setStrokeColor(UIColor(white: 0, alpha: 0.06).cgColor)
        ctx.setLineWidth(strokeW)
        ctx.addPath(CGPath(roundedRect: insetRect, cornerWidth: strokeR, cornerHeight: strokeR, transform: nil))
        ctx.strokePath()

        guard let out = ctx.makeImage() else { return UIImage(cgImage: cg) }
        return UIImage(cgImage: out, scale: scaleFactor, orientation: .up)
    }

    private func diskFileURL(coverArtID: String, pixelSize: Int) -> URL {
        return coversDirectory.appendingPathComponent("\(safeFileName(coverArtID))_\(pixelSize).jpg", isDirectory: false)
    }

    /// 过滤文件名非法字符，防止路径分隔符越界
    private func safeFileName(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let scalars = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(scalars.prefix(100))
    }

    /// 直接通过 CGImageDestination 写盘，消除 UIImage + Data 中间内存拷贝，并用同目录 rename 原子替换
    private func writeDiskJPEG(cg: CGImage, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
        let tempURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempURL) }

        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, "public.jpeg" as CFString, 1, nil) else {
            return
        }
        let props = [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        CGImageDestinationAddImage(dest, cg, props)
        guard CGImageDestinationFinalize(dest) else { return }

        tempURL.path.withCString { src in
            url.path.withCString { dst in
                _ = rename(src, dst)
            }
        }
    }

    /// 直角/圆角浅灰占位图（radius <= 0 时使用 opaque=true 消除 GPU Alpha 混合）
    func placeholder(radius: CGFloat, side: CGFloat) -> UIImage {
        let rKey = Int(radius.rounded())
        let sKey = Int(side.rounded())
        let key = "\(rKey)_\(sKey)"
        if let p = placeholders[key] { return p }

        let s = max(side, 24)
        UIGraphicsBeginImageContextWithOptions(CGSize(width: s, height: s), radius <= 0, 0)
        Theme.buttonBackground.setFill()
        if radius <= 0 {
            UIRectFill(CGRect(x: 0, y: 0, width: s, height: s))
        } else {
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: s, height: s), cornerRadius: radius).fill()
        }

        if s >= 40 { // 大占位图画唱片纹理，小直角缩略图保持纯色浅灰更干净
            UIColor(red: 0xD1 / 255.0, green: 0xD1 / 255.0, blue: 0xD6 / 255.0, alpha: 1.0).setFill()
            let discD = s * 0.58
            UIBezierPath(ovalIn: CGRect(x: (s - discD) / 2, y: (s - discD) / 2, width: discD, height: discD)).fill()
            UIColor.white.setFill()
            let holeD = s * 0.13
            UIBezierPath(ovalIn: CGRect(x: (s - holeD) / 2, y: (s - holeD) / 2, width: holeD, height: holeD)).fill()
        }

        if radius > 0 {
            let strokeW = Theme.hairline
            let insetRect = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: strokeW * 0.5, dy: strokeW * 0.5)
            let strokePath = UIBezierPath(roundedRect: insetRect, cornerRadius: max(0, radius - strokeW * 0.5))
            strokePath.lineWidth = strokeW
            UIColor(white: 0, alpha: 0.06).setStroke()
            strokePath.stroke()
        }

        let img = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        if let img = img { placeholders[key] = img }
        return img ?? UIImage()
    }
}

// MARK: - 防复用串图封面视图（命中内存缓存零闪烁 + 滚动真取消在途网络与解码）

final class CoverImageView: UIImageView {
    private(set) var representedID: String?
    private var generation = 0
    private var placeholderRadius: CGFloat = 0
    private var currentToken: ImageLoadToken?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .scaleAspectFill
        clipsToBounds = false
        layer.masksToBounds = false
        layer.shadowOpacity = 0 // 列表缩略图零阴影开销
    }

    convenience init() {
        self.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCover(coverArtID: String?, pixelSize: Int, radius: CGFloat, serverSize: Int? = nil) {
        currentToken?.cancel()
        currentToken = nil

        generation += 1
        let gen = generation
        representedID = coverArtID
        placeholderRadius = radius

        // 优先同步查内存缓存：命中直接赋值，滚动复用零闪烁且不触发多余图层切换
        if let cached = ImageDownsampler.shared.cachedImage(coverArtID: coverArtID,
                                                            pixelSize: pixelSize, radius: radius) {
            image = cached
            return
        }

        // 未命中时先显示占位图，再发起可取消的异步加载
        let side = bounds.width > 0 ? bounds.width : 44
        image = ImageDownsampler.shared.placeholder(radius: radius, side: side)

        let srvSize = serverSize ?? (pixelSize <= 100 ? 150 : (pixelSize <= 320 ? 320 : 520))
        currentToken = ImageDownsampler.shared.load(coverArtID: coverArtID, serverSize: srvSize,
                                                    pixelSize: pixelSize, radius: radius) { [weak self] img in
            guard let self = self, self.generation == gen else { return }
            guard self.representedID == coverArtID else { return }
            self.currentToken = nil
            if let img = img { self.image = img }
        }
    }

    func cancelLoad() {
        currentToken?.cancel()
        currentToken = nil
        generation += 1
        representedID = nil
        image = ImageDownsampler.shared.placeholder(radius: placeholderRadius, side: max(bounds.width, 24))
    }
}
