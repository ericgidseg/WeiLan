import SwiftUI
@preconcurrency import WebKit

// MARK: - 登录页

/// 微博官方登录页（passport.weibo.cn 的 H5 登录），密码全程不经过微澜。
///
/// 用法：
/// ```swift
/// .fullScreenCover(isPresented: $showLogin) {
///     LoginView(isPresented: $showLogin) { /* 登录成功后的收尾 */ }
/// }
/// ```
///
/// 验证码 / 短信二次校验都在同一个 WebView 里完成，不用特判——
/// 只有 .weibo.cn / .weibo.com 域出现 SUB Cookie 才算登录成功。
/// 成功后把 WebView 里的微博域 Cookie 整包交给 SessionStore.shared.cookieStore，
/// 再 markLoggedIn，uid 取登录跳转 URL 的 uid 参数，取不到传空串。
struct LoginView: View {
    @Binding var isPresented: Bool
    /// 登录成功（Cookie 已收进 CookieStore）后的回调
    var onDone: () -> Void = {}

    @StateObject private var probe = LoginProbe()
    @State private var didSucceed = false

    var body: some View {
        VStack(spacing: 0) {
            // spec §10：标题栏「登录微博」 + xmark.circle.fill 关闭
            HStack(spacing: 12) {
                Text("登录微博")
                    .font(.headline)
                    .foregroundStyle(Color.wl.t1)
                Spacer()
                Button { isPresented = false } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.wl.t3)
                }
                .accessibilityIdentifier("login-cancel")
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal)
            .padding(.vertical, 10)

            Divider()

            LoginWebView(probe: probe)

            // 页脚免责（spec §10 / copy.md）
            Text("在微博官方页面登录，微澜不保存你的密码")
                .font(.footnote)
                .foregroundStyle(Color.wl.t3)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.vertical, 8)
        }
        .task { await prepareAndPoll() }
        // sheet 消失两条路：succeed 关的（didSucceed）什么都不用做；
        // 用户手动关的——若票已进罐照样收割上岸，没进罐留诊断行钉死。
        .onDisappear {
            guard !didSucceed else { return }
            Task { await probe.handleDismiss() }
        }
    }

    /// 先清 WebView 里残留的微博域 Cookie（被踢的旧 SUB 也会被轮询
    /// 当成「已登录」收割 → 登录态死循环），清完再载登录页、再开始轮询。
    private func prepareAndPoll() async {
        await probe.prepareFresh()
        await pollForLogin()
    }

    /// 每 0.5s 查一次 WebView cookie store；任意域出 SUB 即算登成，
    /// 收割用全量快照（SUB 可能挂在 sina.com.cn 这棵树）。
    private func pollForLogin() async {
        while !Task.isCancelled, !didSucceed {
            if let cookies = await probe.allWebCookies(), probe.hasSUB(cookies) {
                await succeed(cookies: cookies)
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// 登录成功：先【不动】——上一轮真机实证，检测到 SUB 就立刻热身
    /// 导航等于亲手掐断登录页自己还在跑的铸票链（-999 悬案告破），
    /// 链没跑完票只铸了一半。改为落链收尾：等 WebView 自己走完
    /// 跳转、停在微博域目的地上再收割；链跑不完才用热身救场一次。
    /// 判官与掐票/镜像逻辑原样保留——它们是量尺，这轮换的是被量的人。
    private func succeed(cookies: [HTTPCookie]) async {
        guard !didSucceed else { return }
        didSucceed = true

        let diag = SessionDiagnostics.shared
        diag.log("login", "检测到 SUB，WebView 侧 \(cookies.count) 枚 [\(SessionDiagnostics.ticketFingerprints(in: cookies))]，落链收尾")
        // 收尾：登录页自己的 SSO 链跑完（停在 m.weibo.cn / weibo.com 树
        // 上）才算铸票完成。中间宿主空转约 3s 视为链死，提前判负救场。
        let settle = await probe.settleLoginChain()
        if settle.landed {
            diag.log("login", "落链收尾 host=\(settle.host) 用时=\(settle.elapsedMs)ms")
        } else if settle.timedOut {
            diag.log("login", "落链收尾超时 host=\(settle.host) 用时=\(settle.elapsedMs)ms")
        } else {
            diag.log("login", "落链收尾未成 host=\(settle.host) 用时=\(settle.elapsedMs)ms（链卡死，热身救场）")
        }

        // 判官：让 WebView 自己打一发登录态接口——它说活，.weibo.cn 上
        // 的票就是 SSO 铸的好票；它说死（接口正面拒绝），那就是访客票。
        // 三态纪律：st:0/超时是「没问成」（上一轮真机实证多为跨源废实验），
        // 存疑不掐——掐票只认正面回答出来的死刑，好票误掐无可挽回。
        // 自然收官时就在落地页面上原地审；链没跑成才热身救场（只救一轮，
        // 不许循环反弹）。
        var verdict: LoginProbe.JudgeVerdict
        if settle.landed {
            try? await Task.sleep(for: .milliseconds(800)) // Set-Cookie 落仓余量
            verdict = await probe.judgeInPage()
        } else {
            let first = await probe.warmUpMobile()
            verdict = first
            if verdict != .alive {
                // SSO 链可能一跳不成——再走一圈。死刑是黏的：正面拒绝的
                // 证据不因下一圈问不成就蒸发；两圈都问不成才算存疑。
                let second = await probe.warmUpMobile()
                if second == .alive {
                    verdict = .alive
                } else if first == .dead || second == .dead {
                    verdict = .dead
                } else {
                    verdict = .inconclusive
                }
            }
        }
        // 顺序纪律（三轮诊断实证的复活案）：快照必须排在掐票【之后】——
        // 旧版先 allWebCookies() 快照再掐，快照里那张死 SUB 被 harvest
        // 原样灌回罐里，掐票白掐（收割后罐内 SUB@.weibo.cn 还在就是这么来的）。
        if verdict == .dead {
            SessionStore.shared.cookieStore.cullWeiboCnTickets()
            // WebView 仓里的同名票同样掐掉，不然下次收割又把它带回来。
            if let store = probe.webView?.configuration.websiteDataStore.httpCookieStore {
                for cookie in await probe.allCookies(store)
                where (cookie.name == "SUB" || cookie.name == "SUBP")
                    && cookie.domain.lowercased().hasSuffix("weibo.cn") {
                    await withCheckedContinuation { cont in
                        store.delete(cookie) { cont.resume() }
                    }
                }
            }
            // 非持久仓后删除不再反向同步共享仓，但罐子掐第二遍仍是
            // 廉价保险：其余通道（URLSession 滚动续票）随时可能补进
            // 同名死票。
            SessionStore.shared.cookieStore.cullWeiboCnTickets()
            diag.log("login", "判官死刑：.weibo.cn 票为访客票，已掐，镜像接管真票")
        } else if verdict == .alive {
            diag.log("login", "判官开释：.weibo.cn 原生票为真")
        } else {
            diag.log("login", "判官存疑：接口未正面回答（st:0/超时/跨源），.weibo.cn 票暂不掐——无判不定罪")
        }
        // 快照在掐票后取；判死时仍然把 .weibo.cn 域的 SUB/SUBP 从快照里
        // 滤掉再收割——罐/WebView 仓都掐干净了，漏网的就剩这份内存快照
        // 自己，它是最后一道闸。
        var finalCookies = await probe.allWebCookies() ?? cookies
        if verdict == .dead {
            finalCookies = finalCookies.filter { cookie in
                !(cookie.name == "SUB" || cookie.name == "SUBP")
                    || !cookie.domain.lowercased().hasSuffix("weibo.cn")
            }
        }
        diag.log("login", "收割前指纹 [\(SessionDiagnostics.ticketFingerprints(in: finalCookies))]")
        probe.harvestToSession(cookies: finalCookies)

        // 票手抄进 .default() 仓：登录 WebView 本轮起改非持久仓（躲 ITP），
        // 网页栈直发车道（WebBridge）拿不到票就是裸奔——抄完全套会话票，
        // 桥内 fetch 才能像 Safari 一样带票出门。
        await WebBridge.shared.plantTickets(finalCookies)

        // 抓真实浏览器标识存下：登录/热身全程在真 WebKit 里跑，
        // 接口请求却用写死的假标识——风控若对不上两边指纹就拒。
        // 真机探针矩阵要靠这份真标识做对照。（本轮起 WebView 已套壳，
        // 这里抓到的是套壳后的 Safari 形状 UA。）
        if let ua = await probe.captureUserAgent() {
            UserDefaults.standard.set(ua, forKey: "weibo.liveUserAgent")
            diag.log("login", "WebView UA 已捕获 len=\(ua.count)")
        }

        isPresented = false
        onDone()
    }
}

// MARK: - WebView 探针

/// 持有 WKWebView 弱引用并负责登录检测；放在 View 层才能用 `.task` 轮询。
@MainActor
private final class LoginProbe: ObservableObject {
    weak var webView: WKWebView?
    /// 热身期间的服务端跳转链（Coordinator 喂，warmUpMobile 收尾记）。
    /// 每条是 `host/path?参数=*` 形状的打码 URL——参数值一律抹成 *，
    /// 留参数名足够看 SSO 链断在哪一跳。
    var warmupRedirects: [String] = []

    /// 最后一次导航到微博域名的 URL（登录成功跳转里常带 uid 参数）
    private(set) var lastWeiboURL: URL?

    func noteNavigation(to url: URL?) {
        guard let host = url?.host()?.lowercased() else { return }
        if Self.isLoginDestination(host) {
            lastWeiboURL = url
        }
    }

    /// 当前 WebView cookie store 里属于微博/sina 域的全部 Cookie
    func weiboCookies() async -> [HTTPCookie]? {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else { return nil }
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.getAllCookies { cont.resume(returning: $0) }
        }
        return cookies.filter { Self.isWeiboDomain($0.domain) }
    }

    /// 任意域出现 SUB 都算登录态到手——SSO 也可能把它挂 sina.com.cn。
    func hasSUB(_ cookies: [HTTPCookie]) -> Bool {
        cookies.contains { $0.name == "SUB" }
    }

    /// 收割用的全量快照：域名不过滤，SUB 挂哪个域都得带回来镜像。
    /// 双通道读：WKHTTPCookieStore.getAllCookies 在真机上会滞后半拍到数秒。
    /// 本轮起登录仓是非持久仓，不再反向同步进共享 HTTPCookieStorage——
    /// WebView 侧通道是唯一活源；共享仓的合并只为捞别的通道落下的残票。
    func allWebCookies() async -> [HTTPCookie]? {
        var merged: [String: HTTPCookie] = [:]
        if let store = webView?.configuration.websiteDataStore.httpCookieStore {
            for c in await allCookies(store) { merged[key(c)] = c }
        }
        for c in HTTPCookieStorage.shared.cookies ?? [] { merged[key(c)] = c }
        return merged.isEmpty ? nil : Array(merged.values)
    }

    private func key(_ c: HTTPCookie) -> String { "\(c.name)|\(c.domain)|\(c.path)" }

    /// WebView 的真实 User-Agent（navigator.userAgent）。
    func captureUserAgent() async -> String? {
        guard let webView else { return nil }
        return try? await withCheckedThrowingContinuation { cont in
            webView.evaluateJavaScript("navigator.userAgent") { result, error in
                if let ua = result as? String { cont.resume(returning: ua) }
                else { cont.resume(throwing: error ?? URLError(.unknown)) }
            }
        }
    }

    /// 登录成功用的收口：收割→镜像→上岸，poll 和 dismiss 共用。
    /// 返回罐里是否有 SUB（票到没到）。
    @discardableResult
    func harvestToSession(cookies: [HTTPCookie]) -> Bool {
        let session = SessionStore.shared
        let diag = SessionDiagnostics.shared
        for cookie in cookies {
            session.cookieStore.set(cookie)
        }
        // 票据可能只挂在 .weibo.com / sina——接口全打 m.weibo.cn 时
        // 不带出去，第一调就被 432 踢回，死循环。镜像到 .weibo.cn 再上岸。
        let preMirror = session.cookieStore.sessionCookieDomains
        let mirrored = session.cookieStore.mirrorSessionCookies()
        diag.log("mirror", "镜像前 [\(preMirror)] → 搬了 [\(mirrored.joined(separator: " "))]")
        diag.log("harvest", "收割 \(cookies.count) 枚，罐内票据 [\(session.cookieStore.sessionCookieDomains)]")
        if session.cookieStore.isLoggedIn {
            session.markLoggedIn(uid: extractedUID() ?? "")
            return true
        }
        diag.log("harvest", "收割后罐内仍无 SUB——全量名 [\(SessionDiagnostics.allNames(in: cookies))]")
        return false
    }

    /// 判官的三态裁决。st:0/超时/畸形是【问都没问成】（跨源 TypeError、
    /// 断网、JS 桥故障）——上一轮真机实证 st:0 多半只是页面坐在
    /// visitor/SSO 中间页上，fetch 跨源必死，与票面死活无关。
    /// 无判不定罪：掐票只认接口正面回答出来的死刑。
    enum JudgeVerdict {
        case alive        // 接口正面回答 ok=1——票在 m.weibo.cn 上是活的
        case dead         // 接口正面拒绝（ok≠1/登录墙 HTML）——票死了
        case inconclusive // st:0/超时/畸形——没问成，存疑
    }

    /// 落链收尾：检测到 SUB 时登录页自己的铸票链多半还在跑——上一轮
    /// 真机实证我们的热身导航会把它掐死在半空（-999），票只铸一半。
    /// 这里只【等】不导航：链跑完（停进 m.weibo.cn / weibo.com 树）
    /// 或中间宿主空转约 3s（链断了别傻等——但宁宽勿紧，微博的 visitor
    /// 间页用 JS 跳转，落地后空转一秒再跳是常态，急判等于又一次掐链）
    /// 或 12s 封顶，先到为准。
    func settleLoginChain() async -> (landed: Bool, host: String, elapsedMs: Int, timedOut: Bool) {
        guard webView != nil else { return (false, "∅", 0, false) }
        let start = ContinuousClock.now
        var stalledBeats = 0
        var destinationBeats = 0
        for _ in 0..<80 { // 150ms × 80 = 12s 封顶
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { break }
            guard let webView else { break }
            let host = webView.url?.host()?.lowercased() ?? ""
            if Self.isSettleDestination(host) {
                stalledBeats = 0
                if !webView.isLoading {
                    let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                    return (true, host, ms, false)
                }
                // 目的地已提交但 isLoading 长尾（信息流图片能流好几秒）：
                // host 稳定 4 拍（0.6s）不动即视链已跑完——反正收尾绝不导航，
                // 误判也无破坏，链爱在后台继续跑就跑。
                destinationBeats += 1
                if destinationBeats >= 4 {
                    let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                    return (true, host, ms, false)
                }
            } else {
                destinationBeats = 0
                if !webView.isLoading {
                    // 卡在中间宿主（passport/visitor/SSO）：连续 20 拍
                    // （约 3s）都闲着才算链死——JS 间页跳转前的空转是常态。
                    stalledBeats += 1
                    if stalledBeats >= 20 {
                        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                        return (false, host.isEmpty ? "∅" : host, ms, false)
                    }
                } else {
                    stalledBeats = 0
                }
            }
        }
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        return (false, webView?.url?.host()?.lowercased() ?? "∅", ms, true)
    }

    /// 登录链的自然终点：weibo.cn 树（passport 那一支不算——访客降格页
    /// 也是它的子域，停在那儿等于链没铸成）或 weibo.com 树。
    private static func isSettleDestination(_ host: String) -> Bool {
        if host == "passport.weibo.cn" || host.hasSuffix(".passport.weibo.cn") {
            return false
        }
        return host == "weibo.cn" || host.hasSuffix(".weibo.cn")
            || host == "weibo.com" || host.hasSuffix(".weibo.com")
    }

    /// 热身救场：登录链自己没跑完时，主动导航 m.weibo.cn 逼 SSO 铸票。
    /// weibo.com 域签的 SUB 镜像到 .weibo.cn 接口那头不认（ok=-100 秒拒），
    /// 但页面导航会走 SSO 在 .weibo.cn 域上铸原生票。
    /// 落点只认 m.weibo.cn 本身——停在 visitor/passport 中间页上时，
    /// 判官的 fetch 跨源必死（st:0），审了也是废实验。
    /// 返回三态裁决：没落上 = 问都没问成（inconclusive），不是死刑。
    @discardableResult
    func warmUpMobile() async -> JudgeVerdict {
        guard let webView else { return .inconclusive }
        webView.load(URLRequest(url: URL(string: "https://m.weibo.cn/")!))
        var landed = false
        for _ in 0..<120 { // 最多等 12s，导航完成且停在 m.weibo.cn 本身才算
            if webView.isLoading == false,
               webView.url?.host()?.lowercased() == "m.weibo.cn" {
                landed = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(800)) // Set-Cookie 落仓余量
        SessionDiagnostics.shared.log("login", "warmup \(landed ? "落在 m.weibo.cn" : "超时/未落") url=\(webView.url?.host() ?? "∅") 跳转链=[\(warmupRedirects.isEmpty ? "直落，无跳转" : warmupRedirects.joined(separator: "→"))]")
        warmupRedirects = []
        guard landed else { return .inconclusive }
        return await judgeInPage()
    }

    /// 判官实验：从 WebView 当前页面上下文里 fetch 一个登录态接口——
    /// 与 Safari 对照组最贴近的复刻。它活，票在 m.weibo.cn 上就是活的，
    /// 锅必在 app 传输层；它死，票面本身就没铸成（访客票）。
    /// 端点必须是真登录态的：getIndex 匿名也返回 ok=1（实测），
    /// 用它审判就是橡皮图章。/feed/friends 匿名实测 ok=-100，才够格。
    ///
    /// 真机实证 evaluateJavaScript 不会等 promise（上一轮直接报
    /// 「JavaScript execution returned a result of an unsupported type」）——
    /// 改走 WebKitFetch 的 token 槽轮询桥：起跳脚本的同步部分恒返回
    /// 字符串，fetch 结果写进 window 槽位，Swift 每 150ms 读一次，
    /// 读到的永远是字符串，任何系统版本都成立。裁决串必须同时带
    /// HTTP 状态与 ok 值——判决要看原始事实，不许只看一边。
    ///
    /// 页面不在 m.weibo.cn 上时 fetch 跨源必死（st:0）——落地宿主记进
    /// 裁决串，st:0 是票死还是跨源废实验，一眼可辨。
    @discardableResult
    func judgeInPage() async -> JudgeVerdict {
        guard let webView else { return .inconclusive }
        let host = webView.url?.host() ?? "∅"
        let judgeURL = URL(string: "https://m.weibo.cn/feed/friends?version=v4&count=1")!
        let raw = await WebKitFetch.eval(webView: webView, url: judgeURL, timeoutSeconds: 8)
        let verdict: String
        var outcome: JudgeVerdict = .inconclusive
        if let raw, let payload = WebKitFetch.parsePayload(raw) {
            let okDesc = payload.ok.map { String($0) } ?? "?"
            verdict = "ok:\(okDesc) st:\(payload.status) @\(host)"
            if payload.status == 0 {
                outcome = .inconclusive // JS 层就死了（跨源/断网）——没问成
            } else if payload.ok == 1 {
                outcome = .alive
            } else {
                // 接口正面回答了，答案是否：ok=-100、登录墙 HTML（ok 解析
                // 不出）都是票面被拒的正面证据。
                outcome = .dead
            }
        } else {
            verdict = (raw != nil ? "err:桥返回畸形" : "err:timeout") + " @\(host)"
        }
        SessionDiagnostics.shared.log("login", "判官 WebView 接口实测 \(verdict)")
        return outcome
    }

    /// sheet 被用户手动关掉：票已经在罐里（WebView 先落）就收割上岸，
    /// 没有就把当时罐里有什么写进诊断行——过期屏会直接显示出来。
    func handleDismiss() async {
        let all = await allWebCookies() ?? []
        if harvestToSession(cookies: all) {
            // 与 succeed 同口径：票手抄进 .default() 仓，直发车道才不裸奔。
            await WebBridge.shared.plantTickets(all)
            return
        }
        let dump = all.map { "\($0.name)@\($0.domain)" }.sorted().joined(separator: " ")
        let where_ = lastWeiboURL?.host() ?? "no-nav"
        SessionStore.shared.noteRejection(
            "dismissed@\(where_) jar=[\(dump.isEmpty ? "∅" : dump)]")
    }

    /// 清掉残留的微博域 Cookie 再载登录页——webView 还没建好时等它一下。
    /// 返回 webView 是否就绪（未就绪也会尝试 load 失败，调用方照常轮询无害）。
    @discardableResult
    func prepareFresh() async -> Bool {
        for _ in 0..<20 where webView == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let webView else { return false }
        // Safari 套壳 UA 串行落定再谈别的：原生 UA 缺 Version/x.y 与
        // Safari/604.1，是教科书级机器人特征（上一轮真机链实证 visitor
        // 端点明收 ua 参数）。套壳赶在所有载页前——代价是登录页晚出
        // 零点几秒（派生要起 Web 进程跑一发 JS），诊断轮可接受。
        await SafariUserAgent.applyOrDerive(into: webView, tag: "login")
        // app 侧罐子也要连根清：镜像克隆跨启动靠 UserDefaults 复活，
        // 不清就会把新票挡在门外（真机诊断实证的暗影病源）。
        SessionStore.shared.cookieStore.clearSessionTickets()
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let all = await allCookies(store)
        // 清微博域所有 Cookie + 任意域的会话票据残留（旧 SUB 会假登录）
        for cookie in all where Self.isWeiboDomain(cookie.domain)
            || Self.isSessionTicket(cookie) {
            await withCheckedContinuation { cont in
                store.delete(cookie) { cont.resume() }
            }
        }
        // 共享 HTTPCookieStorage 也清——历史轮次的持久仓残票、URLSession
        // 侧落票都可能躺在那里，jar 里的旧 SUB 照样骗过收割。
        for cookie in HTTPCookieStorage.shared.cookies ?? []
        where Self.isWeiboDomain(cookie.domain) || Self.isSessionTicket(cookie) {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
        webView.load(URLRequest(url: LoginWebView.loginURL))
        return true
    }

    func allCookies(_ store: WKHTTPCookieStore) async -> [HTTPCookie] {
        await withCheckedContinuation { cont in
            store.getAllCookies { cont.resume(returning: $0) }
        }
    }
    /// 从登录成功跳转的 URL 里挖 uid（?uid= / &uid=），挖不到返回 nil
    func extractedUID() -> String? {
        guard let lastWeiboURL,
              let components = URLComponents(url: lastWeiboURL, resolvingAgainstBaseURL: false)
        else { return nil }
        for key in ["uid", "id", "u"] {
            if let value = components.queryItems?.first(where: { $0.name == key })?.value,
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// 登录流程走完的落点：m.weibo.cn 或 weibo.com 域（passport.weibo.cn 不算）
    private static func isLoginDestination(_ host: String) -> Bool {
        host == "weibo.cn" || host.hasSuffix(".weibo.cn") && host != "passport.weibo.cn"
            || host == "weibo.com" || host.hasSuffix(".weibo.com")
    }

    /// weibo.cn / weibo.com / sina.com.cn 三棵域树——SUB 可能被 SSO 挂在
    /// login.sina.com.cn，漏掉它收割结果就是「整罐没 SUB」死循环。
    private static func isWeiboDomain(_ domain: String) -> Bool {
        var d = domain.lowercased()
        while d.hasPrefix(".") { d.removeFirst() }
        return d == "weibo.cn" || d.hasSuffix(".weibo.cn")
            || d == "weibo.com" || d.hasSuffix(".weibo.com")
            || d == "sina.com.cn" || d.hasSuffix(".sina.com.cn")
            || d == "sina.com" || d.hasSuffix(".sina.com")
    }

    /// 只要这些名之一出现在任意域，都算票据相关（收割/清理用）。
    private static func isSessionTicket(_ cookie: HTTPCookie) -> Bool {
        ["SUB", "SUBP", "XSRF-TOKEN", "_T_WM", "SSOLoginState", "MLOGIN",
         "SCF", "ALF", "WBPSESS", "WEIBOCN_WM", "WEIBOCN_FROM"].contains(cookie.name)
    }
}

// MARK: - WKWebView 封装

private struct LoginWebView: UIViewRepresentable {
    /// 供 LoginProbe.prepareFresh 清完 Cookie 后加载。
    static let loginURL = URL(
        string: "https://passport.weibo.cn/sso/signin?entry=miniblog&source=miniblog"
    )!

    let probe: LoginProbe

    func makeCoordinator() -> Coordinator {
        Coordinator(probe: probe)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 非持久仓躲 ITP：iOS 14 起 WKWebView 默认开智能防跟踪，专拦
        // 微博 SSO 赖以铸票的跨域跳转链——上一轮真机链条实证断在
        // visitor 降格。苹果文档：非持久仓豁免于 ITP。票反正立刻收割
        // 进自家罐子，WebView 不需要持久性。
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        probe.webView = webView
        // Safari 套壳 UA 不在这里抢跑：prepareFresh 会在载登录页【之前】
        // 串行套壳——首发请求就必须带着 Safari 形状出门，不接受赛跑。
        // 页面由 LoginProbe.prepareFresh 在清完残留 Cookie 后统一加载。
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let probe: LoginProbe
        /// 本回合所有服务端跳转的打码 URL 链——热身时 SSO 链跑没跑一目了然。
        var redirectHosts: [String] = []

        init(probe: LoginProbe) {
            self.probe = probe
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            probe.noteNavigation(to: navigationAction.request.url)
            return .allow
        }

        func webView(
            _ webView: WKWebView,
            didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
        ) {
            // 记整条跳转的打码 URL（参数名留、值抹 *）——SSO 链断在哪一
            // 跳、ticket/retcode 各是什么形状，一眼可读。注意此回调里
            // webView.url 常是跳转【源】，目标由随后的 navigationResponse
            // 日志补上（那边的宿主+状态+放票名单才是链条事实）。
            if let url = webView.url {
                let masked = Self.maskedURL(url)
                redirectHosts.append(masked)
                probe.warmupRedirects.append(masked)
            }
        }

        /// 主框架响应决策：SSO 链上每一跳的 HTTP 状态 + 这一跳放出的
        /// Set-Cookie 名单（只名@域，绝不记值）落进诊断——.weibo.cn 的票
        /// 到底谁铸的、哪一跳铸的，看这里就知道了。只记微博/sina 域树，
        /// 静态资源/CDN 不陪绑。
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            guard let http = navigationResponse.response as? HTTPURLResponse,
                  let url = http.url,
                  let host = url.host()?.lowercased(),
                  Self.isTicketChainHost(host) else { return .allow }
            var minted: [String] = []
            if let fields = http.allHeaderFields as? [String: String] {
                minted = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                    .map { "\($0.name)@\($0.domain)" }
                    .sorted()
            }
            let isRedirect = (300..<400).contains(http.statusCode)
            if !minted.isEmpty || isRedirect {
                SessionDiagnostics.shared.log("login", "\(host) \(http.statusCode) 放票=[\(minted.isEmpty ? "∅" : minted.joined(separator: " "))]")
            }
            return .allow
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            let nsError = error as NSError
            SessionDiagnostics.shared.log("login", "导航失败(预备) \(nsError.domain)/\(nsError.code)")
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: any Error
        ) {
            let nsError = error as NSError
            SessionDiagnostics.shared.log("login", "导航失败(已提交) \(nsError.domain)/\(nsError.code)")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            probe.noteNavigation(to: webView.url)
        }

        /// 打码 URL：`host/path?参数=*&参数=*`——留参数名看链条形状，
        /// 值（ticket/retcode/savestate）一个比特都不许进诊断。
        private static func maskedURL(_ url: URL) -> String {
            let host = url.host() ?? "?"
            var out = host + url.path
            if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               !items.isEmpty {
                out += "?" + items.map { "\($0.name)=*" }.joined(separator: "&")
            }
            return out
        }

        /// SSO 链会经过的域树：weibo.cn / weibo.com / sina.com.cn / sina.com。
        /// 响应日志只对这些域记，CDN/静态资源不陪绑。
        private static func isTicketChainHost(_ host: String) -> Bool {
            host == "weibo.cn" || host.hasSuffix(".weibo.cn")
                || host == "weibo.com" || host.hasSuffix(".weibo.com")
                || host == "sina.com.cn" || host.hasSuffix(".sina.com.cn")
                || host == "sina.com" || host.hasSuffix(".sina.com")
        }
    }
}
