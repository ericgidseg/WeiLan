import Combine
import Foundation
import OSLog

/// 私信会话列表（屏 15）+ 聊天页（屏 16）。
///
/// 已读语义（api 层没有「标记已读」接口）：
/// `lastOpenedAt[conversationID]` 存在 UserDefaults；行红点 =
/// `unread > 0 且 createdAt > 上次打开`。打开会话时调 `markOpened`。
/// 一期只做文本发送；图消息在气泡里降级为链接（模型层 `isImage`）。
@MainActor
final class DMStore: ObservableObject {

    @Published private(set) var conversations: [DMConversation] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var reachedEnd = false
    @Published private(set) var loaded = false
    @Published var error: WeiboError?

    private let api: WeiboApi
    private var page = 1
    private let openedKey = "weibo.dm.lastOpened.v1"
    private var lastOpenedAt: [String: Date]
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "DMStore")

    init(api: WeiboApi = .shared) {
        self.api = api
        let raw = UserDefaults.standard.dictionary(forKey: openedKey) as? [String: Double] ?? [:]
        lastOpenedAt = raw.mapValues(Date.init(timeIntervalSince1970:))
    }

    /// 该行有没有红点（本地已读 + 服务端 unread 共同判定）。
    func hasUnread(_ c: DMConversation) -> Bool {
        guard c.unread > 0 else { return false }
        if let opened = lastOpenedAt[c.id], let at = c.createdAt, at <= opened {
            return false
        }
        return true
    }

    /// 打开会话 → 记已读时间戳。
    func markOpened(_ id: String) {
        lastOpenedAt[id] = Date()
        let serializable = lastOpenedAt.mapValues { $0.timeIntervalSince1970 }
        UserDefaults.standard.set(serializable, forKey: openedKey)
    }

    /// 列表刷新通知层：`NotificationStore` 清 dm 红点。
    var unreadTotal: Int {
        conversations.filter { hasUnread($0) }.count
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        error = nil
        #if DEBUG
        // 假数据复核：3 单聊 + 1 群聊，翻一页到底。
        if DebugFixtures.enabled {
            conversations = DebugFixtures.conversations()
            page = 1
            reachedEnd = true
            loaded = true
            return
        }
        #endif
        do {
            let result = try await api.dmConversations(page: 1)
            conversations = result.payload
            page = 1
            reachedEnd = result.nextCursor == nil || result.payload.isEmpty
            loaded = true
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, !reachedEnd else { return }
        #if DEBUG
        // 假数据复核：refresh 已置 reachedEnd，这里兜底防越级。
        if DebugFixtures.enabled { reachedEnd = true; return }
        #endif
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let result = try await api.dmConversations(page: page + 1)
            let known = Set(conversations.map(\.id))
            conversations.append(contentsOf: result.payload.filter { !known.contains($0.id) })
            page += 1
            reachedEnd = result.nextCursor == nil || result.payload.isEmpty
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    private func handle(_ error: WeiboError) {

        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("dmConversations failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}

/// 一个聊天页（屏 16）。`msgs` api 端最新在前，这里内部统一转
/// `messages` 最旧在前（view 直接铺，最新在底）。
@MainActor
final class DMChatStore: ObservableObject {

    @Published private(set) var messages: [DMMessage] = []
    /// `data.users` 表：气泡头像/名从这里补（消息本体常不内嵌 user）。
    @Published private(set) var users: [String: WeiboUser] = [:]
    @Published private(set) var peer: WeiboUser?
    @Published private(set) var lastReadMID: String?
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingEarlier = false
    @Published private(set) var reachedEnd = false
    @Published private(set) var isSending = false
    @Published var error: WeiboError?
    /// 发送失败一句 toast（`sendError` 置 true，view 显文案）。
    @Published var sendFailed = false

    let uid: String?
    /// 群聊会话传这个；与 `uid` 二选一（对话行给的 `scheme` 拆出来的）。
    let gid: String?
    /// 群聊标题（`data.title`）；单聊恒 nil，view 用 peer 名。
    @Published private(set) var title: String?
    private let api: WeiboApi
    private var newestID: String?
    private var oldestID: String?
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "DMChatStore")

    /// 单聊传 `uid`，群聊传 `gid`。
    init(uid: String? = nil, gid: String? = nil, api: WeiboApi = .shared) {
        self.uid = uid
        self.gid = gid
        self.api = api
    }

    /// 从会话列表行开一个聊天页。
    convenience init(conversation: DMConversation) {
        self.init(uid: conversation.gid == nil ? conversation.id : nil,
                  gid: conversation.gid)
    }

    /// 第一页：拉最近 20 条（翻成旧→新顺序铺）。
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        error = nil
        #if DEBUG
        // 假数据复核：单聊 peer 表 + 双向气泡；群聊多 sender + 群名。
        if DebugFixtures.enabled {
            apply(page: DebugFixtures.chatPage(uid: uid, gid: gid), mode: .replace)
            return
        }
        #endif
        do {
            let result = try await api.dmHistory(uid: uid, gid: gid)
            apply(page: result, mode: .replace)
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 顶部加载更早一页。
    func loadEarlier() async {
        guard !isLoadingEarlier, !reachedEnd, let oldestID else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        #if DEBUG
        // 假数据复核：prepend 一页老消息然后到头（顶部转菊花不跳位）。
        if DebugFixtures.enabled {
            apply(page: DebugFixtures.earlierChatPage(uid: uid, gid: gid), mode: .prepend)
            reachedEnd = true
            return
        }
        #endif
        do {
            let result = try await api.dmHistory(uid: uid, gid: gid, maxId: oldestID)
            apply(page: result, mode: .prepend)
            if result.messages.isEmpty { reachedEnd = true }
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 拉增量（回前台/轮询调用）。`since_id + is_continuous=1`。
    func fetchNewer() async {
        guard let newestID else { return }
        #if DEBUG
        // 假数据复核：无增量流，静默返回。
        if DebugFixtures.enabled { return }
        #endif
        do {
            let result = try await api.dmHistory(uid: uid, gid: gid, sinceId: newestID)
            apply(page: result, mode: .append)
        } catch { /* 增量失败静默 */ }
    }

    /// 发一条文字；成功后 api 回的新消息直接 append，省一次重拉。
    /// 失败置 `sendFailed`（view toast），不丢输入框的草稿。
    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }
        isSending = true
        defer { isSending = false }
        #if DEBUG
        // 假数据复核：本地回执直接 append；WEILAN_FAILSEND=1 摆失败态。
        if DebugFixtures.enabled {
            if ProcessInfo.processInfo.environment["WEILAN_FAILSEND"] == "1" {
                sendFailed = true
            } else if let sent = DebugFixtures.sentDM(
                text: trimmed, recipient: gid ?? uid) {
                appendLocal(sent)
                sendFailed = false
            }
            return
        }
        #endif
        do {
            if let sent = try await api.dmSend(uid: uid, gid: gid, content: trimmed) {
                appendLocal(sent)
            } else {
                // 回包没带回执——增量拉一手兜底。
                await fetchNewer()
            }
            sendFailed = false
        } catch let e as WeiboError {
            sendFailed = true
            handle(e)
        } catch {
            sendFailed = true
            handle(.transport(error.localizedDescription))
        }
    }

    private enum Mode { case replace, prepend, append }

    private func apply(page: WeiboApi.DMChatPage, mode: Mode) {
        users.merge(page.users) { _, new in new }
        if peer == nil, let uid { peer = page.users[uid] }
        if let t = page.title { title = t }
        if let mid = page.lastReadMID { lastReadMID = mid }
        // api 新→旧；内部 旧→新。
        let ordered = page.messages.reversed()
        let known = Set(messages.map(\.id))
        let fresh = ordered.filter { !known.contains($0.id) }
        switch mode {
        case .replace: messages = Array(ordered)
        case .prepend: messages.insert(contentsOf: fresh, at: 0)
        case .append: messages.append(contentsOf: fresh)
        }
        newestID = messages.last?.id ?? newestID
        oldestID = messages.first?.id ?? oldestID
    }

    private func appendLocal(_ message: DMMessage) {
        guard !messages.contains(where: { $0.id == message.id }) else { return }
        messages.append(message)
        newestID = message.id
    }

    private func handle(_ error: WeiboError) {

        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("dm failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}
