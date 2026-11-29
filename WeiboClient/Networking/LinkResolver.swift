import Foundation

/// 跳转链展开（v1.8c spec §26）：点开的 http(s) 链接先跟完重定向拿到最终
/// 地址再分类——「按展开后的最终地址判断类型，判不准的保守进浏览器」。
///
/// 根因背景：微博正文「查看图片」锚点的 href 是 t.cn 短链或站内跳转链，
/// 不是 sinaimg 直链。旧路由直接按原 href 分类，t.cn 一律判成网页进
/// Safari，Safari 不带 Referer 请求 sinaimg 必 403。展开后真身是
/// `*.sinaimg.cn` 的进单图查看器（查看器走 WeiboImageLoader，自带
/// Referer）；仍是 HTML 页的按最终地址进 Safari（保守正确分支）。
///
/// - `URLSession.data(for:)` 自动跟随重定向，`response.url` 即最终地址；
///   ephemeral 配置，不带/不收任何 cookie——展开是纯探测，不许污染登录态。
/// - 超时 8s；失败/超时原样返回（保守进浏览器）。
/// - 内存缓存 + 并发去重：t.cn 短链展开一次后二次点击秒出。
final class LinkResolver: @unchecked Sendable {
    static let shared = LinkResolver()

    private let lock = NSLock()
    private let cache: NSCache<NSURL, NSURL> = {
        let c = NSCache<NSURL, NSURL>()
        c.countLimit = 512
        return c
    }()
    private var inFlight: [URL: Task<URL, Never>] = [:]
    private let session: URLSession

    /// 移动版 UA：m.weibo.cn 系跳转页对桌面 UA 的响应形状不同，展开探测
    /// 要与正文浏览同一身份。
    private static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 8
        session = URLSession(configuration: config)
    }

    // MARK: - 不需要展开的判定（纯函数，单测覆盖）

    /// 不需要展开、直接原样返回的情况：
    /// - 非 http/https scheme；
    /// - host 后缀是 `sinaimg.cn`（本来就是直链）；
    /// - host 是 `weibo.com`/`m.weibo.cn`/`www.weibo.com` 且路径以图片
    ///   扩展名结尾（几乎不可能但防御）。
    static func needsResolution(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix("sinaimg.cn") { return false }
        let isWeiboHost = host == "weibo.com" || host == "www.weibo.com" || host == "m.weibo.cn"
        if isWeiboHost {
            let path = url.path.lowercased()
            for ext in [".jpg", ".jpeg", ".png", ".gif", ".webp"] where path.hasSuffix(ext) {
                return false
            }
        }
        return true
    }

    // MARK: - 展开

    /// 展开重定向拿最终地址。不需要展开的/失败的原样返回。
    func resolve(_ url: URL) async -> URL {
        guard Self.needsResolution(url) else { return url }
        if let cached = cache.object(forKey: url as NSURL) as URL? {
            return cached
        }

        // 同一 URL 并发去重：锁内只做字典读写，await 一律在锁外。
        // 清理放在任务收尾里执行，避免并发等待者误删后续新任务。
        let task: Task<URL, Never> = lock.withLock {
            if let existing = inFlight[url] {
                return existing
            }
            let created = Task.detached(priority: .utility) {
                let resolved = await self.followRedirects(url)
                self.lock.withLock { _ = self.inFlight.removeValue(forKey: url) }
                return resolved
            }
            inFlight[url] = created
            return created
        }

        return await task.value
    }

    private func followRedirects(_ url: URL) async -> URL {
        var request = URLRequest(url: url)
        request.setValue(Self.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        // 使用 bytes(for:) 仅跟完重定向并拿到响应头，立即释放流——避免为解析
        // t.cn 短链而下载数 MB 的原图或大页面正文。
        guard let (bytes, response) = try? await session.bytes(for: request) else {
            // 失败/超时：原样返回，保守进浏览器（规格）。
            return url
        }
        bytes.task.cancel()
        let final = response.url ?? url
        cache.setObject(final as NSURL, forKey: url as NSURL)
        return final
    }
}
