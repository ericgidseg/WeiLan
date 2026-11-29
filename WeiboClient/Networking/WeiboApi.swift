import Combine
import Foundation
import OSLog

/// m.weibo.cn JSON client (api-notes.md §3 is the contract).
///
/// - Cookie auth comes from `CookieStore`; `URLSession` also shares
///   `HTTPCookieStorage.shared` so `httpShouldSetCookies` keeps rolling, and
///   every response's `Set-Cookie` is additionally fed back into the store.
/// - Redirects are NOT followed: a 302 onto passport/visitor URLs means the
///   login state is gone → `.needsLogin`.
/// - Pace: ≥300 ms between request starts, serialized on this @MainActor.
/// - `st` (XSRF token) is fetched via `config()` and cached ~8 minutes for
///   future write calls; `post()` auto-refreshes once on `errno=100006`.
@MainActor
final class WeiboApi: ObservableObject {

    static let shared = WeiboApi()

    static let baseURL = URL(string: "https://m.weibo.cn")!
    static let desktopBaseURL = URL(string: "https://weibo.com")!
    static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
    /// weibo.com `/ajax/*` 拒绝移动 referer —— 签名成桌面浏览器（COBO 同款）。
    static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    /// Raw `mblog` subtrees from the last `friendsTimeline` page —
    /// `CacheStore` persists these verbatim so cached posts re-parse
    /// through the same `WeiboPost(json:)` path as live fetches.
    private(set) var lastTimelineMblogs: [JSONValue] = []

    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "WeiboApi")

    let cookieStore: CookieStore
    private let session: URLSession
    private var lastRequestAt: ContinuousClock.Instant?
    private var cachedST: (token: String, fetchedAt: Date)?
    /// 赞接口风控：errno 20016 → 全局 ≥1.5s 节奏 + 同 id 2s 冷却（COBO 实测）。
    private var lastLikeAt: ContinuousClock.Instant?
    private var likeBusy: [String: ContinuousClock.Instant] = [:]
    /// 探针无仓会话：不自动带/收任何 cookie，Cookie 头全手工——
    /// 否则共享仓会把排掉的克隆票又塞回去，实验就脏了。
    private let probeSession: URLSession

    init(cookieStore: CookieStore = .shared) {
        self.cookieStore = cookieStore
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["Accept": "application/json"]
        // API 直读永远不许吃 HTTP 缓存：2026-11 真机「推荐页下拉刷新永远旧」
        // 的最大嫌疑就是 URLCache/WebKit 缓存把首屏响应接住不放——微博容器
        // 端点的缓存头没有 no-cache 保证，命中一次就一直旧。禁仓 + 每发
        // 忽略本地缓存双保险（WebKit 桥车道在 kickoffScript 里另行 no-store）。
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(
            configuration: config,
            delegate: RedirectGate.shared,
            delegateQueue: nil
        )
        let probeConfig = URLSessionConfiguration.ephemeral
        probeConfig.httpCookieStorage = nil
        probeConfig.httpShouldSetCookies = false
        probeConfig.timeoutIntervalForRequest = 20
        probeConfig.httpAdditionalHeaders = ["Accept": "application/json"]
        probeSession = URLSession(
            configuration: probeConfig,
            delegate: RedirectGate.shared,
            delegateQueue: nil
        )
    }

    // MARK: - 探针矩阵的采纳态（跨启动持久）

    private static let adoptedUAKey = "weibo.adoptedUserAgent"
    private static let adoptedDropCloneKey = "weibo.adoptedDropCloneXSRF"
    /// 网页栈直发采纳键：探针第三车道实证 URLSession 传输层是死路后
    /// 置位，此后 GET 全走 WebBridge（真 WebKit 栈，同 Safari）。
    static let adoptedWebBridgeKey = "weibo.adoptedWebBridge"

    /// 登录时从 WebView 抓到的真实 UA。
    static var liveUserAgent: String? {
        UserDefaults.standard.string(forKey: "weibo.liveUserAgent")
    }
    /// 探针验证过的 UA（若活车道用了真机 UA）。静态值为兜底。
    static var effectiveUserAgent: String {
        UserDefaults.standard.string(forKey: adoptedUAKey) ?? userAgent
    }
    /// 探针验证过要不要排掉 XSRF-TOKEN 的镜像克隆份。
    static var dropsCloneXSRF: Bool {
        UserDefaults.standard.bool(forKey: adoptedDropCloneKey)
    }
    /// 探针第三车道验证过：GET 改道网页栈（WebBridge）。POST 暂留
    /// URLSession（写侧量小，桥车道先只解决读侧）。
    static var adoptedWebBridge: Bool {
        UserDefaults.standard.bool(forKey: adoptedWebBridgeKey)
    }

    // MARK: - Paging result

    struct Page<Payload: Sendable>: Sendable {
        let payload: Payload
        let nextCursor: String?
    }

    // MARK: - Public endpoints

    /// 关注时间线。`m.weibo.cn/feed/friends` returns `statuses` (direct post
    /// objects) + `next_cursor`/`next_cursor_str`; container-shaped responses
    /// (`cards`/`card_group` with `mblog` wrappers) are also handled by
    /// `data.mblogObjects`.
    func friendsTimeline(cursor: String? = nil, count: Int = 20) async throws
        -> Page<[WeiboPost]> {
        var query: [String: String?] = [
            "version": "v4",
            "count": String(count),
        ]
        if let cursor, !cursor.isEmpty {
            query["max_id"] = cursor
        }
        let data = try await get("/feed/friends", query: query)

        let (mblogs, posts) = await Task.detached(priority: .userInitiated) {
            let objects = data.mblogObjects
            var seen = Set<String>()
            var parsed: [WeiboPost] = []
            parsed.reserveCapacity(objects.count)
            for mblog in objects {
                guard let post = WeiboPost(json: mblog), !seen.contains(post.id) else { continue }
                seen.insert(post.id)
                parsed.append(post)
            }
            return (objects, parsed)
        }.value
        lastTimelineMblogs = mblogs
        // 成功也要留痕——诊断盲区实证：空成功和压根没发出去在事件链里
        // 无法区分。一行：拉了多少条、顶层有哪些键，真机日志一锤定音。
        // 空页是重点嫌疑对象——贴原文头 300 字符看服务器到底回了什么。
        if posts.isEmpty {
            let statusesCount = data["statuses"]?.array?.count ?? -1
            SessionDiagnostics.shared.log("feed", "空包 raw=\(lastTimelineMblogs.count) statuses=\(statusesCount) 原文头 \(data.rawPreview(300))")
        } else {
            SessionDiagnostics.shared.log("feed", "ok mblog=\(posts.count) keys=[\(data.topLevelKeys)]\(cursor == nil ? "" : " cursor")")
        }
        if posts.isEmpty {
            // Empty is either a real end-of-feed or a shape change. Only the
            // fully-alien response is an error; a feed-shaped empty page ends.
            let looksLikeFeed = data.array != nil || data.object?.keys.contains(where: {
                ["cards", "card_group", "next_cursor", "cardlistInfo", "statuses"].contains($0)
            }) == true
            if looksLikeFeed {
                logger.info("friendsTimeline: empty page; keys: \(data.topLevelKeys)")
                // spec v1.6：空页成功（信封 ok 但 cards 里没有 mblog）= 软风控
                // 假死，视同接口错。首屏（cursor 为 nil）走这条路是致命的——
                // refresh 会拿它整体替换缓存，把用户钉死在空白页。翻页
                // （有 cursor）的空页仍是正常「到底」，不算病。
                if cursor == nil {
                    SessionDiagnostics.shared.log("feed", "空页假死 keys=[\(data.topLevelKeys)] —— 软风控/形状漂移，视同接口错")
                    throw WeiboError.shape("空页成功")
                }
                return Page(payload: [], nextCursor: nil)
            }
            logger.error("friendsTimeline: no mblog found; top-level keys: \(data.topLevelKeys)")
            SessionDiagnostics.shared.log("feed", "无 mblog keys=[\(data.topLevelKeys)]")
            throw WeiboError.shape("feed/friends 返回了没有微博的结构")
        }
        // Cursor lives on data.next_cursor / cardlistInfo.next_cursor. nil = end.
        return Page(payload: posts, nextCursor: data.firstNextCursor())
    }

    /// 单条详情。`statuses/show`（无 /api 前缀）first——这是 H5 详情页自己
    /// 渲染用的完整形态：pics 全量数组 + page_info 视频流 + 嵌套 retweeted_status
    /// 同形态递归。`/api/statuses/show` 变体只有 pic_ids/pic_types，pics 数组
    /// 整段缺席——真机「列表有图、进详情丢图」的病灶就是它（5368909521750337
    /// 实测对比，2026-11-26）；兜底的 parsePics pic_ids 合成解析留作防线。
    /// on failure (deleted/denied/404) the container endpoint is the same
    /// tree the H5 detail page renders.
    func postDetail(id: String) async throws -> WeiboPost {
        do {
            let data = try await get("/statuses/show", query: ["id": id])
            if let post = WeiboPost(json: data) {
                return post
            }
            throw WeiboError.shape("statuses/show 返回了没有微博的结构")
        } catch let error as WeiboError {
            guard error.allowsContainerFallback else { throw error }
        }

        // REVIEW: containerid=230564{id} is the documented detail container,
        // but the mobile site has moved between schemes before; verify on
        // device when wiring the detail screen.
        let data = try await get("/api/container/getIndex", query: [
            "containerid": "230564\(id)",
        ])
        if let post = data.mblogObjects.lazy.compactMap({ WeiboPost(json: $0) }).first {
            return post
        }
        logger.error("postDetail: container fallback empty; keys: \(data.topLevelKeys)")
        throw WeiboError.shape("这条微博已经不在了")
    }

    /// 评论。`hot` → hotflow（登录态，max_id 游标无限翻页）；匿名/兜底 →
    /// `comments/show`（page 参数）。Returns comments + next max_id.
    ///
    /// 时序流实证（v1.8 排障，三条真实微博盲测）：无 `/api` 前缀的
    /// `/comments/show` 服务端恒回 `{"ok":0,"errno":404,"msg":"链接无效"}`，
    /// `/api/comments/show` 才是活端点（按发布时间倒序，最新在前）。
    func comments(id: String, maxId: String? = nil, page: Int = 1, hot: Bool = true) async throws
        -> Page<[WeiboComment]> {
        var query: [String: String?]
        let path: String
        if hot {
            query = ["id": id, "mid": id, "max_id_type": "0"]
            if let maxId { query["max_id"] = maxId }
            path = "/api/comments/hotflow"
        } else {
            query = ["id": id, "page": String(page)]
            if let maxId { query["max_id"] = maxId }
            path = "/api/comments/show"
        }
        let envelope: JSONValue
        do {
            envelope = try await performEnvelope(
                try makeRequest(path: path, query: query, method: "GET"))
        } catch let error as WeiboError {
            if Self.isEmptyCommentsError(error) {
                // 「暂无数据」是零评论的合法终态（hotflow errno 100011，
                // 时序流裸 ok:0），不是失败——映射为空页，UI 落「还没有评论」。
                return Page(payload: [], nextCursor: nil)
            }
            throw error
        }
        return Self.parseComments(envelope: envelope, page: page, hot: hot)
    }

    /// 「暂无数据」判定：errno 100011（hotflow，errno 是字符串数字）
    /// 或 msg 直书暂无数据（时序流零评论裸 ok:0 无 errno）。仅限评论端点
    /// 使用——别的接口同文案不代表空列表语义。
    nonisolated static func isEmptyCommentsError(_ error: WeiboError) -> Bool {
        guard case .api(let errno, let message) = error else { return false }
        return errno == 100011 || message.contains("暂无数据")
    }

    /// 解析评论回包（纯函数，便于单测覆盖）。入参是**完整信封**——
    /// `/api/comments/hotflow` 实测 `data` 直接是评论数组，游标 `max_id`
    /// 在信封顶层；走 `get()` 脱壳后顶层键全丢，游标永远取不到（热门
    /// 翻页失灵的病根）。
    ///
    /// - 列表兼容两种形状：`data` 是数组（/api/hotflow）或 `data.data`
    ///   是数组（无 /api 旧链路与 /api/comments/show）。
    /// - hot 游标取 `data.max_id` → 信封 `max_id`，空串/"0" 视为无下一页。
    /// - 时序流翻页按服务端总页数 `max`：`page < max` 时 nextCursor 是
    ///   下一页页码字符串，否则 nil——越页实测会被服务端 ok:-100 踢出，
    ///   必须在 max 处收尾，不许盲翻。
    nonisolated static func parseComments(
        envelope: JSONValue,
        page: Int,
        hot: Bool
    ) -> Page<[WeiboComment]> {
        let data = envelope["data"] ?? envelope
        let list = data["data"]?.array ?? data.array ?? []
        let comments = list.compactMap(WeiboComment.init(json:))
        if hot {
            let rawCursor = data["max_id"]?.stringValue ?? envelope["max_id"]?.stringValue
            let cursor = (rawCursor?.isEmpty == false && rawCursor != "0") ? rawCursor : nil
            return Page(payload: comments, nextCursor: cursor)
        }
        let maxPages = data["max"]?.intValue ?? envelope["max"]?.intValue ?? 0
        let next = page < maxPages ? String(page + 1) : nil
        return Page(payload: comments, nextCursor: next)
    }

    /// 某个人的微博列表。
    func userTimeline(uid: String, page: Int = 1) async throws -> Page<[WeiboPost]> {
        let data = try await get("/api/container/getIndex", query: [
            "type": "uid",
            "value": uid,
            "containerid": "107603\(uid)",
            "page": String(page),
        ])
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:))
        return Page(payload: posts, nextCursor: data.firstNextCursor())
    }

    /// `GET /api/config` → `data.st`, the XSRF token writes need. Cached
    /// ~8 min (token lives ~10); `force` is used by the 100006 retry path.
    @discardableResult
    func config(force: Bool = false) async throws -> String {
        if !force, let cached = cachedST,
           Date().timeIntervalSince(cached.fetchedAt) < 8 * 60 {
            return cached.token
        }
        let data = try await get("/api/config")
        guard let st = data["st"]?.stringValue, !st.isEmpty else {
            throw WeiboError.shape("config 没带 st")
        }
        cachedST = (st, Date())
        return st
    }

    /// Generic container escape hatch (hot feed, profile card, supertopic…):
    /// `GET /api/container/getIndex?containerid=…&page=…`. Returns the raw
    /// `data` subtree so future screens can walk whatever lands.
    func getIndex(containerid: String, page: Int = 1,
                  extraQuery: [String: String] = [:]) async throws -> JSONValue {
        var query: [String: String?] = [
            "containerid": containerid,
            "page": String(page),
        ]
        for (k, v) in extraQuery { query[k] = v }
        return try await get("/api/container/getIndex", query: query)
    }

    // MARK: - uid 打捞（v1.7）

    /// 找回当前登录用户的 uid。两路，哪路通吃哪路：
    /// 1. `GET /api/config` 全树扫 uid 系键（st 以外的字段形状没文档，宽容捞）；
    /// 2. 兜底：`GET weibo.com` 桌面首页 HTML 里的 `$CONFIG['uid']='…'`（桌面
    ///    首屏服务端渲染必带登录用户配置）。
    /// 全程只记键名和命中与否进诊断，uid 值本身不进日志（票据外泄面再小也是面）。
    /// 找不到返回 nil（调用方静默，下个时机再试）。
    func fetchUID() async throws -> String? {
        let uidKeys = ["uid", "user_id", "userId", "loginuid"]
        // 路径 1：config 全树扫。注意 st 是敏感值——扫的是键不是值，不落诊断。
        do {
            let data = try await get("/api/config")
            if let hit = data.firstString(forKeys: uidKeys) {
                SessionDiagnostics.shared.log("uid", "config 命中")
                return hit
            }
            SessionDiagnostics.shared.log("uid", "config 无 uid keys=[\(data.topLevelKeys)]")
        } catch {
            SessionDiagnostics.shared.log("uid", "config 打捞失败（\(error.localizedDescription)）")
        }
        // 路径 2：桌面首页 HTML 的 $CONFIG。桌面 ajax 之外的裸 HTML 请求
        // 不走 envelope——手写一发，cookie/UA 口径同 desktopGet。
        do {
            let request = try makeDesktopRequest(path: "/", method: "GET")
            let (bytes, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let html = String(data: bytes, encoding: .utf8) else {
                SessionDiagnostics.shared.log("uid", "桌面首页非 2xx 或不可解码")
                return nil
            }
            // $CONFIG['uid']='123456' / "uid":123456 / uid=123456 三种写法都收。
            for pattern in [
                #"\$CONFIG\[['"]uid['"]\]\s*=\s*['"](\d+)['"]"#,
                #"["']uid["']\s*:\s*['"]?(\d{5,12})['"]?"#,
            ] {
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                   let range = Range(match.range(at: 1), in: html) {
                    SessionDiagnostics.shared.log("uid", "桌面首页 CONFIG 命中")
                    return String(html[range])
                }
            }
            SessionDiagnostics.shared.log("uid", "桌面首页无 uid 痕迹 len=\(html.count)")
        } catch {
            SessionDiagnostics.shared.log("uid", "桌面首页打捞失败（\(error.localizedDescription)）")
        }
        return nil
    }

    // MARK: - 推荐流（v1.8 首页「推荐」栏，沿用 containerid=102803）

    /// 构造推荐流查询参数：只传 `containerid=102803`、`openApp=0` 与可选
    /// 游标 `since_id`，不附带多余的固定 `page=1` 参数。
    nonisolated static func hotTimelineQuery(sinceId: String?) -> [String: String?] {
        var query: [String: String?] = [
            "containerid": "102803",
            "openApp": "0",
        ]
        if let sinceId, !sinceId.isEmpty {
            query["since_id"] = sinceId
        }
        return query
    }

    /// 解析推荐流 `data` 子树（纯函数，便于单测覆盖）。
    ///
    /// - 兼容 `cards` / `card_group` / `statuses` 与裸数组形态；
    /// - 首屏空成功视为软风控假死（抛 `.shape`），翻页空成功视作到底；
    /// - 游标依次取 `cardlistInfo.since_id`、`data.since_id` 与 `firstNextCursor()`，
    ///   空串或 `"0"` 均表示没有下一页。
    nonisolated static func parseHotTimeline(
        data: JSONValue,
        isFirstPage: Bool
    ) throws -> Page<[WeiboPost]> {
        var seen = Set<String>()
        var posts: [WeiboPost] = []
        for mblog in data.mblogObjects {
            guard let post = WeiboPost(json: mblog), !seen.contains(post.id) else { continue }
            seen.insert(post.id)
            posts.append(post)
        }
        if posts.isEmpty {
            let looksLikeFeed = data.array != nil || data.object?.keys.contains(where: {
                ["cards", "card_group", "cardlistInfo", "statuses"].contains($0)
            }) == true
            if looksLikeFeed {
                if isFirstPage {
                    throw WeiboError.shape("空页成功")
                }
                return Page(payload: [], nextCursor: nil)
            }
            throw WeiboError.shape("热门流返回了没有微博的结构")
        }
        let cardSince = data["cardlistInfo"]?["since_id"]?.stringValue
        let topSince = data["since_id"]?.stringValue
        let next: String?
        if let cardSince, !cardSince.isEmpty, cardSince != "0" {
            next = cardSince
        } else if let topSince, !topSince.isEmpty, topSince != "0" {
            next = topSince
        } else {
            next = data.firstNextCursor()
        }
        return Page(payload: posts, nextCursor: next)
    }

    /// 推荐微博流：`containerid=102803`（登录态按账号出个性化推荐，匿名 -100
    /// 直踢 passport，实测）。翻页仅用 `since_id`（不透明游标原样回传，不带
    /// `page=1`）。空页防抹规则同 friendsTimeline：首屏空成功 = 软风控假死，
    /// 视同接口错——推荐栏不许拿它清掉用户正在看的内容。
    func hotTimeline(sinceId: String? = nil) async throws -> Page<[WeiboPost]> {
        let isFirstPage = sinceId == nil || sinceId?.isEmpty == true
        let data = try await get(
            "/api/container/getIndex",
            query: Self.hotTimelineQuery(sinceId: sinceId)
        )
        do {
            let page = try Self.parseHotTimeline(data: data, isFirstPage: isFirstPage)
            if page.payload.isEmpty {
                SessionDiagnostics.shared.log("hot", "空包原文头 \(data.rawPreview(300))")
            } else {
                SessionDiagnostics.shared.log("hot", "ok mblog=\(page.payload.count) keys=[\(data.topLevelKeys)]\(isFirstPage ? "" : " cursor")")
            }
            return page
        } catch let error as WeiboError {
            SessionDiagnostics.shared.log("hot", "空包/异常 \(error.errorDescription ?? "?") keys=[\(data.topLevelKeys)] 原文头 \(data.rawPreview(300))")
            throw error
        }
    }

    /// 展开全文。`GET /statuses/extend?id=` → data.longTextContent (HTML).
    func longText(id: String) async throws -> String? {
        let data = try await get("/statuses/extend", query: ["id": id])
        return data["longTextContent"]?.stringValue ?? data["longtext"]?["longTextContent"]?.stringValue
    }

    // MARK: - 读侧第二屏（搜索/榜单/关系/转发链）

    /// 搜索「微博」段：`containerid=100103type=1&q=`，翻页 `page=`。
    func searchPosts(query: String, page: Int = 1) async throws -> Page<[WeiboPost]> {
        let q = query.addingFormEncoding()
        let data = try await getIndex(
            containerid: "100103type=1&q=\(q)",
            page: max(page, 1)
        )
        var seen = Set<String>()
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:)).filter {
            seen.insert($0.id).inserted
        }
        // 搜索到底标志：空页；cursor 不可靠时仍以空页为准。
        return Page(payload: posts, nextCursor: posts.isEmpty ? nil : String(page + 1))
    }

    /// 搜索「用户」段：`100103type=3`；用户挂在 cards[].card_group[].user。
    func searchUsers(query: String, page: Int = 1) async throws -> Page<[WeiboUser]> {
        let q = query.addingFormEncoding()
        let data = try await getIndex(
            containerid: "100103type=3&q=\(q)&t=0",
            page: max(page, 1)
        )
        var users: [WeiboUser] = []
        var seen = Set<String>()
        for card in data["cards"]?.array ?? [] {
            collectSearchUsers(card, into: &users, seen: &seen)
            for item in card["card_group"]?.array ?? [] {
                collectSearchUsers(item, into: &users, seen: &seen)
            }
        }
        return Page(payload: users, nextCursor: users.isEmpty ? nil : String(page + 1))
    }

    /// 搜索建议词：`GET /api/search/suggest?keyword=` → data.suggestion[].suggestion。
    /// COBO 实测：这接口会无缘无故回 ok:0，重试一两次就出。
    func searchSuggest(query: String) async throws -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        var lastError: Error = WeiboError.shape("suggest 空")
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(150)) }
            do {
                let data = try await get("/api/search/suggest", query: ["keyword": trimmed])
                let words = (data["suggestion"]?.array ?? [])
                    .compactMap { $0["suggestion"]?.stringValue }
                    .filter { !$0.isEmpty }
                var seen = Set<String>()
                return words.filter { seen.insert($0).inserted }
            } catch let error as WeiboError {
                lastError = error
                if error == .needsLogin { throw error }
                continue
            }
        }
        throw lastError
    }

    /// 热搜榜。`containerid=106003type=25&t=3&disable_hot=1&filter_type=`；
    /// `filterType` 实测可用：realtimehot(全) / fun(文娱) / social(社会)
    /// / lifenav(生活) / mineband(个性化)。其他值一律回空。
    func hotBoard(filterType: String = "realtimehot") async throws -> [WeiboHotItem] {
        let data = try await getIndex(
            containerid: "106003type=25&t=3&disable_hot=1&filter_type=\(filterType)"
        )
        // 只取主榜卡（itemid="hotword"，card_group 实测 50 条）。回包里还混着
        // 「实时上升热点」和分类子榜——以前全部平铺进一个列表，名次名不副实、
        // 子榜条目穿插进主榜造成名次混乱。拿不到主榜卡才退回平铺。
        let cards = data["cards"]?.array ?? []
        let mainCard = cards.first { $0["itemid"]?.stringValue == "hotword" } ?? cards.first
        let groups: [JSONValue]
        if let mainCard {
            groups = mainCard["card_group"]?.array ?? []
        } else {
            groups = cards.flatMap { $0["card_group"]?.array ?? [] }
        }
        var items: [WeiboHotItem] = []
        var diagnose: [String] = []
        for (index, entry) in groups.enumerated() {
            if entry["itemid"]?.stringValue?.contains("is_ad_pos") == true { continue }
            if let item = WeiboHotItem(json: entry, rank: items.count + 1) {
                items.append(item)
            }
            // 榜前几条取证：yahaha 真机上前两行隐形（名次却从 3 起），
            // 游客数据和真机形状对不上，记形状指纹助诊断（不含词条全文）。
            if index < 4 {
                let keys = (entry.object?.keys.sorted() ?? []).joined(separator: ",")
                let descLen = entry["desc"]?.stringValue?.count ?? -1
                let subLen = entry["title_sub"]?.stringValue?.count ?? -1
                diagnose.append("e\(index):desc=\(descLen)/sub=\(subLen)[\(keys)]")
            }
        }
        if !diagnose.isEmpty {
            SessionDiagnostics.shared.log("hotBoard", "头条目指纹: \(diagnose.joined(separator: " | "))")
        }
        return items
    }

    /// 用户资料。`type=uid&value=` 的 `data.userInfo` 一份就够——同一个
    /// getIndex 回包；解析不到再试 `containerid=100505{uid}`。
    func userProfile(uid: String) async throws -> WeiboUser {
        let index = try await get("/api/container/getIndex", query: [
            "type": "uid", "value": uid,
        ])
        if let user = WeiboUser(json: index["userInfo"]) { return user }
        let alt = try await getIndex(containerid: "100505\(uid)")
        if let user = WeiboUser(json: alt["userInfo"]) { return user }
        throw WeiboError.shape("主页资料没解析出来")
    }

    /// 关注/粉丝列表（屏 11）。
    ///
    /// 自己的列表容器不一样（别人的容器对自己账号不完整）：
    /// 关注 231093_-_selffollowed；粉丝 231016_-_selffans。
    /// 别人的：关注 231051_-_followers_-_{uid}（按 page 翻），
    ///       粉丝 231051_-_fans_-_{uid}（按已拉条数偏移 since_id 翻）。
    /// 翻页游标：关注=页码字符串；粉丝=已拉条数。只认 `card_type=11` 且无
    /// `card_style` 的列表卡，推荐卡的 `users` 不混入。
    enum RelationKind: String, Sendable {
        case following, followers
    }

    func relations(uid: String, kind: RelationKind, cursor: String? = nil) async throws
        -> Page<[WeiboUser]> {
        let own = uid == SessionStore.shared.uid
        let containerid: String
        var query: [String: String?] = [:]
        switch kind {
        case .following:
            containerid = own ? "231093_-_selffollowed" : "231051_-_followers_-_\(uid)"
            let page = max((cursor.flatMap(Int.init) ?? 1), 1)
            query["page"] = String(page)
        case .followers:
            containerid = own ? "231016_-_selffans" : "231051_-_fans_-_\(uid)"
            query["since_id"] = cursor ?? "0"
        }
        query["containerid"] = containerid
        let data = try await get("/api/container/getIndex", query: query)
        var users: [WeiboUser] = []
        var seen = Set<String>()
        for card in data["cards"]?.array ?? [] {
            // 只认 card_type=11 且无 card_style 的列表卡
            if card["card_type"]?.intValue != 11 || card["card_style"] != nil { continue }
            if let u = WeiboUser(json: card["user"]), seen.insert(u.id).inserted { users.append(u) }
            for item in card["card_group"]?.array ?? [] {
                if var user = WeiboUser(json: item["user"]), seen.insert(user.id).inserted {
                    // desc1 才是列表里的简介行；user.description 常缺。
                    if let desc = item["desc1"]?.stringValue, !desc.isEmpty {
                        user = user.withDescription(desc)
                    }
                    users.append(user)
                }
            }
        }
        let nextCursor: String?
        switch kind {
        case .following:
            let page = (cursor.flatMap(Int.init) ?? 1)
            nextCursor = users.isEmpty ? nil : String(page + 1)
        case .followers:
            let pulled = (cursor.flatMap(Int.init) ?? 0) + users.count
            nextCursor = users.isEmpty ? nil : String(pulled)
        }
        return Page(payload: users, nextCursor: nextCursor)
    }

    /// 一条搜索结果卡 → 用户。用户挂在 `user` 或 `users[]` 两处都可能。
    private func collectSearchUsers(_ card: JSONValue, into users: inout [WeiboUser],
                                    seen: inout Set<String>) {
        if let u = WeiboUser(json: card["user"]), seen.insert(u.id).inserted {
            users.append(u)
        }
        for u in card["users"]?.array ?? [] {
            if let user = WeiboUser(json: u), seen.insert(user.id).inserted {
                users.append(user)
            }
        }
    }

    /// 转发链：`GET /api/statuses/repostTimeline?id={mid}&page=N`，
    /// `data.data[]` 每个都是 repost mblog（`retweeted_status` 套原微博）。
    func repostTimeline(id: String, page: Int = 1) async throws -> Page<[WeiboPost]> {
        let data = try await get("/api/statuses/repostTimeline", query: [
            "id": id, "page": String(page),
        ])
        let list = data["data"]?.array ?? data.array ?? []
        let posts = list.compactMap(WeiboPost.init(json:))
        return Page(payload: posts, nextCursor: posts.isEmpty ? nil : String(page + 1))
    }

    /// 点赞列表：`GET /api/attitudes/show?id={id}&page=N`。
    /// 零赞返回「暂无数据」时映射为空页，不当错误处理。
    func attitudes(id: String, page: Int = 1) async throws -> Page<[WeiboAttitude]> {
        let currentPage = max(page, 1)
        let envelope: JSONValue
        do {
            envelope = try await performEnvelope(
                try makeRequest(
                    path: "/api/attitudes/show",
                    query: ["id": id, "page": String(currentPage)],
                    method: "GET"
                )
            )
        } catch let error as WeiboError {
            if Self.isEmptyCommentsError(error) {
                return Page(payload: [], nextCursor: nil)
            }
            throw error
        }
        return Self.parseAttitudes(envelope: envelope, page: currentPage)
    }

    /// 解析点赞列表回包（纯函数，便于单测覆盖）。
    nonisolated static func parseAttitudes(
        envelope: JSONValue,
        page: Int
    ) -> Page<[WeiboAttitude]> {
        let data = envelope["data"] ?? envelope
        let list = data["data"]?.array ?? data.array ?? []
        let items = list.compactMap(WeiboAttitude.init(json:))
        let maxPages = data["max"]?.intValue ?? envelope["max"]?.intValue ?? 0
        let next: String?
        if maxPages > 0 {
            next = page < maxPages ? String(page + 1) : nil
        } else {
            next = items.isEmpty ? nil : String(page + 1)
        }
        return Page(payload: items, nextCursor: next)
    }

    // MARK: - 写侧（st + 风控；§17）

    /// 发博。`POST /api/statuses/update` form: content, visible, pic_ids。
    /// `pic_ids` 是 uploadPic 给的逗号串；`visible` 0=公开 1=仅自己 6=好友圈 10=粉丝。
    func publish(content: String, picIDs: [String] = [], visible: Int = 0) async throws {
        var form = ["content": content, "visible": String(visible)]
        if !picIDs.isEmpty { form["pic_ids"] = picIDs.joined(separator: ",") }
        try await post("/api/statuses/update", form: form)
    }

    /// 上传一张发博图 → `pic_id`。multipart：`pic` 字段 + form `st`。
    /// 之后 `publish(picIDs:)` 逗号拼接；图片本体 `wx1.sinaimg.cn/large/<id>.jpg`。
    @discardableResult
    func uploadPic(data: Data, filename: String = "photo.jpg",
                   mimeType: String = "image/jpeg") async throws -> String {
        let st = try await config()
        let body = try await postMultipart(
            "/api/statuses/uploadPic",
            field: "pic", data: data, filename: filename, mimeType: mimeType,
            form: ["st": st]
        )
        // 响应顶层 pic_id（也有落在 data.pic_id 的形态）。
        if let pid = body["pic_id"]?.stringValue ?? body["data"]?["pic_id"]?.stringValue,
           !pid.isEmpty {
            return pid
        }
        throw WeiboError.shape(body["msg"]?.stringValue ?? "图片上传失败")
    }

    /// 转发：`POST /api/statuses/repost` form: id, mid, content。
    /// 一期不写转发言 → content 传空；带图转发另走 `picId` 逗号串
    /// （字段名真的是 `picId` 不是 `pic_ids`，COBO 实测）。
    func repost(id: String, mid: String? = nil, content: String = "",
                picIDs: [String] = []) async throws {
        var form = [
            "id": id,
            "mid": mid ?? id,
            "content": content,
        ]
        if !picIDs.isEmpty { form["picId"] = picIDs.joined(separator: ",") }
        try await post("/api/statuses/repost", form: form)
    }

    /// 评论：`POST /api/comments/create` form: id, mid, content。
    /// （`comment` 字段会被拒 errno=100013 参数缺失——COBO 实测。）
    @discardableResult
    func commentCreate(id: String, mid: String? = nil, content: String) async throws -> WeiboComment? {
        let data = try await post("/api/comments/create", form: [
            "id": id, "mid": mid ?? id, "content": content,
        ])
        return WeiboComment(json: data["data"] ?? data)
    }

    /// 回复评论：`POST /api/comments/reply` form: id, mid, cid, content。
    /// 返回新建的那条（给线程就地插入，省一次重拉）。
    @discardableResult
    func commentReply(id: String, cid: String, content: String,
                      mid: String? = nil) async throws -> WeiboComment? {
        let data = try await post("/api/comments/reply", form: [
            "id": id, "mid": mid ?? id, "cid": cid, "content": content,
        ])
        return WeiboComment(json: data["data"] ?? data)
    }

    /// 赞/取消赞微博。`POST /api/attitudes/{create,destroy}`。
    /// `attitude=heart`；风控 errno=20016 → ≥1.5s 全局节奏 + 同 id 2s 冷却。
    func like(id: String, on: Bool) async throws {
        // 节奏：全局 ≥1.5s；同 id ≥2s。失败了冷却也记着——风控看的是调用次数。
        if let lastSame = likeBusy[id] {
            let remaining = Duration.milliseconds(2000) - (ContinuousClock.now - lastSame)
            if remaining > .zero {
                try? await Task.sleep(for: remaining)
            }
        }
        if let last = lastLikeAt {
            let elapsed = ContinuousClock.now - last
            if elapsed < .milliseconds(1500) {
                try? await Task.sleep(for: .milliseconds(1500) - elapsed)
            }
        }
        defer {
            lastLikeAt = .now
            likeBusy[id] = .now
        }
        if on {
            try await post("/api/attitudes/create", form: ["id": id, "attitude": "heart"])
        } else {
            try await post("/api/attitudes/destroy", form: ["id": id])
        }
    }

    /// 评论点赞/取消：**不是** `attitudes/*` 那套，是 `m.weibo.cn/comment/like`
    /// /`comment/dislike`（没有 /api 前缀，form `id`；COBO 实测）。
    /// 与 `like(id:on:)` 同享一套风控节奏。
    func likeComment(id: String, on: Bool) async throws {
        if let lastSame = likeBusy["c-\(id)"] {
            let remaining = Duration.milliseconds(2000) - (ContinuousClock.now - lastSame)
            if remaining > .zero {
                try? await Task.sleep(for: remaining)
            }
        }
        if let last = lastLikeAt {
            let elapsed = ContinuousClock.now - last
            if elapsed < .milliseconds(1500) {
                try? await Task.sleep(for: .milliseconds(1500) - elapsed)
            }
        }
        defer {
            lastLikeAt = .now
            likeBusy["c-\(id)"] = .now
        }
        try await post(on ? "/comment/like" : "/comment/dislike", form: ["id": id])
    }

    /// 收藏 / 取消收藏微博：`POST weibo.com/ajax/statuses/createFavorites` 与
    /// `destoryFavorites`（微博官方沿用拼写，404 时兜底尝试 `destroyFavorites`）。
    func favorite(id: String, on: Bool) async throws {
        if on {
            _ = try await desktopPostJSON("/ajax/statuses/createFavorites", body: ["id": id])
        } else {
            do {
                _ = try await desktopPostJSON("/ajax/statuses/destoryFavorites", body: ["id": id])
            } catch let error as WeiboError {
                if case .http(let status) = error, status == 404 {
                    _ = try await desktopPostJSON("/ajax/statuses/destroyFavorites", body: ["id": id])
                    return
                }
                throw error
            }
        }
    }

    /// 关注 / 取关（主页「更多」二期；关系列表现在只读）。
    /// 注意：**取关的路径真的是 `destory`**——官方 H5 拼错的单词，平台
    /// 也跟着错（COBO 实测记注）。
    func follow(uid: String, on: Bool) async throws {
        try await post(on ? "/api/friendships/create" : "/api/friendships/destory",
                       form: ["uid": uid])
    }

    /// 删自己的微博（设置/主页二期备用）：`POST /profile/delMyblog` mid。
    func deleteMyPost(mid: String) async throws {
        try await post("/profile/delMyblog", form: ["mid": mid])
    }

    // MARK: - 私信（§18 屏 15/16）

    /// 会话列表：`GET /message/msglist?page=N` → `data[]`。
    /// 没有「标记已读」接口，`unread` 字段只作服务端未读参考，已读本地记。
    func dmConversations(page: Int = 1) async throws -> Page<[DMConversation]> {
        let data = try await get("/message/msglist", query: ["page": String(page)])
        let list = data.array ?? data["data"]?.array ?? []
        let conversations = list.compactMap(DMConversation.init(json:))
        return Page(payload: conversations,
                    nextCursor: conversations.isEmpty ? nil : String(page + 1))
    }

    /// 聊天记录一页。`uid`/`gid` 二选一：群聊走 `api/groupchat/list`
    /// （返回**旧→新**，这里统一反成最新在前，与单聊一致）。
    /// `max_id` 取更早、`since_id` 取更新（配 `is_continuous=1` 增量）。
    /// `msgs` **最新在前**，store 决定怎么铺。
    struct DMChatPage: Sendable {
        let messages: [DMMessage]
        /// `users` 表（uid → user）补充 sender 资料，气泡用头像/名取这里。
        let users: [String: WeiboUser]
        /// `last_read_mid`（对方读到的最后一条），已读回执兜底。
        let lastReadMID: String?
        /// 群聊标题（`data.title`）。
        let title: String?
        /// `data.total_number`。
        let total: Int
    }

    func dmHistory(uid: String? = nil, gid: String? = nil, maxId: String? = nil,
                   sinceId: String? = nil, count: Int = 20) async throws -> DMChatPage {
        let isGroup = (gid?.isEmpty == false)
        var query: [String: String?] = ["count": String(count)]
        if isGroup { query["gid"] = gid } else { query["uid"] = uid }
        if let maxId { query["max_id"] = maxId }
        if let sinceId {
            query["since_id"] = sinceId
            query["is_continuous"] = "1"
        }
        let data = try await get(isGroup ? "/api/groupchat/list" : "/api/chat/list",
                                 query: query)
        var raw = (data["msgs"]?.array ?? []).compactMap(DMMessage.init(json:))
        // 群聊接口回旧→新，翻成最新在前（COBO 同款口径）。
        if isGroup { raw.reverse() }
        var users: [String: WeiboUser] = [:]
        if let table = data["users"]?.object {
            for (uid, u) in table {
                if let user = WeiboUser(json: u) { users[uid] = user }
            }
        }
        return DMChatPage(
            messages: raw,
            users: users,
            lastReadMID: data["last_read_mid"]?.stringValue,
            title: data["title"]?.stringValue,
            total: data["total_number"]?.intValue ?? raw.count
        )
    }

    /// 发文字私信：`POST /api/chat/send` form: uid, content；
    /// 群聊 `POST /api/groupchat/send` form: gid, content。
    /// 图片走 `fids`（dmUploadImage 给的），`media_type=1`，content 留空。
    /// errno 20000 时真正原因在 `extra`（msg 只是「出错了」）。
    @discardableResult
    func dmSend(uid: String? = nil, gid: String? = nil, content: String,
                fids: String? = nil) async throws -> DMMessage? {
        let isGroup = (gid?.isEmpty == false)
        var form: [String: String]
        if isGroup {
            form = ["gid": gid ?? "", "content": content]
        } else {
            form = ["uid": uid ?? "", "content": content]
        }
        if let fids {
            form["fids"] = fids
            form["media_type"] = "1"
        }
        let data = try await post(isGroup ? "/api/groupchat/send" : "/api/chat/send",
                                  form: form)
        return (data["msgs"]?.array?.first ?? data["data"]?.array?.first)
            .flatMap(DMMessage.init(json:))
    }

    /// 私信发图第一步：`POST /api/chat/upload` multipart `file` + form `tuid`
    /// （群聊传 `tochatid`）→ `data.fids`。
    /// 发图再调 `dmSend(fids:)` + `media_type=1`，content 留空。
    /// 限制 5MB（5242880 字节），超了服务端拒；附件图域名要带 cookie。
    func dmUploadImage(uid: String? = nil, gid: String? = nil, data: Data,
                       filename: String = "photo.jpg",
                       mimeType: String = "image/jpeg") async throws -> String {
        let st = try await config()
        var form = ["st": st]
        if (gid?.isEmpty == false) { form["tochatid"] = gid } else { form["tuid"] = uid }
        let body = try await postMultipart(
            "/api/chat/upload",
            field: "file", data: data, filename: filename, mimeType: mimeType,
            form: form
        )
        if let fids = body["data"]?["fids"]?.stringValue ?? body["fids"]?.stringValue,
           !fids.isEmpty {
            return fids
        }
        throw WeiboError.shape(body["msg"]?.stringValue ?? "发图上传失败")
    }

    // MARK: - 通知与未读（§18.1 屏 14）

    /// 消息中心一段。`maxId` = 段内下一页游标（`next_cursor` / `max_id`）。
    /// 桌面 ajax：mentionPost→statuses、其余→comments/attitudes 数组。
    /// `notice` 端点是候选（REVIEW：未经真机核验，挂了走空态）。
    func notifications(kind: NotificationKind, maxId: String? = nil) async throws
        -> Page<[WeiboNotification]> {
        let path: String
        let listKey: String
        switch kind {
        case .mentionPost: (path, listKey) = ("/ajax/statuses/mentions", "statuses")
        case .mentionComment: (path, listKey) = ("/ajax/comments/mentions", "comments")
        case .comment: (path, listKey) = ("/ajax/message/cmt", "comments")
        case .like: (path, listKey) = ("/ajax/message/attitudes", "attitudes")
        case .notice: (path, listKey) = ("/ajax/message/messagebox", "list")
        }
        var query: [String: String?] = ["count": "20"]
        if let maxId, !maxId.isEmpty, maxId != "0" { query["max_id"] = maxId }
        if kind == .notice { query["type"] = "Notice" }
        let container = try await desktopGet(path, query: query)
        let list = container[listKey]?.array
            ?? container["data"]?.array
            ?? container.array ?? []
        let items = list.compactMap { WeiboNotification(json: $0, kind: kind) }
        let next = container["next_cursor"]?.stringValue
            ?? container["max_id"]?.stringValue
        return Page(payload: items,
                    nextCursor: (next?.isEmpty == false && next != "0") ? next : nil)
    }

    /// 角标未读数。先试 `m.weibo.cn/api/remind/unread_count`（便宜）；
    /// 不通退 `weibo.com/ajax/remind/unread_count`。宽容键解析在模型层。
    ///
    /// 关键纪律：手机端那发如果是**被取消**的（页面销毁掐的 -999），
    /// 不许照样发桌面端那发——一次刷新打两发、第二发接着被掐，
    /// 事没办成还把事件链污染了。取消就是取消，直接抛走。
    func unreadCounts() async throws -> UnreadCounts {
        // 2026-11 端点考古：m.weibo.cn/api/remind/unread_count 与
        // weibo.com/ajax/remind/unread_count 双双被微博下线（真机+匿名
        // curl 双向实证 errno=404/HTTP 404）。现役客户端（Tidemeld，
        // 与 COBO 同为维护中实现）走的是专设 remind 宿主
        // rm.api.weibo.com/2/remind/push_count.json——不走 {ok,data}
        // 信封，计数平铺顶层，零值键可缺省。票用 .weibo.com 域
        // （rm.api.weibo.com 是 weibo.com 子域，域匹配自动命中），
        // 未登录即 21301。
        do {
            let counts = try await remindPushCount()
            SessionDiagnostics.shared.log("unread", "push_count 命中")
            return counts
        } catch let error as WeiboError {
            if case .transport(let detail) = error, detail == "cancelled" {
                SessionDiagnostics.shared.log("unread", "push_count 被取消，不再退桌面端")
                throw error
            }
            SessionDiagnostics.shared.log("unread", "push_count 失败（\(error.errorDescription ?? "?")），退桌面端")
        } catch {
            SessionDiagnostics.shared.log("unread", "push_count 抛非 WeiboError（\(error.localizedDescription)），退桌面端")
        }
        // 兜底仍试桌面 ajax——反正失败静默，万一它复活了白赚。
        let data = try await desktopGet("/ajax/remind/unread_count")
        return UnreadCounts(json: data)
    }

    /// `rm.api.weibo.com/2/remind/push_count.json` 裸请求——专设 remind
    /// 宿主不回 {ok,data} 信封，不能走 performEnvelope。计数平铺顶层
    /// （status/cmt/dm/mention_status/mention_cmt/attitude/notice/msgbox…
    /// 任一子集），正好喂 UnreadCounts 的宽容解析。查询串抄 Tidemeld
    /// 现役参数（with_dm_unread 等开关开全，服务端按子集回）。
    private func remindPushCount() async throws -> UnreadCounts {
        var components = URLComponents(
            string: "https://rm.api.weibo.com/2/remind/push_count.json")!
        components.queryItems = [
            URLQueryItem(name: "trim_null", value: "1"),
            URLQueryItem(name: "with_dm_group", value: "1"),
            URLQueryItem(name: "with_reminding", value: "1"),
            URLQueryItem(name: "with_settings", value: "1"),
            URLQueryItem(name: "exclude_attitude", value: "0"),
            URLQueryItem(name: "with_chat_group_notice", value: "1"),
            URLQueryItem(name: "source", value: "339644097"),
            URLQueryItem(name: "with_chat_group", value: "1"),
            URLQueryItem(name: "with_dm_unread", value: "1"),
        ]
        guard let url = components.url else {
            throw WeiboError.transport("bad url: push_count")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Referer 用 api.weibo.com/chat 系还是 weibo.com 都无实证差异——
        // Tidemeld 干脆不签；这里不签，少一个被指纹的维度。
        if let cookieHeader = cookieStore.cookieHeader(for: url) {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        await pace()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WeiboError.transport("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            SessionDiagnostics.shared.log("unread", "push_count HTTP \(http.statusCode)")
            throw WeiboError.http(status: http.statusCode)
        }
        let json = try await Task.detached(priority: .userInitiated) {
            try JSONValue.decode(from: data)
        }.value
        // 未登录/票失效：{"error":"auth by Null spi!","error_code":21301}
        if json["error_code"]?.intValue != nil {
            SessionDiagnostics.shared.log("unread", "push_count 21301 票不被认")
            throw WeiboError.api(errno: 21301, message: "push_count 票不被认")
        }
        return UnreadCounts(json: json)
    }

    /// 清一段未读（进段即清，§18.1）。`POST /ajax/remind/set_count` form `type`。
    /// 键名桌面端未验真——best-effort，失败静默吞掉（UI 的未读是本地先清）。
    func clearUnread(_ type: String) async {
        _ = try? await desktopPost("/ajax/remind/set_count", form: ["type": type])
    }

    // MARK: - Transport

    /// GET → decoded envelope → `data` (or the whole body when `data` is
    /// absent — a few endpoints answer flat).
    @discardableResult
    func get(_ path: String, query: [String: String?] = [:]) async throws -> JSONValue {
        let request = try makeRequest(path: path, query: query, method: "GET")
        let json = try await performEnvelope(request)
        return json["data"] ?? json
    }

    /// POST a urlencoded form. `st` is injected automatically (refreshed and
    /// retried once on `errno=100006`). Plumbing for write endpoints.
    @discardableResult
    func post(_ path: String, form: [String: String]) async throws -> JSONValue {
        let st = try await config()
        return try await postRaw(path, form: form, st: st)
    }

    private func postRaw(_ path: String, form: [String: String], st: String) async throws
        -> JSONValue {
        var fields = form
        fields["st"] = st
        let request = try makeRequest(path: path, method: "POST", form: fields)
        do {
            let json = try await performEnvelope(request)
            return json["data"] ?? json
        } catch let error as WeiboError where error.isSTExpired {
            let fresh = try await config(force: true)
            fields["st"] = fresh
            let retry = try await performEnvelope(
                try makeRequest(path: path, method: "POST", form: fields)
            )
            return retry["data"] ?? retry
        }
    }

    /// 桌面端 GET（`weibo.com/ajax/*`）：桌面 UA + `weibo.com` Referer，
    /// cookie 走 CookieStore 的 `.weibo.com` 桶。返回 envelope 的 `data`（或整个 body）。
    @discardableResult
    func desktopGet(_ path: String, query: [String: String?] = [:]) async throws -> JSONValue {
        let request = try makeDesktopRequest(path: path, query: query, method: "GET")
        let json = try await performEnvelope(request)
        return json["data"] ?? json
    }

    /// 桌面端 POST form；XSRF 走 `X-XSRF-TOKEN` 头（weibo.com cookie 里的
    /// XSRF-TOKEN，和 m.weibo.cn 的 `st` 不是一套）。
    @discardableResult
    func desktopPost(_ path: String, form: [String: String]) async throws -> JSONValue {
        var request = try makeDesktopRequest(path: path, method: "POST", form: form)
        // `.weibo.com` 的 XSRF-TOKEN 是第一来源，`.weibo.cn` 兜底（COBO 同序）。
        if let xsrf = cookieStore.cookieValue("XSRF-TOKEN", host: "weibo.com")
            ?? cookieStore.cookieValue("XSRF-TOKEN", host: "weibo.cn") {
            request.setValue(xsrf, forHTTPHeaderField: "X-XSRF-TOKEN")
        }
        let json = try await performEnvelope(request)
        return json["data"] ?? json
    }

    /// 桌面端 POST JSON（`weibo.com/ajax/statuses/createFavorites` 等接口要求 JSON 体）。
    @discardableResult
    func desktopPostJSON(_ path: String, body: [String: String]) async throws -> JSONValue {
        var request = try makeDesktopRequest(path: path, method: "POST")
        request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        if let xsrf = cookieStore.cookieValue("XSRF-TOKEN", host: "weibo.com")
            ?? cookieStore.cookieValue("XSRF-TOKEN", host: "weibo.cn") {
            request.setValue(xsrf, forHTTPHeaderField: "X-XSRF-TOKEN")
        }
        let json = try await performEnvelope(request)
        return json["data"] ?? json
    }

    /// Multipart 上传（uploadPic / chat/upload）。`field` 是文件字段名，
    /// 其余键值作为文本部件；`st` 已经由调用方放进 `form`。
    @discardableResult
    func postMultipart(_ path: String, field: String, data: Data,
                       filename: String, mimeType: String,
                       form: [String: String]) async throws -> JSONValue {
        var request = try makeRequest(path: path, method: "POST")
        let boundary = "WLB-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)",
                         forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (name, value) in form.sorted(by: { $0.key < $1.key }) {
            body.appendString("--\(boundary)\r\n")
            body.appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            body.appendString("\(value)\r\n")
        }
        body.appendString("--\(boundary)\r\n")
        body.appendString(
            "Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(filename)\"\r\n")
        body.appendString("Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        body.appendString("\r\n--\(boundary)--\r\n")
        request.httpBody = body
        // 上传回 envelope 本身（pic_id/fids 有的在顶层，有的在 data）。
        return try await performEnvelope(request)
    }

    private func makeDesktopRequest(path: String, query: [String: String?] = [:],
                                    method: String, form: [String: String] = [:]) throws
        -> URLRequest {
        var components = URLComponents(string: Self.desktopBaseURL.absoluteString + path)
        let items = query.compactMap { key, value -> URLQueryItem? in
            guard let value else { return nil }
            return URLQueryItem(name: key, value: value)
        }
        if !items.isEmpty { components?.queryItems = items }
        guard let url = components?.url else {
            throw WeiboError.transport("bad url: \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if method == "POST" {
            request.setValue("https://weibo.com", forHTTPHeaderField: "Origin")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = form
                .map { "\($0.key)=\($0.value.addingFormEncoding())" }
                .sorted()
                .joined(separator: "&")
                .data(using: .utf8)
        }
        if let cookieHeader = cookieStore.cookieHeader(for: url) {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    private func makeRequest(path: String, query: [String: String?] = [:],
                             method: String, form: [String: String] = [:]) throws -> URLRequest {
        var components = URLComponents(string: Self.baseURL.absoluteString + path)
        let items = query.compactMap { key, value -> URLQueryItem? in
            guard let value else { return nil }
            return URLQueryItem(name: key, value: value)
        }
        if !items.isEmpty { components?.queryItems = items }
        guard let url = components?.url else {
            throw WeiboError.transport("bad url: \(path)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.effectiveUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://m.weibo.cn/", forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("1", forHTTPHeaderField: "MWeibo-Pwa")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // XSRF 双 cookie 校验：cookie 里的 XSRF-TOKEN 须与 X-XSRF-TOKEN 头
        // 一致——2026 年起微博接口强制，缺头即拒（协议分析+社区热补丁实证）。
        if let xsrf = cookieStore.cookieValue("XSRF-TOKEN", host: "m.weibo.cn") {
            request.setValue(xsrf, forHTTPHeaderField: "X-XSRF-TOKEN")
        }
        if let cookieHeader = cookieStore.cookieHeader(for: url, droppingCloneXSRF: Self.dropsCloneXSRF) {
            // Storage sends these anyway; explicit header keeps us correct
            // if the session's storage ever diverges from the jar.
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        if method == "POST" {
            request.setValue("application/x-www-form-urlencoded",
                             forHTTPHeaderField: "Content-Type")
            request.httpBody = form
                .map { "\($0.key)=\($0.value.addingFormEncoding())" }
                .sorted() // deterministic body helps debugging
                .joined(separator: "&")
                .data(using: .utf8)
        }
        return request
    }

    /// 解码后的响应**信封**（整个 JSON body）。调用方自己解 `data`——
    /// 上传接口的 `pic_id`/`fids` 在顶层，扁平响应则整个返回。
    private func performEnvelope(_ request: URLRequest) async throws -> JSONValue {
        await pace()
        let diag = SessionDiagnostics.shared
        let startedAt = ContinuousClock.now
        /// 「host/path」，不带 query——st 之类的值不许进诊断。
        let ep = "\(request.url?.host() ?? "?")\(request.url?.path ?? "?")"
        let elapsed = { "\(Int((ContinuousClock.now - startedAt) / .milliseconds(1)))ms" }
        // 网页栈直发采纳态：URLSession 传输层被探针判死后，GET 改道真
        // WebKit 栈（fetch 由页面上下文发出，cookie 走 WebKit 自己的仓，
        // 与 Safari 同路）——节奏/下游拒因处理与 URLSession 路径同口径。
        // POST 暂留 URLSession：写侧量小且桥车道要验的只是读侧传输层。
        if request.httpMethod == "GET", Self.adoptedWebBridge,
           let bridgeURL = request.url,
           bridgeURL.host()?.hasSuffix("weibo.cn") == true {
            return try await performEnvelopeViaBridge(
                request, url: bridgeURL, ep: ep, startedAt: startedAt)
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            let nsError = error as NSError
            // 取消（-999）是本地任务生命周期，不是网络事实更不是拒绝：
            // 真实病例——FeedView 因状态翻转销毁时掐死在飞的 unread_count，
            // 这行噪声再盖掉过期屏上的真拒因。一律静默。
            let isCancelled = (nsError.domain == NSURLErrorDomain
                && nsError.code == NSURLErrorCancelled)
                || error is CancellationError
            guard !isCancelled else {
                // 静默≠不记：哪条请求、飞了多久、是 Swift 任务取消还是
                // URLSession 层 -999，全留——「谁取消了它」是本轮悬案。
                let kind = error is CancellationError ? "swift-task" : "urlsession"
                diag.log("cancel", "\(request.httpMethod ?? "GET") \(ep) +\(elapsed()) \(kind)")
                throw WeiboError.transport("cancelled")
            }
            // 其余 transport（超时/断网）不是服务端的拒绝，但屏上的
            // lastRejection 只收鉴权事件——见 noteRejection 的守门，
            // 这里不再写它；事件链照记，真机唯一能看的打点。
            diag.log("transport", "\(request.httpMethod ?? "GET") \(ep) +\(elapsed()) \(nsError.domain)\(nsError.code)")
            throw WeiboError.transport(
                "\(nsError.domain)\(nsError.code) \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw WeiboError.transport("non-HTTP response")
        }

        if let fields = http.allHeaderFields as? [String: String] {
            cookieStore.captureSetCookieHeaders(fields, for: request.url ?? Self.baseURL)
        }

        // Redirects are not followed (RedirectGate): a 3xx here almost always
        // means passport/visitor — treat any of it as needsLogin.
        if http.statusCode == 432 || http.statusCode == 302
            || (300..<400).contains(http.statusCode) {
            SessionStore.shared.noteRejection(
                "HTTP \(http.statusCode) \(request.url?.path ?? "?") cookies=[\(cookieStore.sentCookieNames(for: request.url ?? Self.baseURL))] jar=[\(cookieStore.sessionCookieDomains)]")
            diag.log("reject", "HTTP \(http.statusCode) \(ep) +\(elapsed()) sent=[\(cookieStore.sentCookieNames(for: request.url ?? Self.baseURL))]")
            diag.recordFirstRejection(Self.rejectionVerbatim(
                request: request, status: http.statusCode, http: http, body: data))
            throw WeiboError.needsLogin
        }
        guard (200..<300).contains(http.statusCode) else {
            diag.log("http", "\(http.statusCode) \(ep) +\(elapsed())")
            throw WeiboError.http(status: http.statusCode)
        }

        let json: JSONValue
        do {
            json = try await Task.detached(priority: .userInitiated) {
                try JSONValue.decode(from: data)
            }.value
        } catch {
            diag.log("shape", "\(ep) 非 JSON \(data.count)B +\(elapsed())")
            throw WeiboError.transport("非 JSON 响应")
        }

        let ok = json["ok"]?.intValue
        if ok == -100 {
            // 决定性实验（Ato 的对照重放，设备上做）：同一盒票、同一台
            // 设备、同一个 IP，只换 UA 真假 × 有无 XSRF 克隆份，四车道
            // 谁活了病根就是谁。GET 才探（POST 有副作用）。某一发活了
            // 就采纳该车道的配置当常态，并把活着的信封直接交回去——
            // 这一局用户无感自愈，诊断里留下完整矩阵。
            if request.httpMethod == "GET",
               let healed = await probeAuthMatrix(request) {
                return healed
            }
            SessionStore.shared.noteRejection(
                "ok=-100 \(request.url?.path ?? "?") cookies=[\(cookieStore.sentCookieNames(for: request.url ?? Self.baseURL))] jar=[\(cookieStore.sessionCookieDomains)]")
            diag.log("reject", "ok=-100 \(ep) +\(elapsed()) sent=[\(cookieStore.sentCookieNames(for: request.url ?? Self.baseURL))]")
            diag.recordFirstRejection(Self.rejectionVerbatim(
                request: request, status: http.statusCode, http: http, body: data))
            throw WeiboError.needsLogin
        }
        if let ok, ok != 1 {
            let errno = json["errno"]?.intValue ?? ok
            let message = json["msg"]?.stringValue
                ?? json["error"]?.stringValue
                ?? json["message"]?.stringValue
                ?? "unknown"
            diag.log("api", "errno=\(errno) \(ep) \(message)")
            throw WeiboError.api(errno: errno, message: message)
        }

        return json
    }

    /// 网页栈直发路径的请求执行：与 URLSession 路径同一套下游口径
    /// （拒绝分级/记录/抛错），只是传输换成 WebBridge 的页内 fetch。
    /// 两点本质差异：
    /// - fetch 默认跟随重定向——302 去登录墙会变成「200 + HTML」，
    ///   所以非 JSON 的 HTML 响应当 needsLogin 处理（与 3xx 同罪）；
    /// - 页内 fetch 拿不到 Set-Cookie，cookie 轮换在 WebKit 仓内自然
    ///   发生，jar 不再滚动更新——写侧仍走 URLSession 轮它的那份。
    private func performEnvelopeViaBridge(
        _ request: URLRequest, url: URL, ep: String,
        startedAt: ContinuousClock.Instant
    ) async throws -> JSONValue {
        let diag = SessionDiagnostics.shared
        let elapsed = { "\(Int((ContinuousClock.now - startedAt) / .milliseconds(1)))ms" }
        guard let result = await WebBridge.shared.get(url) else {
            diag.log("bridge", "[bridge] 桥不可用 \(ep) +\(elapsed())")
            throw WeiboError.transport("bridge unavailable")
        }
        if result.status == 0 {
            // JS 层就死了（跨源 TypeError / 断网）——桥环境的问题，不是
            // 服务端拒绝。
            diag.log("bridge", "[bridge] JS层失败 \(ep) +\(elapsed()) \(result.body)")
            throw WeiboError.transport("bridge js: \(result.body)")
        }
        if result.status == 432 || (300..<400).contains(result.status) {
            SessionStore.shared.noteRejection(
                "HTTP \(result.status) [bridge] \(request.url?.path ?? "?") jar=[\(cookieStore.sessionCookieDomains)]")
            diag.log("reject", "HTTP \(result.status) [bridge] \(ep) +\(elapsed())")
            diag.recordFirstRejection(Self.bridgeRejectionVerbatim(
                request: request, status: result.status, body: result.body))
            throw WeiboError.needsLogin
        }
        guard (200..<300).contains(result.status) else {
            diag.log("http", "\(result.status) [bridge] \(ep) +\(elapsed())")
            throw WeiboError.http(status: result.status)
        }
        guard let json = Self.decodeEnvelope(result.body) else {
            let bodyText = result.body
            let looksHTML = bodyText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
            if looksHTML {
                // fetch 跟完重定向落在登录墙 HTML：与 302 同罪。
                SessionStore.shared.noteRejection(
                    "登录墙HTML [bridge] \(request.url?.path ?? "?") jar=[\(cookieStore.sessionCookieDomains)]")
                diag.log("reject", "登录墙HTML [bridge] \(ep) +\(elapsed())")
                diag.recordFirstRejection(Self.bridgeRejectionVerbatim(
                    request: request, status: result.status, body: result.body))
                throw WeiboError.needsLogin
            }
            diag.log("shape", "[bridge] \(ep) 非 JSON \(bodyText.count)B +\(elapsed())")
            throw WeiboError.transport("非 JSON 响应")
        }
        let ok = json["ok"]?.intValue
        if ok == -100 {
            // 连网页栈都 -100：传输层指纹假设到头，病根只能回到票面本身。
            // 采纳撤销——下次被拒探针重跑，不许拿旧采纳当信仰。
            UserDefaults.standard.set(false, forKey: Self.adoptedWebBridgeKey)
            SessionStore.shared.noteRejection(
                "ok=-100 [bridge] \(request.url?.path ?? "?") jar=[\(cookieStore.sessionCookieDomains)]")
            diag.log("reject", "ok=-100 [bridge] \(ep) +\(elapsed())——网页栈也被拒，病根剩票面本身；采纳已撤销")
            diag.recordFirstRejection(Self.bridgeRejectionVerbatim(
                request: request, status: result.status, body: result.body))
            throw WeiboError.needsLogin
        }
        if let ok, ok != 1 {
            let errno = json["errno"]?.intValue ?? ok
            let message = json["msg"]?.stringValue
                ?? json["error"]?.stringValue
                ?? json["message"]?.stringValue
                ?? "unknown"
            diag.log("api", "errno=\(errno) [bridge] \(ep) \(message)")
            throw WeiboError.api(errno: errno, message: message)
        }
        return json
    }

    /// 桥路径的拒绝快照：页内 fetch 拿不到响应头，只能留请求行（Cookie
    /// 只名不值）+ HTTP 状态 + 正文头 600 字符——诊断层统一打码。
    private static func bridgeRejectionVerbatim(request: URLRequest, status: Int,
                                                body: String) -> String {
        var lines: [String] = []
        lines.append("\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "?") [bridge]")
        if let headers = request.allHTTPHeaderFields {
            for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
                if name.lowercased() == "cookie" {
                    let names = value.split(separator: ";")
                        .compactMap { $0.split(separator: "=").first?.trimmingCharacters(in: .whitespaces) }
                        .sorted().joined(separator: ",")
                    lines.append("> Cookie: [names only] \(names)（注：桥内 fetch 实际带的是 WebKit 仓的票）")
                } else {
                    lines.append("> \(name): \(value)")
                }
            }
        }
        lines.append("< HTTP \(status) [bridge，响应头不可得]")
        lines.append("<")
        lines.append(String(body.prefix(600)))
        return lines.joined(separator: "\n")
    }

    /// 桥返回的 body 文本 → JSONValue（桥只能给我们文本，URLSession 给的是 Data）。
    nonisolated private static func decodeEnvelope(_ body: String) -> JSONValue? {
        guard let data = body.data(using: .utf8) else { return nil }
        return try? JSONValue.decode(from: data)
    }

    /// 第一个被拒请求的原文快照：请求行 + 送出的头（Cookie 只名不值）+
    /// 响应头全量 + 响应体头 600 字符。token 形状的长串由诊断层统一打码。
    private static func rejectionVerbatim(request: URLRequest, status: Int,
                                          http: HTTPURLResponse, body: Data) -> String {
        var lines: [String] = []
        let url = request.url
        // query 里可能带 st——只留参数名，不留值。
        let queryNames = URLComponents(url: url ?? Self.baseURL, resolvingAgainstBaseURL: false)?
            .queryItems?.map(\.name).sorted().joined(separator: ",") ?? ""
        lines.append("\(request.httpMethod ?? "GET") \(url?.absoluteString ?? "?")")
        if !queryNames.isEmpty { lines.append("query 参数名: \(queryNames)") }
        if let headers = request.allHTTPHeaderFields {
            for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
                if name.lowercased() == "cookie" {
                    let names = value.split(separator: ";")
                        .compactMap { $0.split(separator: "=").first?.trimmingCharacters(in: .whitespaces) }
                        .sorted().joined(separator: ",")
                    lines.append("> Cookie: [names only] \(names)")
                } else {
                    lines.append("> \(name): \(value)")
                }
            }
        }
        lines.append("< HTTP \(status)")
        for (name, value) in http.allHeaderFields {
            lines.append("< \(name): \(value)")
        }
        let snippet = String(data: body.prefix(600), encoding: .utf8) ?? "<binary \(body.count)B>"
        lines.append("<")
        lines.append(snippet)
        return lines.joined(separator: "\n")
    }

    /// ≥300 ms between request starts; `lastRequestAt` on this actor
    /// serializes the spacing.
    private func pace() async {
        if let last = lastRequestAt {
            let elapsed = ContinuousClock.now - last
            if elapsed < .milliseconds(300) {
                try? await Task.sleep(for: .milliseconds(300) - elapsed)
            }
        }
        lastRequestAt = .now
    }

    // MARK: - 鉴权探针矩阵（真机决定性实验）

    /// `request`（GET）刚被 ok=-100 拒：UA/XSRF-克隆两条线已被上一轮
    /// 真机矩阵排除，剩下的活口只有两个——XSRF 校验头的组合（2026
    /// 起强制，基线已带上）和传输层本身（URLSession vs WebKit）。
    /// 前两条 URLSession 车道验前者，第三条「网页栈直发」车道验后者：
    /// 同一发 GET 搬进离屏 WebView 的页内 fetch（真 WebKit 栈，与
    /// Safari 同路）。任一车道活 → 采纳其配置并返回该车道的 JSON
    /// 信封；全灭 → nil。
    private func probeAuthMatrix(_ original: URLRequest) async -> JSONValue? {
        guard let url = original.url else { return nil }
        let diag = SessionDiagnostics.shared
        struct Lane {
            let label: String
            let addXSRFHeader: Bool
            let adoptXSRF: Bool?
        }
        // 第一车道 = 原样重放的对照（基线已带头时它与第二车道同配，
        // 但留着它能在「带头也没用」时把这条线也钉死）。
        let lanes: [Lane] = [
            Lane(label: "对照重放", addXSRFHeader: false, adoptXSRF: nil),
            Lane(label: "补XSRF头", addXSRFHeader: true, adoptXSRF: true),
        ]
        diag.log("probe", "矩阵开跑 \(lanes.map(\.label).joined(separator: " / "))")

        for lane in lanes {
            await pace()
            var probe = URLRequest(url: url)
            probe.httpMethod = "GET"
            for (name, value) in original.allHTTPHeaderFields ?? [:]
            where name.lowercased() != "cookie" && name.lowercased() != "x-xsrf-token" {
                probe.setValue(value, forHTTPHeaderField: name)
            }
            if lane.addXSRFHeader {
                if let xsrf = cookieStore.cookieValue("XSRF-TOKEN", host: "m.weibo.cn") {
                    probe.setValue(xsrf, forHTTPHeaderField: "X-XSRF-TOKEN")
                }
            }
            if let cookieHeader = cookieStore.cookieHeader(for: url, droppingCloneXSRF: Self.dropsCloneXSRF) {
                probe.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            } else {
                probe.setValue("", forHTTPHeaderField: "Cookie")
            }

            let startedAt = ContinuousClock.now
            var envelope: JSONValue?
            do {
                let (data, response) = try await probeSession.data(for: probe)
                let elapsedMs = Int((ContinuousClock.now - startedAt) / .milliseconds(1))
                guard let http = response as? HTTPURLResponse else {
                    diag.log("probe", "\(lane.label) 非HTTP +\(elapsedMs)ms")
                    continue
                }
                if let fields = http.allHeaderFields as? [String: String] {
                    cookieStore.captureSetCookieHeaders(fields, for: url)
                }
                if let json = try? JSONValue.decode(from: data),
                   json["ok"]?.intValue == 1 {
                    envelope = json
                    diag.log("probe", "\(lane.label) 活 +\(elapsedMs)ms")
                } else if let json = try? JSONValue.decode(from: data) {
                    let okv = json["ok"]?.intValue.map(String.init) ?? "?"
                    diag.log("probe", "\(lane.label) ok=\(okv) +\(elapsedMs)ms")
                } else {
                    diag.log("probe", "\(lane.label) HTTP \(http.statusCode) 非JSON +\(elapsedMs)ms")
                }
            } catch {
                let nsError = error as NSError
                diag.log("probe", "\(lane.label) \(nsError.domain)\(nsError.code)")
            }

            if let envelope {
                if lane.adoptXSRF == true {
                    UserDefaults.standard.set(true, forKey: "weibo.adoptedXSRFHeader")
                }
                diag.log("probe", "采纳 [\(lane.label)]，请求自愈")
                return envelope
            }
        }

        // 第三车道 · 决定性实验：URLSession 两条车道全灭后，同一发 GET
        // 原样搬进真 WebKit 网络栈（离屏 WebView 页内 fetch，与 Safari
        // 同路）。它活 = 传输层指纹是病根，此后 GET 全改道网页栈；
        // 它死 = 连 Safari 同款栈都救不了，病根只能回到票面本身。
        if !Self.adoptedWebBridge {
            await pace() // 同样是打向服务器的一发，节奏纪律不破例
            let bridgeStart = ContinuousClock.now
            if let result = await WebBridge.shared.get(url) {
                let elapsedMs = Int((ContinuousClock.now - bridgeStart) / .milliseconds(1))
                if result.status == 0 {
                    diag.log("probe", "网页栈直发 JS层失败 +\(elapsedMs)ms \(result.body)")
                } else if let json = Self.decodeEnvelope(result.body) {
                    if json["ok"]?.intValue == 1 {
                        diag.log("probe", "网页栈直发 活 +\(elapsedMs)ms")
                        UserDefaults.standard.set(true, forKey: Self.adoptedWebBridgeKey)
                        diag.log("probe", "采纳 [网页栈直发]，改道网页栈")
                        return json
                    }
                    let okv = json["ok"]?.intValue.map(String.init) ?? "?"
                    diag.log("probe", "网页栈直发 ok=\(okv) st=\(result.status) +\(elapsedMs)ms")
                } else {
                    diag.log("probe", "网页栈直发 st=\(result.status) 非JSON +\(elapsedMs)ms")
                }
            } else {
                diag.log("probe", "网页栈直发 桥不可用")
            }
        }
        diag.log("probe", "矩阵全灭——连网页栈都救不了，传输层指纹这条最后的活口已排除，病根剩票面本身")
        return nil
    }
}

// MARK: - Redirect gate

/// `URLSession` delegate that refuses to follow redirects: a 3xx on
/// m.weibo.cn API endpoints almost always means "send them to passport" —
/// we surface it as `.needsLogin` instead of fetching an HTML login page.
private final class RedirectGate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = RedirectGate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

// MARK: - Helpers

private extension JSONValue {
    var topLevelKeys: String {
        object?.keys.sorted().joined(separator: ",") ?? String(describing: self)
    }
}

private extension WeiboError {
    /// Detail container fallback is only worth it when the failure is about
    /// the post/endpoint itself — auth failures shouldn't retry elsewhere.
    var allowsContainerFallback: Bool {
        switch self {
        case .api, .http, .shape: return true
        case .needsLogin, .transport: return false
        }
    }
}

private extension Data {
    mutating func appendString(_ string: String) {
        append(string.data(using: .utf8) ?? Data())
    }
}

private extension String {
    /// Strict form encoding — urlQueryAllowed keeps `+`, `&`, `=` legal.
    func addingFormEncoding() -> String {
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}

// MARK: - 跨列表/详情共享的收藏状态层

/// 信息流卡片与详情页顶栏共用的收藏状态管理：
/// 乐观切换、失败回滚，假数据模式本地生效，不侵入各 FeedStore/HotFeedStore。
@MainActor
final class FavoriteStateStore: ObservableObject {
    static let shared = FavoriteStateStore()

    @Published private var overrides: [String: Bool] = [:]
    private let api: WeiboApi
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "FavoriteStateStore")

    init(api: WeiboApi = .shared) {
        self.api = api
    }

    func isFavorited(_ post: WeiboPost) -> Bool {
        overrides[post.id] ?? post.favorited
    }

    @discardableResult
    func toggle(_ post: WeiboPost) async -> Bool {
        let current = isFavorited(post)
        let target = !current
        overrides[post.id] = target
        #if DEBUG
        if DebugFixtures.enabled {
            return true
        }
        #endif
        do {
            try await api.favorite(id: post.id, on: target)
            return true
        } catch let error as WeiboError {
            overrides[post.id] = current
            logger.error("favorite failed: \(error.errorDescription ?? "?")")
            if case .needsLogin = error {
                SessionStore.shared.handleNeedsLogin()
            }
            return false
        } catch {
            overrides[post.id] = current
            logger.error("favorite failed: \(error.localizedDescription)")
            return false
        }
    }

    func reset() {
        overrides.removeAll()
    }
}

// MARK: - 自定义频道信息流（同城 / 垂直分类 102803_*）

extension WeiboApi {

    /// 构造频道流查询参数：`containerid`、`openApp=0` 与可选游标 `since_id`。
    nonisolated static func channelTimelineQuery(
        containerid: String,
        sinceId: String? = nil
    ) -> [String: String?] {
        var query: [String: String?] = [
            "containerid": containerid,
            "openApp": "0",
        ]
        if let sinceId, !sinceId.isEmpty {
            query["since_id"] = sinceId
        }
        return query
    }

    /// 频道信息流（同城 `102803_2222` 及各类 `102803_ctg1_*` 垂直频道），
    /// 复用 `parseHotTimeline` 解析卡片树与 `since_id` 游标。
    func channelTimeline(containerid: String, sinceId: String? = nil) async throws -> Page<[WeiboPost]> {
        let isFirstPage = sinceId == nil || sinceId?.isEmpty == true
        let data = try await get(
            "/api/container/getIndex",
            query: Self.channelTimelineQuery(containerid: containerid, sinceId: sinceId)
        )
        do {
            let page = try Self.parseHotTimeline(data: data, isFirstPage: isFirstPage)
            if page.payload.isEmpty {
                SessionDiagnostics.shared.log("channel", "\(containerid) 空包原文头 \(data.rawPreview(300))")
            } else {
                SessionDiagnostics.shared.log("channel", "\(containerid) ok mblog=\(page.payload.count) keys=[\(data.topLevelKeys)]\(isFirstPage ? "" : " cursor")")
            }
            return page
        } catch let error as WeiboError {
            SessionDiagnostics.shared.log("channel", "\(containerid) 空包/异常 \(error.errorDescription ?? "?") keys=[\(data.topLevelKeys)] 原文头 \(data.rawPreview(300))")
            throw error
        }
    }
}
