import Foundation
import WebKit

/// Weibo cookie jar backed by `HTTPCookieStorage`, namespaced to the Weibo
/// domains and mirrored into `UserDefaults` so login survives relaunch.
///
/// Rolling renewal (api-notes: every response's `Set-Cookie` may refresh
/// `SUB`/`ALF`/`_T_WM`) happens two ways:
/// - `URLSessionConfiguration.httpCookieStorage` + `httpShouldSetCookies`
///   feeds the shared storage automatically, and `WeiboApi` additionally
///   calls `captureSetCookieHeaders(_:for:)` on every response;
/// - the login `WKWebView`'s cookies come in through `harvest(from:)`.
///
/// `SessionStore.shared.cookieStore` points at `CookieStore.shared`; both
/// are reachable without actor hops because the networking/image layers
/// call them synchronously.
final class CookieStore: @unchecked Sendable {

    /// Shared jar — the instance `SessionStore` and `CookieJar.shared` use.
    static let shared = CookieStore()

    /// Domains this jar owns. Cookies for other domains are ignored by
    /// `cookies(for:)` and are never persisted. `sina.com.cn` is in the
    /// set: passport SSO lands SUB on login.sina.com.cn for some accounts.
    private static let managedDomains = ["weibo.cn", "weibo.com",
                                         "passport.weibo.cn", "sina.com.cn", "sina.com"]

    private let storage: HTTPCookieStorage
    private let defaults: UserDefaults
    private let defaultsKey = "weibo.cookies.v1"
    private let lock = NSLock()

    init(storage: HTTPCookieStorage = .shared, defaults: UserDefaults = .standard) {
        self.storage = storage
        self.defaults = defaults
        restoreFromDefaults()
    }

    // MARK: - Contract API (used by WeiboApi / WeiboImageLoader / login flow)

    /// `Cookie:` header value for `url`, or nil when nothing applies.
    ///
    /// 同名票多份并存时（例：.weibo.cn 死票 + 镜像克隆各一张 SUB）哪份
    /// 真正出站【不确定】：HTTPCookieStorage.cookies(for:) 的顺序苹果
    /// 无文档承诺（民间观察是按路径特异度/创建序），requestHeaderFields
    /// 原样串联，服务端读到重复名通常取第一份——也就是说带的是哪张
    /// 由存储内部顺序掷骰子。所以「判官死刑后掐干净 .weibo.cn 死票」
    /// 是正确性的前提：掐干净后同名只剩一份，无赌可掷。此处不改设计，
    /// 但诊断若再见到罐内同名双份，第一反应应是掐票链漏了，而不是
    /// 指望这里的顺序碰巧正确。
    func cookieHeader(for url: URL) -> String? {
        guard let header = HTTPCookie.requestHeaderFields(with: cookies(for: url))["Cookie"],
              !header.isEmpty else { return nil }
        return header
    }

    /// `Cookie:` header，可排掉「域恰好是 .weibo.cn 的 XSRF-TOKEN」——那是
    /// 镜像克隆出去的份（m.weibo.cn 那份是服务器轮换签的真身）。真身域
    /// 是 m.weibo.cn，恰巧一模一样撞在 .weibo.cn 上的概率可以忽略。
    /// 探针矩阵里「去掉克隆那份」的车道用它。
    func cookieHeader(for url: URL, droppingCloneXSRF drop: Bool) -> String? {
        guard drop else { return cookieHeader(for: url) }
        let matching = cookies(for: url).filter {
            !($0.name == "XSRF-TOKEN"
                && ($0.domain == ".weibo.cn" || $0.domain == "weibo.cn"))
        }
        guard let header = HTTPCookie.requestHeaderFields(with: matching)["Cookie"],
              !header.isEmpty else { return nil }
        return header
    }

    /// Value of one cookie by name on `host` (e.g. `XSRF-TOKEN` on
    /// `weibo.com`), or nil when absent/expired.
    func cookieValue(_ name: String, host: String) -> String? {
        lock.withLock {
            managedCookiesLocked().first {
                $0.name == name && !$0.wb_isExpired
                    && ($0.domain.hasSuffix(host) || host.hasSuffix($0.domain))
            }?.value
        }
    }

    /// Unexpired managed-domain cookies that match `url`.
    func cookies(for url: URL) -> [HTTPCookie] {
        lock.withLock {
            (storage.cookies(for: url) ?? []).filter { Self.isManaged($0) && !$0.wb_isExpired }
        }
    }

    /// Roll a batch of cookies into storage and persist the managed ones.
    func set(_ cookies: [HTTPCookie]) {
        guard !cookies.isEmpty else { return }
        lock.withLock {
            for cookie in cookies {
                storage.setCookie(cookie)
            }
            persistLocked()
        }
    }

    /// Single-cookie convenience (image pipeline feeds Set-Cookie one at a time).
    func set(_ cookie: HTTPCookie) {
        set([cookie])
    }

    /// True while a non-expired `SUB` cookie exists — the login marker.
    var isLoggedIn: Bool {
        lock.withLock {
            managedCookiesLocked().contains { $0.name == "SUB" && !$0.wb_isExpired }
        }
    }

    /// 会话票据名——登录态就靠这几个，镜像时只搬它们。
    private static let sessionCookieNames: Set<String> = [
        "SUB", "SUBP", "XSRF-TOKEN", "_T_WM", "SSOLoginState",
        "MLOGIN", "SCF", "ALF", "WBPSESS", "WEIBOCN_WM",
    ]

    /// 把 weibo.com / passport / sina 域上的会话票据镜像一份到
    /// `.weibo.cn`：接口全打 m.weibo.cn，票据只挂在 .weibo.com、
    /// passport.weibo.cn 或 login.sina.com.cn 时 Cookie 头根本不带出去，
    /// 第一调就被 432 踢回。COBO/WeiboX 同款做法；同域同名的票照样
    /// 覆盖，保证罐里是最新的。返回镜像了的「名@原域」清单，诊断用。
    ///
    /// 注意这里扫的是 storage 全量、不过 managed 滤——SUB 挂哪个域
    /// 都得捞出来，否则整罐没 SUB 就是这次修的那种死循环。
    @discardableResult
    func mirrorSessionCookies() -> [String] {
        lock.withLock {
            let all = (storage.cookies ?? []).filter { !$0.wb_isExpired }
            var mirrored: [String] = []
            // weibo.cn 域上已有的原生票（登录后让 WebView 自己去
            // m.weibo.cn 走一圈 SSO 铸出来的）不许被克隆覆盖。
            let nativeNames = Set(
                all.filter {
                    let d = $0.domain.lowercased()
                    return d == ".weibo.cn" || d == "weibo.cn"
                }.map(\.name))
            for cookie in all where Self.sessionCookieNames.contains(cookie.name) {
                // XSRF-TOKEN 永远不镜像：它由 m.weibo.cn 的接口响应轮换签发，
                // 跨域克隆出去那份永不更新、只会跟着请求发成重复陈票，
                // 服务器读到错的那份就把会话当死的（探针矩阵验证的悬案之一）。
                guard cookie.name != "XSRF-TOKEN" else { continue }
                let dom = cookie.domain.lowercased()
                guard dom != ".weibo.cn", dom != "weibo.cn",
                      !nativeNames.contains(cookie.name),
                      let props = cookie.properties else { continue }
                var p = props
                p[.domain] = ".weibo.cn"
                p[.path] = "/"
                // 会话票（无 expires）克隆保持会话票，不给它捏造一年寿命。
                // 上一版强行 +365 天：过期克隆跨启动靠 UserDefaults 复活、
                // 被「不盖原生」保护当成原生票供着、挡住新票的镜像——
                // 真机诊断实证这就是「登完瞬间过期」的暗影病源。
                guard let clone = HTTPCookie(properties: p) else { continue }
                storage.setCookie(clone)
                mirrored.append("\(cookie.name)@\(dom)")
            }
            if !mirrored.isEmpty { persistLocked() }
            return mirrored
        }
    }

    /// 一行诊断：发给 `url` 的 Cookie 头里有哪些名（不记值）。
    /// 纯诊断——任何清票逻辑都不许按这份名单删票（曾经那么做，
    /// 跨域陪葬把活票杀穿）。
    func sentCookieNames(for url: URL) -> String {
        let names = cookies(for: url).map(\.name).sorted()
        return names.isEmpty ? "∅" : names.joined(separator: ",")
    }

    /// 一行诊断：罐里当前各域都有哪些会话票（不记值）。
    var sessionCookieDomains: String {
        lock.withLock {
            managedCookiesLocked()
                .filter { Self.sessionCookieNames.contains($0.name) && !$0.wb_isExpired }
                .map { "\($0.name)@\($0.domain)#\(SessionDiagnostics.fingerprint(of: $0.value))" }
                .sorted()
                .joined(separator: " ")
        }
    }

    /// Wipe all managed cookies and the persisted copy (logout).
    func clearAll() {
        lock.withLock {
            for cookie in managedCookiesLocked() {
                storage.deleteCookie(cookie)
            }
            defaults.removeObject(forKey: defaultsKey)
        }
    }

    /// 只清会话票据（SUB/SUBP/XSRF 那套），别的不动，持久化同步落。
    /// 登录页打开前连根清用：镜像克隆自己给自己设了一年寿命，跨启动
    /// 靠 UserDefaults 复活——真机诊断实证：上次会话的克隆 SUB@.weibo.cn
    /// 留在罐里，mirror 的「不盖原生」保护把它当原生票供着，新票的
    /// 镜像被挡住，发出去的永远是这张失效克隆，ok=-100 秒拒。
    /// 不连根清，「原生」与「克隆」在收割时刻无法区分。
    func clearSessionTickets() {
        lock.withLock {
            var removed: [String] = []
            for cookie in managedCookiesLocked()
            where Self.sessionCookieNames.contains(cookie.name) {
                storage.deleteCookie(cookie)
                removed.append("\(cookie.name)@\(cookie.domain)")
            }
            persistLocked()
            if !removed.isEmpty {
                SessionDiagnostics.shared.log("purge", "罐内清票 [\(removed.sorted().joined(separator: " "))]")
            }
        }
    }

    /// 清掉 .weibo.cn 域上的 SUB/SUBP——热身判官宣了死刑的访客票/无效票。
    /// 不掐掉，它们会被镜像保护当原生供着，把真票的镜像挡在门外
    /// （三轮真机诊断里 SUB/SUBP 从未被搬，发出去的就是这种死票）。
    ///
    /// 覆盖三处仓：jar（生产上 jar 的 storage 就是 .shared，但测试可能
    /// 注入独立 storage，两边都按名掐一遍——同一对象时第二次扫描自然
    /// 为空，无害）、HTTPCookieStorage.shared、以及调用方负责的
    /// WKHTTPCookieStore（LoginView.succeed 里已删——那里的异步反向
    /// 同步可能把票又写回共享仓，所以 succeed 在删除落定后还会再调
    /// 一次本方法收尾）。
    func cullWeiboCnTickets() {
        lock.withLock {
            var removed: [String] = []
            for cookie in managedCookiesLocked()
            where (cookie.name == "SUB" || cookie.name == "SUBP")
                && cookie.domain.lowercased().hasSuffix("weibo.cn") {
                storage.deleteCookie(cookie)
                removed.append("\(cookie.name)@\(cookie.domain)")
            }
            // 共享仓是独立实体时也掐：WebView 落票先进共享仓，漏掐就会
            // 被下一次收割快照重新灌回 jar，死票复活（真机实证）。
            if storage !== HTTPCookieStorage.shared {
                for cookie in HTTPCookieStorage.shared.cookies ?? []
                where (cookie.name == "SUB" || cookie.name == "SUBP")
                    && cookie.domain.lowercased().hasSuffix("weibo.cn") {
                    HTTPCookieStorage.shared.deleteCookie(cookie)
                    removed.append("\(cookie.name)@\(cookie.domain)(shared)")
                }
            }
            persistLocked()
            if !removed.isEmpty {
                SessionDiagnostics.shared.log("cull", "掐死 .weibo.cn 死票 [\(removed.sorted().joined(separator: " "))]")
            }
        }
    }

    /// 罐内指定域上是否存在某个未过期票据（热身验票用）。
    nonisolated func hasTicket(_ name: String, onDomainSuffix suffix: String) -> Bool {
        lock.withLock {
            (storage.cookies ?? []).contains {
                $0.name == name && !$0.wb_isExpired
                    && $0.domain.lowercased().hasSuffix(suffix)
            }
        }
    }

    /// 顺手清 WKWebView 默认 store 里的微博域票——登录页在共享
    /// HTTPCookieStorage 之外还另存一份，留着会被下次收割/轮询
    /// 当成残留登录态。登出时和 clearAll 一起调。
    func purgeWebKitCookies() {
        let store = WKWebsiteDataStore.default().httpCookieStore
        store.getAllCookies { cookies in
            for cookie in cookies where Self.isManaged(cookie) {
                store.delete(cookie)
            }
        }
    }

    // MARK: - Response capture

    /// Feed a response's `allHeaderFields` here so `Set-Cookie` rolls into
    /// the jar even when URLSession's own cookie handling is off.
    func captureSetCookieHeaders(_ headers: [String: String], for url: URL) {
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
        set(parsed)
    }

    /// Roll a `WKWebView`'s cookie store into this jar — called after the
    /// passport.weibo.cn login flow produces `SUB`.
    func harvest(from webStore: WKHTTPCookieStore) async {
        let cookies = await webStore.allCookies()
        set(cookies)
    }

    // MARK: - Snapshot / restore

    /// Serializable copy of every managed cookie (diagnostics, tests,
    /// migrating WebView state in by hand).
    func snapshot() -> [[String: Any]] {
        lock.withLock {
            managedCookiesLocked().compactMap(Self.serialize(_:))
        }
    }

    /// Replace-free merge: every record becomes a cookie again and persists.
    func restore(_ records: [[String: Any]]) {
        set(records.compactMap(Self.deserialize(_:)))
    }

    // MARK: - Persistence

    private func restoreFromDefaults() {
        guard let records = defaults.array(forKey: defaultsKey) as? [[String: Any]] else { return }
        let cookies = records.compactMap(Self.deserialize(_:)).filter { !$0.wb_isExpired }
        lock.withLock {
            for cookie in cookies {
                storage.setCookie(cookie)
            }
        }
    }

    /// Call only while holding `lock`.
    private func persistLocked() {
        defaults.set(managedCookiesLocked().compactMap(Self.serialize(_:)), forKey: defaultsKey)
    }

    /// Call only while holding `lock`.
    private func managedCookiesLocked() -> [HTTPCookie] {
        (storage.cookies ?? []).filter(Self.isManaged(_:))
    }

    private static func isManaged(_ cookie: HTTPCookie) -> Bool {
        var domain = cookie.domain.lowercased()
        while domain.hasPrefix(".") { domain.removeFirst() }
        return managedDomains.contains { domain == $0 || domain.hasSuffix(".\($0)") }
    }

    /// `HTTPCookie.properties` → plist-safe dictionary (keys rawValue'd,
    /// `URL` values flattened to strings) for `UserDefaults`.
    private static func serialize(_ cookie: HTTPCookie) -> [String: Any]? {
        guard let properties = cookie.properties else { return nil }
        var out: [String: Any] = [:]
        for (key, value) in properties {
            switch value {
            case let v as String: out[key.rawValue] = v
            case let v as URL: out[key.rawValue] = v.absoluteString
            case let v as Date: out[key.rawValue] = v
            case let v as NSNumber: out[key.rawValue] = v
            case let v as [String]: out[key.rawValue] = v
            default: break // anything non-plist is dropped rather than failing the write
            }
        }
        return out.isEmpty ? nil : out
    }

    private static func deserialize(_ record: [String: Any]) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [:]
        for (key, value) in record {
            properties[HTTPCookiePropertyKey(key)] = value
        }
        return HTTPCookie(properties: properties)
    }
}

private extension HTTPCookie {
    /// Session cookies (no expiry) count as live.
    var wb_isExpired: Bool {
        expiresDate.map { $0 <= Date() } ?? false
    }
}
