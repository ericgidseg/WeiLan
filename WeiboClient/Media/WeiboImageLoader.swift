import CryptoKit
import Foundation
import ImageIO
import UIKit

/// 微博图片加载管线（信息流专用，只出缩略图，不解全尺寸原图）。
///
/// 三级结构：内存（NSCache 64MB）→ 磁盘（Library/Caches/weibo-img，~150MB 按 mtime LRU）
/// → 网络（ephemeral URLSession）。所有磁盘/在途状态用一把 NSLock 串行保护。
///
/// Cookie 统一走 SessionStore.shared.cookieStore：session 关掉自动 Cookie，
/// 需要鉴权的图（attachment.api.weibo.com 之类，传 `needsAuth: true`）手动注入；
/// 每个响应的 Set-Cookie 都回喂给 CookieStore 滚动续期。
final class WeiboImageLoader: @unchecked Sendable {
    static let shared = WeiboImageLoader()

    /// 内存解码尺寸档：避免给 40pt 头像解 1200px 大图（省 >90% 内存与解码 CPU），
    /// 同时给大图查看器/长图/保存提供高分辨率档。
    enum SizeBucket: String, Hashable, Sendable {
        /// 头像（24–64pt @3x ≤ 240px）
        case avatar
        /// 九宫格/评论附图缩略（≤ 600px）
        case thumb
        /// 信息流单图/视频封面（≤ 1200px）
        case feed
        /// 大图查看器/原图保存（尽量保留清晰度，长图不压糊）
        case full

        var maxPixel: Int {
            switch self {
            case .avatar: return 240
            case .thumb: return 600
            case .feed: return 1200
            case .full: return 4096
            }
        }
    }

    private struct FlightKey: Hashable {
        let url: URL
        let bucket: SizeBucket
    }

    // MARK: - 配置

    /// 磁盘缓存软上限；超限后按修改时间从旧到新删到 80%
    private let diskLimit = 150 * 1024 * 1024
    /// 每写入多少张图触发一次后台磁盘淘汰（避免每张图扫目录堵锁）
    private let evictIntervalWrites = 24

    // MARK: - 状态

    private let memory = NSCache<NSString, UIImage>()
    /// URL → 原图宽高比（width / height），供 SinglePicCell 复用首帧零跳动
    private let aspectRatios = NSCache<NSURL, NSNumber>()
    private let lock = NSLock()
    /// 在途下载按 (URL, bucket) 去重
    private var inFlight: [FlightKey: Task<UIImage?, Never>] = [:]
    private var writesSinceEvict = 0
    private var evictionScheduled = false
    private let evictionQueue = DispatchQueue(label: "weilan.img-evict", qos: .utility)
    private let session: URLSession
    private let cacheDir: URL

    private init() {
        memory.totalCostLimit = 80 * 1024 * 1024
        memory.countLimit = 600
        aspectRatios.countLimit = 1000

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil // 关掉自动 Cookie，CookieStore 是唯一来源
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: config)

        cacheDir = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { $0.appendingPathComponent("weibo-img", isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("weibo-img", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    // MARK: - 对外接口

    /// 同步内存命中（NSCache 线程安全）：供 RemoteImage 首帧零闪烁直出。
    func cachedImage(for url: URL, bucket: SizeBucket = .feed) -> UIImage? {
        if let exact = memory.object(forKey: memoryKey(url, bucket: bucket)) {
            return exact
        }
        // 高清档已在内存里时可直接复用给小档，避免重复解码/闪占位
        if bucket != .full, let full = memory.object(forKey: memoryKey(url, bucket: .full)) {
            return full
        }
        if bucket == .avatar || bucket == .thumb,
           let feed = memory.object(forKey: memoryKey(url, bucket: .feed)) {
            return feed
        }
        return nil
    }

    /// 任意档位内存命中（供大图查看器秒出占位缩略图）。
    func cachedAnyBucket(for url: URL) -> UIImage? {
        for bucket in [SizeBucket.full, .feed, .thumb, .avatar] {
            if let img = memory.object(forKey: memoryKey(url, bucket: bucket)) {
                return img
            }
        }
        return nil
    }

    /// 同步取原图宽高比（width / height），避免 SinglePicCell 滚动复用时高度跳变。
    func cachedAspectRatio(for url: URL) -> CGFloat? {
        aspectRatios.object(forKey: url as NSURL).map { CGFloat($0.doubleValue) }
    }

    /// 取图：内存 → 磁盘 → 网络，任一环节命中即返回已预解压的位图。
    /// - Parameter needsAuth: attachment.api.weibo.com 这类要登录 Cookie 的图传 true
    func image(for url: URL, needsAuth: Bool = false, bucket: SizeBucket = .feed) async -> UIImage? {
        if let cached = cachedImage(for: url, bucket: bucket) {
            return cached
        }

        let key = FlightKey(url: url, bucket: bucket)
        // 同一个 (URL, bucket) 只跑一次任务，清理放在任务收尾里防并发竞争误删。
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[key] {
                return existing
            }
            let created = Task.detached(priority: .utility) {
                let result = await self.load(url: url, needsAuth: needsAuth, bucket: bucket)
                self.lock.withLock { _ = self.inFlight.removeValue(forKey: key) }
                return result
            }
            inFlight[key] = created
            return created
        }

        return await task.value
    }

    /// 设置页「清除图片缓存」显示用：当前磁盘缓存总字节数。
    func diskUsage() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: cacheDir, includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return files.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// 清空内存 + 磁盘缓存（设置页「清除图片缓存」）。
    func clearDiskCache() {
        memory.removeAllObjects()
        aspectRatios.removeAllObjects()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: cacheDir, includingPropertiesForKeys: nil
        )) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: - 加载主流程

    private func load(url: URL, needsAuth: Bool, bucket: SizeBucket) async -> UIImage? {
        let file = cacheFile(for: url)

        // 磁盘命中：后台预解压 + 节流刷新 mtime 续命 LRU
        if let data = try? Data(contentsOf: file) {
            touchIfStale(file)
            if let decoded = Self.decode(from: data, bucket: bucket) {
                recordAspect(decoded.aspectRatio, for: url)
                cacheInMemory(decoded.image, for: url, bucket: bucket)
                return decoded.image
            }
        }

        // 网络
        var request = URLRequest(url: url)
        // 新浪图床有防盗链，挂个微博 Referer 最稳
        request.setValue("https://m.weibo.cn/", forHTTPHeaderField: "Referer")
        if needsAuth, let header = await Self.authCookieHeader(for: url) {
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }

        // Set-Cookie 回喂，保持登录态滚动
        if let fields = http.allHeaderFields as? [String: String] {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !cookies.isEmpty {
                SessionStore.shared.cookieStore.set(cookies)
            }
        }

        guard (200..<300).contains(http.statusCode), !data.isEmpty else {
            return nil
        }

        storeToDisk(data, at: file)
        guard let decoded = Self.decode(from: data, bucket: bucket) else { return nil }
        recordAspect(decoded.aspectRatio, for: url)
        cacheInMemory(decoded.image, for: url, bucket: bucket)
        return decoded.image
    }

    // MARK: - 缓存细节

    private func memoryKey(_ url: URL, bucket: SizeBucket) -> NSString {
        "\(bucket.rawValue)|\(url.absoluteString)" as NSString
    }

    private func recordAspect(_ ratio: CGFloat?, for url: URL) {
        guard let ratio, ratio.isFinite, ratio > 0 else { return }
        aspectRatios.setObject(NSNumber(value: Double(ratio)), forKey: url as NSURL)
    }

    private func cacheInMemory(_ image: UIImage, for url: URL, bucket: SizeBucket) {
        // cost 用解码后体积估，比压缩包大小更接近真实内存占用
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        memory.setObject(image, forKey: memoryKey(url, bucket: bucket), cost: cost)
    }

    private func cacheFile(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDir.appendingPathComponent(name)
    }

    private func storeToDisk(_ data: Data, at file: URL) {
        try? data.write(to: file, options: .atomic)
        let shouldEvict = lock.withLock { () -> Bool in
            writesSinceEvict += 1
            guard writesSinceEvict >= evictIntervalWrites, !evictionScheduled else { return false }
            writesSinceEvict = 0
            evictionScheduled = true
            return true
        }
        if shouldEvict {
            evictionQueue.async { [weak self] in
                self?.evictIfNeeded()
                self?.lock.withLock { self?.evictionScheduled = false }
            }
        }
    }

    /// 节流刷新 mtime：距离上次修改超 1 小时才写属性，减少热读时的文件系统元数据写入。
    private func touchIfStale(_ file: URL) {
        let now = Date()
        if let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           now.timeIntervalSince(mtime) < 3600 {
            return
        }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
    }

    /// 仅在 evictionQueue 串行运行，绝不阻塞主线程或在途下载锁：超软上限按 mtime 删到 80%。
    private func evictIfNeeded() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? fm.contentsOfDirectory(
            at: cacheDir, includingPropertiesForKeys: keys
        ) else { return }

        var entries: [(url: URL, size: Int, mtime: Date)] = []
        entries.reserveCapacity(files.count)
        var total = 0
        for file in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize else { continue }
            total += size
            entries.append((file, size, values.contentModificationDate ?? .distantPast))
        }
        guard total > diskLimit else { return }

        let target = Int(Double(diskLimit) * 0.8)
        for entry in entries.sorted(by: { $0.mtime < $1.mtime }) {
            if total <= target { break }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    // MARK: - 登录态 Cookie 接线

    /// 需要鉴权的请求先问 cookieHeader(for:)，拿不到再用 cookies(for:) 手工拼一份
    private static func authCookieHeader(for url: URL) async -> String? {
        let store = SessionStore.shared.cookieStore
        if let header = store.cookieHeader(for: url), !header.isEmpty {
            return header
        }
        let header = store.cookies(for: url)
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
        return header.isEmpty ? nil : header
    }

    // MARK: - 解码（全后台预解压：kCGImageSourceShouldCacheImmediately=true）

    private struct DecodedImage {
        let image: UIImage
        let aspectRatio: CGFloat?
    }

    private static func decode(from data: Data, bucket: SizeBucket) -> DecodedImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }

        // 读取原始像素宽高与方向，用来记录精确宽高比及长图判定
        var origAspect: CGFloat?
        var pixelWidth = 0
        var pixelHeight = 0
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int,
           w > 0, h > 0 {
            let orient = props[kCGImagePropertyOrientation] as? Int ?? 1
            let rotated = (5...8).contains(orient)
            pixelWidth = rotated ? h : w
            pixelHeight = rotated ? w : h
            origAspect = CGFloat(pixelWidth) / CGFloat(pixelHeight)
        }

        // 大图查看器对高瘦长图（如 1080×8000）若按 maxPixel=4096 缩长边，宽度会被压糊；
        // 总像素在 2400 万以内时保留清晰尺寸（最高放宽到 8192px 长边）。
        var maxPixel = bucket.maxPixel
        if bucket == .full, pixelWidth > 0, pixelHeight > 0 {
            let totalPixels = pixelWidth * pixelHeight
            if totalPixels <= 24_000_000 {
                maxPixel = min(max(pixelWidth, pixelHeight), 8192)
            }
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let ratio = origAspect ?? (CGFloat(cgImage.width) / CGFloat(max(cgImage.height, 1)))
        return DecodedImage(image: UIImage(cgImage: cgImage), aspectRatio: ratio)
    }
}
