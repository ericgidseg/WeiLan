import Foundation
import UIKit
@preconcurrency import WebKit

// MARK: - 页内 fetch 桥（判官与网页栈直发共用）

/// 在 WKWebView 的页面上下文里跑一发 `fetch` 并把结果拿回 Swift 的
/// 可靠合同。真机实证：`evaluateJavaScript` 不会替我们等 Promise
/// （真机上直接报「JavaScript execution returned a result of an
/// unsupported type」），`callAsyncJavaScript` 的回调签名又随 SDK 漂移
/// ——所以用 token 槽轮询：起跳脚本同步把 fetch 挂进
/// `window.__wlfetch[token]`，Swift 侧每 150ms 用一次纯字符串求值去读，
/// 读到的永远是字符串（JS 侧收口 json + '' 哨兵），任何 iOS 版本都成立。
enum WebKitFetch {

    /// 起跳脚本：URL 全字串内嵌（已转义）。JS 侧保证最终落成
    /// `{"st":<http状态>,"ok":<接口ok值|null>,"body":<正文前200k>}`；
    /// 任何异常（含 CORS TypeError）收成 st=0 + 错误串，绝不跳空。
    private static func kickoffScript(token: String, url: URL) -> String {
        let u = escapeForJS(url.absoluteString)
        return """
        window.__wlfetch = window.__wlfetch || {};
        window.__wlfetch['\(token)'] = '';
        (async function() {
          try {
            // no-store：API 直读不许吃 WebKit HTTP 缓存——推荐流「下拉刷新
            // 永远旧」的头号嫌疑就是缓存把首屏响应扣住（2026-11-27 真机病例）。
            var r = await fetch('\(u)', {credentials: 'include', cache: 'no-store'});
            var t = await r.text();
            var okv = null;
            try { okv = JSON.parse(t).ok; } catch (e2) {}
            if (okv === undefined) { okv = null; }
            window.__wlfetch['\(token)'] = JSON.stringify({
              st: r.status, ok: okv, body: t.slice(0, 200000)
            });
          } catch (e) {
            window.__wlfetch['\(token)'] = JSON.stringify({
              st: 0, ok: null, body: 'jserr:' + String(e).slice(0, 120)
            });
          }
        })();
        'kicked';
        """
    }

    /// `'`/`\`/换行转义后嵌进单引号 JS 字符串。URL 来自应用内拼接，
    /// 但 query 值可能带任意字符，转义不能省。
    private static func escapeForJS(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
    }

    /// 在 `webView` 里 fetch `url`（credentials: include），超时返回 nil。
    /// 成功拿到 JS 收口 json 的原文串（调用方用 `parsePayload` 拆）。
    /// @MainActor：evaluateJavaScript 只能在主线程碰。
    @MainActor
    static func eval(webView: WKWebView?, url: URL, timeoutSeconds: Int) async -> String? {
        guard let webView else { return nil }
        let token = UUID().uuidString
        // 起跳脚本同步部分一定返回 'kicked'，promise 谁等不等都无所谓。
        webView.evaluateJavaScript(kickoffScript(token: token, url: url)) { _, _ in }
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return nil }
            let poll = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
                webView.evaluateJavaScript(
                    "window.__wlfetch && window.__wlfetch['\(token)'] || ''"
                ) { result, _ in
                    cont.resume(returning: result as? String)
                }
            }
            if let poll, !poll.isEmpty {
                // 槽位是一次性的：读到就清，窗口对象别攒垃圾。
                webView.evaluateJavaScript("delete window.__wlfetch['\(token)']") { _, _ in }
                return poll
            }
        }
        webView.evaluateJavaScript("delete window.__wlfetch['\(token)']") { _, _ in }
        return nil
    }

    /// 拆 JS 收口 json：(HTTP status, body)。st=0 是 JS 层失败（body 为
    /// 错误串）；ok 字段这里不拆（判官/直发各自从 body 或这里再取）。
    static func parsePayload(_ raw: String) -> (status: Int, ok: Int?, body: String)? {
        guard let data = raw.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let st = (obj["st"] as? NSNumber)?.intValue,
              let body = obj["body"] as? String else { return nil }
        let ok: Int?
        if obj["ok"] is NSNull {
            ok = nil
        } else {
            ok = (obj["ok"] as? NSNumber)?.intValue
        }
        return (st, ok, body)
    }
}

// MARK: - Safari 套壳 UA

/// WKWebView 的默认 UA 缺 `Version/x.y` 与 `Safari/604.1` 两段——真
/// Mobile Safari 一定带，缺了就是教科书级的机器人特征（上一轮真机
/// 跳转链里 visitor 端点明收 `ua=*` 参数，风控确实在看 UA）。运行时
/// 从 WebView 读原生 navigator.userAgent 套壳：`Mobile/` 前插入
/// `Version/<iOS主版本>.0`，末尾补 ` Safari/604.1`。形状不合预期
/// 或求值失败就放弃——沿用原生 UA，不阻塞任何流程。
enum SafariUserAgent {

    /// 派生结果全局缓存：UA 是设备级常量，两个 WebView 派一次就够。
    @MainActor private(set) static var derived: String?
    /// 并发调用共享同一个派生任务（WebBridge 引导同款纪律）。
    @MainActor private static var deriveTask: Task<String?, Never>?

    /// 套用（或首次派生后套用）Safari 套壳 UA 到 `webView`。
    /// 必须在首次载页前调才有意义——customUserAgent 只影响之后的导航。
    @MainActor
    static func applyOrDerive(into webView: WKWebView, tag: String) async {
        if derived == nil {
            let task: Task<String?, Never>
            if let existing = deriveTask {
                task = existing
            } else {
                let newTask = Task { @MainActor in await deriveOnce(in: webView) }
                deriveTask = newTask
                task = newTask
            }
            derived = await task.value
            if derived == nil {
                // 失败不留尸：下一个调用方（另一台 WebView）值得再试一次。
                deriveTask = nil
            }
        }
        guard let cloaked = derived else {
            SessionDiagnostics.shared.log(tag, "UA 套壳失败，沿用 WebKit 原生 UA")
            return
        }
        webView.customUserAgent = cloaked
        SessionDiagnostics.shared.log(tag, "UA 已套壳 len=\(cloaked.count)")
    }

    /// 派生唯一的一次：读原生 UA（套壳前！）→ 变形。需要 JS 上下文——
    /// WebView 还一片空白时载 about:blank 逼 Web 进程起来；已有导航
    /// 在飞就不载（硬载会掐断它，且 UA 与页面无关，哪个上下文读都一样）。
    /// 总预算约 3s：调用方把它串在载登录页前，穷举失败也必须放手。
    @MainActor
    private static func deriveOnce(in webView: WKWebView) async -> String? {
        if webView.url == nil && !webView.isLoading {
            webView.load(URLRequest(url: URL(string: "about:blank")!))
        }
        let deadline = ContinuousClock.now + .seconds(3)
        var raw: String?
        for _ in 0..<20 {
            raw = await evaluateRawUA(webView)
            if raw != nil || ContinuousClock.now >= deadline { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let raw else { return nil }
        return cloak(raw, iosMajor: iosMajorVersion())
    }

    /// 读一发原生 UA。evaluateJavaScript 的完成回调在 Web 进程卡死时
    /// 可能【永不回来】——串行调用链（载登录页前）耗不起，看门狗
    /// 700ms 一到就判这一拍负，外层循环下一拍换姿势再来。
    @MainActor
    private static func evaluateRawUA(_ webView: WKWebView) async -> String? {
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let box = OnceBox(cont)
            webView.evaluateJavaScript("navigator.userAgent") { result, _ in
                box.resume(result as? String)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                box.resume(nil)
            }
        }
    }

    /// 一次性续传箱：JS 回调与看门狗谁先到谁赢，绝不双发（双发即崩）。
    private final class OnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<String?, Never>?
        init(_ cont: CheckedContinuation<String?, Never>) { self.cont = cont }
        func resume(_ value: String?) {
            lock.lock()
            let pending = cont
            cont = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    /// 套壳变形：`(KHTML, like Gecko) Mobile/15E148`
    /// → `(KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1`。
    /// 已带 Version/ 的不重复套；找不到 Mobile/ 锚点返回 nil（调用方兜底）。
    static func cloak(_ raw: String, iosMajor: String) -> String? {
        guard !raw.contains(" Version/"),
              let anchor = raw.range(of: " Mobile/") else { return nil }
        var ua = raw
        ua.insert(contentsOf: " Version/\(iosMajor).0", at: anchor.lowerBound)
        ua += " Safari/604.1"
        return ua
    }

    /// UIDevice 是 @MainActor——版本号在这层读，cloak 保持纯函数。
    @MainActor
    private static func iosMajorVersion() -> String {
        UIDevice.current.systemVersion
            .split(separator: ".").first.map(String.init) ?? "18"
    }
}

// MARK: - 网页栈直发桥

/// 离屏 WKWebView 构成的「网页栈直发」通道——决定性实验的第三条车道。
///
/// 背景：同一盒票在 Safari（WebKit 栈）里活、从 URLSession 出去全灭，
/// 唯一没排掉的变量是传输层指纹。本类把 GET 原样搬进真 WebKit 网络栈
/// 里重发：隐藏 WebView 用 `.default()` 数据仓库，登录收割的票由
/// `plantTickets` 手抄进来（登录 WebView 本轮起改非持久仓躲 ITP，
/// 两仓不再天然一致），fetch 走的就是 Safari 那条路。
///
/// 用法：`await WebBridge.shared.get(url)` → (status, body)；nil = 桥
/// 本身坏了（引导没落成 / JS 超时 / 进程崩了重启中）。
@MainActor
final class WebBridge: NSObject, WKNavigationDelegate {

    static let shared = WebBridge()

    private var webView: WKWebView?
    /// 引导落地完成后置 true；进程崩/重置时连同 webView 一起作废。
    private var didBootstrap = false
    /// 正在进行的引导任务——并发 GET 不许各引各的（会重复载页）。
    private var bootstrapTask: Task<Bool, Never>?
    /// didFinish/didFail 等哪个导航的收尾；一次只有一个引导在跑。
    private var navCont: CheckedContinuation<Void, Never>?

    /// 自定义签名绕开「override init() 在 @MainActor NSObject 子类上的
    /// 隔离争议」——本项目 Coordinator 同款写法（init(probe:) 编译实证）。
    private init(singleton: Void = ()) {
        super.init()
    }

    // MARK: - 对外：桥内 GET

    /// 经真 WebKit 栈发 GET。返回 (HTTP status, body 前 200k 字符)；
    /// status=0 表示 fetch 在 JS 层就死了（CORS/断网），body 是错误串。
    /// nil = 桥不可用（引导失败/JS 桥超时/返回畸形）。
    func get(_ url: URL) async -> (status: Int, body: String)? {
        guard await ensureBootstrapped() else {
            SessionDiagnostics.shared.log("bridge", "引导未落成，直发放弃")
            return nil
        }
        let raw = await WebKitFetch.eval(webView: webView, url: url, timeoutSeconds: 15)
        guard let raw else {
            SessionDiagnostics.shared.log("bridge", "JS 桥超时/无返回——作废重建")
            // 网页进程可能已死/卡死：整桥作废，下次 GET 重新引导，
            // 不然以后每发都白等 15 秒。
            resetBridge()
            return nil
        }
        guard let payload = WebKitFetch.parsePayload(raw) else {
            SessionDiagnostics.shared.log("bridge", "JS 桥返回畸形 len=\(raw.count)")
            return nil
        }
        return (payload.status, payload.body)
    }

    // MARK: - 票据落仓

    /// 登录收割的会话票抄进 `.default()` 仓——登录 WebView 是非持久仓，
    /// 不手抄，直发车道的 fetch 就是裸奔。先扫掉仓里同名的旧票再抄：
    /// 跨会话的陈票（过期 SUB/旧 XSRF）不扫净，会跟新票同域并存，
    /// WebKit 发哪张由内部顺序掷骰子。
    func plantTickets(_ cookies: [HTTPCookie]) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let batch = cookies.filter {
            Self.isPlantableTicket($0.name) && !$0.wf_expired
        }
        var swept = 0
        for old in await allCookies(of: store)
        where Self.isPlantableTicket(old.name) && Self.isWeiboTree(old.domain) {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.delete(old) { cont.resume() }
            }
            swept += 1
        }
        for cookie in batch {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.setCookie(cookie) { cont.resume() }
            }
        }
        SessionDiagnostics.shared.log("login", "票已落网页栈仓 \(batch.count) 枚（清旧 \(swept) 枚）")
    }

    /// 需要落仓的票据名：isSessionTicket 的全集，外加收割快照里可能
    /// 出现的其余票名（指令口径——这些名不管挂在哪个域都抄）。
    private static func isPlantableTicket(_ name: String) -> Bool {
        ["SUB", "SUBP", "SCF", "ALF", "MLOGIN", "_T_WM", "XSRF-TOKEN",
         "SSOLoginState", "WBPSESS", "WEIBOCN_WM", "WEIBOCN_FROM",
         "mweibo_short_token", "M_WEIBOCN_PARAMS"].contains(name)
    }

    /// 微博系三棵域树——扫旧票只扫自家树，别家站点的同名 cookie 不动。
    private static func isWeiboTree(_ domain: String) -> Bool {
        var d = domain.lowercased()
        while d.hasPrefix(".") { d.removeFirst() }
        return d == "weibo.cn" || d.hasSuffix(".weibo.cn")
            || d == "weibo.com" || d.hasSuffix(".weibo.com")
            || d == "sina.com.cn" || d.hasSuffix(".sina.com.cn")
            || d == "sina.com" || d.hasSuffix(".sina.com")
    }

    private func allCookies(of store: WKHTTPCookieStore) async -> [HTTPCookie] {
        await withCheckedContinuation { cont in
            store.getAllCookies { cont.resume(returning: $0) }
        }
    }

    // MARK: - 引导

    /// 首次使用前把 m.weibo.cn 载进离屏 WebView——fetch 必须与接口同源
    /// 才带得上 cookie（跨源 fetch 会被 CORS 挡死，凭证根本不出门）。
    /// 并发调用共享同一个引导任务；引导失败下一次调用会重试。
    private func ensureBootstrapped() async -> Bool {
        if didBootstrap, webView != nil { return true }
        if let task = bootstrapTask { return await task.value }
        let task = Task { [self] in await self.performBootstrap() }
        bootstrapTask = task
        let result = await task.value
        bootstrapTask = nil
        return result
    }

    private func performBootstrap() async -> Bool {
        let diag = SessionDiagnostics.shared
        if webView == nil {
            let config = WKWebViewConfiguration()
            // 持久仓：登录 WebView 已改非持久仓（躲 ITP），票靠登录收割后
            // plantTickets 手抄进来——真浏览器怎么带票，这里就怎么带。
            config.websiteDataStore = .default()
            let wv = WKWebView(frame: .zero, configuration: config)
            wv.navigationDelegate = self
            // Safari 套壳 UA 必须在首次载页前套上——引导导航本身就是
            // 风控观察对象（visitor 链明收 ua 参数）。
            await SafariUserAgent.applyOrDerive(into: wv, tag: "bridge")
            webView = wv
        }
        guard let webView else { return false }
        // SSO 链可能一跳不成（登录热身同款经验：第二圈才落）——最多两圈。
        // 匿名/访客也会被先支去 visitor.passport.weibo.cn 铸访客票再弹回来，
        // 所以落点本来就不需要有效登录，只需要链跑完。
        var landed = false
        var host = "∅"
        for attempt in 1...2 {
            webView.load(URLRequest(url: URL(string: "https://m.weibo.cn/")!))
            await loadAndWait(webView: webView, timeoutSeconds: 10)
            // 落点必须是 m.weibo.cn 本身：链末端若停在
            // visitor.passport.weibo.cn，从那里发 fetch 连源都不对。
            host = webView.url?.host() ?? "∅"
            landed = host == "m.weibo.cn"
            if landed { break }
            if attempt < 2 {
                diag.log("bridge", "引导第\(attempt)圈落点 host=\(host)，再试")
            }
        }
        diag.log("bridge", landed ? "引导落在 m.weibo.cn" : "引导落点 host=\(host)（非 m.weibo.cn，直发必脏）")
        didBootstrap = landed
        if !landed {
            // 落错了地方：整桥作废下次重建——visitor 页的 JS 环境里发
            // fetch 是跨源，发出去也是废实验。
            resetBridge()
        }
        return landed
    }

    /// 等一次导航收尾：didFinish / didFail* 回调或超时，先到为准。
    /// 超时/失败不是硬失败——页面上下文可能已够 fetch 用，落点由调用方验。
    private func loadAndWait(webView: WKWebView, timeoutSeconds: Int) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navCont = cont
            // 超时哨兵：继承了 MainActor 上下文的 Task，到点若导航还没
            // 收尾就放掉等待（失败/超时不是硬错误，落点由调用方验）。
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard let self, let pending = self.navCont else { return }
                self.navCont = nil
                pending.resume()
            }
        }
    }

    /// 整桥作废：网页进程崩了/引导落错点，下次 GET 从零重建。
    private func resetBridge() {
        didBootstrap = false
        webView = nil
    }

    // MARK: - WKNavigationDelegate
    // 委托方法全部写在类体里——与 LoginView.Coordinator 的编译实证同款，
    // @preconcurrency import 下隔离推断不走 extension 的岔路。

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let cont = navCont {
            navCont = nil
            cont.resume()
        }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        finishNavigationWithError(error, phase: "预备")
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: any Error
    ) {
        finishNavigationWithError(error, phase: "已提交")
    }

    /// 导航失败=放收尾（页面上下文可能仍在，落点交给引导判定），记录照留。
    private func finishNavigationWithError(_ error: any Error, phase: String) {
        let nsError = error as NSError
        SessionDiagnostics.shared.log("bridge", "引导导航失败(\(phase)) \(nsError.domain)/\(nsError.code)")
        if let cont = navCont {
            navCont = nil
            cont.resume()
        }
    }

    /// 网页进程崩了：JS 桥从此只剩超时，整桥作废逼下一次重建。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        SessionDiagnostics.shared.log("bridge", "网页进程崩溃，桥作废待重建")
        resetBridge()
    }
}

private extension HTTPCookie {
    /// Session cookies (no expiry) count as live.
    var wf_expired: Bool {
        expiresDate.map { $0 <= Date() } ?? false
    }
}
