import Combine
import Foundation

/// Login-state hub for 微澜.
///
/// Contract with the login UI (@developerr's `LoginView`): after the WebView
/// harvest lands `SUB` in `cookieStore`, call `markLoggedIn(uid:)`; when a
/// 432 / `ok=-100` response means the session died, stores call
/// `handleNeedsLogin()` and the UI re-presents login.
@MainActor
final class SessionStore: ObservableObject, @unchecked Sendable {

    /// Shared session. `nonisolated` on purpose: `WeiboImageLoader` reaches
    /// `SessionStore.shared.cookieStore` synchronously from off-main code,
    /// so the reference itself must be safe to touch without an actor hop.
    /// State mutations still only happen on @MainActor.
    nonisolated static let shared = SessionStore()

    enum State: Hashable {
        /// No SUB cookie — either never logged in or signed out.
        case loggedOut
        /// SUB present.
        case loggedIn
        /// Had login, server now rejects it (432 / ok=-100).
        case needsLogin
    }

    /// The cookie jar. `nonisolated` so the image/network layers can grab it
    /// without an actor hop; CookieStore is internally locked.
    nonisolated let cookieStore: CookieStore

    /// Seeded `.loggedOut` so the `nonisolated init` doesn't touch MainActor
    /// storage; `init` hops once to `refreshFromCookies()` for the real value.
    @Published private(set) var state: State = .loggedOut
    /// Weibo uid captured at `markLoggedIn`, if the caller had one.
    /// v1.7：持久化到 UserDefaults——登录跳转里常挖不到 uid（diag6 实证
    /// `uid=∅`），但「我的」屏和个人主页全指着它。`resolveUIDIfNeeded`
    /// 从服务端把它捞回来（/api/config 扫描 → 桌面首页 $CONFIG 兜底），
    /// 捞到即持久，冷启动直接读档。
    @Published private(set) var uid: String?

    private static let persistedUIDKey = "wl.uid"
    /// uid 找回在飞闩——多个入口同时触发只发一探。
    private var uidProbeInFlight = false
    /// 最近一次被服务端拒的诊断行（响应码 + 请求 + 带出的 Cookie 名），
    /// 登录过期页展示——真机没法看 log，这行字就是打点。
    @Published private(set) var lastRejection: String?

    /// 用户主动登出后置位：罐里就算还有（或后到）票也不再算登录，
    /// 直到下一次 markLoggedIn。
    private var signedOut = false

    var isLoggedIn: Bool {
        state == .loggedIn || (!signedOut && state != .needsLogin && cookieStore.isLoggedIn)
    }

    /// DI-friendly init; `shared` uses the shared jar. `nonisolated` so the
    /// `nonisolated static let shared` initializer can run it off-actor — it
    /// only seeds value-type state from the (internally locked) CookieStore.
    nonisolated init(cookieStore: CookieStore = .shared) {
        self.cookieStore = cookieStore
        Task { [self] in await self.refreshFromCookies() }
    }

    /// Re-derive `state` from the cookie jar — first hop after `init`, and
    /// safe to call again any time cookies may have changed out-of-band.
    private func refreshFromCookies() {
        if !signedOut, cookieStore.isLoggedIn, state != .loggedIn { state = .loggedIn }
        // 冷启动读档：uid 持久化过就直接有，没有就静默捞（在飞闩防重）。
        if state == .loggedIn {
            if uid == nil {
                uid = UserDefaults.standard.string(forKey: Self.persistedUIDKey)
            }
            resolveUIDIfNeeded()
        }
    }

    /// uid 缺失时从服务端捞回（v1.7）。调用点：markLoggedIn / 冷启动读档后。
    /// 幂等 + 在飞闩；失败静默——下次触发再来，探路全部进诊断。
    func resolveUIDIfNeeded() {
        guard uid == nil || uid?.isEmpty == true else { return }
        guard !uidProbeInFlight else { return }
        uidProbeInFlight = true
        Task {
            defer { uidProbeInFlight = false }
            if let found = try? await WeiboApi.shared.fetchUID(), !found.isEmpty {
                self.uid = found
                UserDefaults.standard.set(found, forKey: Self.persistedUIDKey)
                SessionDiagnostics.shared.log("state", "uid 捞回 \(found)")
            }
        }
    }

    /// 带外路径（登录页被手动关掉但票已进罐、Set-Cookie 后达）把
    /// needsLogin/loggedOut 拉回 loggedIn——之前只有 init 跑一次，
    /// 票晚到就永远卡 needsLogin。
    func refresh() { refreshFromCookies() }

    /// Login flow harvested the cookies — flip to logged-in.
    /// `uid` is optional: `LoginView` usually doesn't have it and passes nil.
    func markLoggedIn(uid: String?) {
        signedOut = false
        // 挖不到（空串/nil）时保留已持久的 uid——新登录换号的边角：票是新
        // 票的、uid 是旧号的话 resolve 出来的也是新号的，这里先读档兜底。
        let fallback = UserDefaults.standard.string(forKey: Self.persistedUIDKey)
        if let uid, !uid.isEmpty {
            self.uid = uid
            UserDefaults.standard.set(uid, forKey: Self.persistedUIDKey)
        } else {
            self.uid = fallback
        }
        lastRejection = nil
        // 登录前匿名期的被拒快照作废——下次被拒才是登录后的真病灶。
        SessionDiagnostics.shared.resetFirstRejection()
        SessionDiagnostics.shared.log("state", "markLoggedIn uid=\(self.uid?.isEmpty == false ? self.uid! : "∅")")
        state = .loggedIn
        resolveUIDIfNeeded()
    }

    /// WeiboApi 每次把响应当成 needsLogin 前记一笔：状态码/ok 值、
    /// 请求路径、实际带出的 Cookie 名。非 MainActor 调进来就跳过去。
    nonisolated func noteRejection(_ detail: String) {
        Task { @MainActor in self.lastRejection = detail }
    }

    /// A request came back 432 / `ok=-100` while we thought we were logged in.
    /// Idempotent; the UI presents the「登录过期了」state on `.needsLogin`.
    ///
    /// 只翻状态，绝不动票。旧版按「上次发出去的 Cookie 名」跨域清票——
    /// 一份名单里的 SUB/SUBP/XSRF 在所有域上一起陪葬（含 weibo.com 上
    /// SSO 铸的原生好票），一次被拒就把本来活着的登录态杀穿，这是
    /// 「信息流刚出来瞬间弹过期」的病根。现在：票留在罐里，真要重登时
    /// prepareFresh 会连根清；镜像过的票就算死了也只是没效，无害。
    /// 自愈也不需要了——收割路径本来就镜像，票活着的误拒由用户重试
    /// 自然恢复（下一调成功），不值得为它在过期屏上开复活后门。
    func handleNeedsLogin() {
        // 用户已主动登出：在飞的旧请求被拒不能把他拽回「登录过期」屏。
        guard !signedOut else {
            SessionDiagnostics.shared.log("state", "needsLogin 被 signedOut 闩拦下")
            return
        }
        if state == .loggedOut || state == .loggedIn {
            SessionDiagnostics.shared.log("state", "\(state) → needsLogin（过期屏即出）")
            state = .needsLogin
        }
    }

    /// Clear all managed cookies and return to logged-out. Cookie deletion
    /// happens inside CookieStore; the WKWebView's own store is cleaned by
    /// the login view layer.
    func signOut() {
        signedOut = true
        cookieStore.clearAll()
        // WKWebView 默认 store 是另一套仓——登录页写进去的票不清，
        // 下次登录轮询/收割会被旧票假登录。
        cookieStore.purgeWebKitCookies()
        lastRejection = nil
        uid = nil
        UserDefaults.standard.removeObject(forKey: Self.persistedUIDKey)
        state = .loggedOut
    }
}
