import Combine
import Foundation
import OSLog

/// 消息中心（屏 14）：评论 | 提到我的 | 赞 | 通知 四段 + 私信入口未读。
///
/// - `counts` 是 navbar `tray.full` 角标和各行红点共同的数据源：
///   `load()` 拉一次，`markRead(_:)` 在进段时本地清零。
/// - 「提到我的」是 mentionPost + mentionComment 两条流的合并：
///   第一页两边并发拉、按时间排序；翻页两边各进一页（合并流没法拿
///   单游标——多拉一点比漏一条强，refresh 时会去重）。
/// - `notice` 段的端点未经真机核验（REVIEW）：挂了走空态，不挡其他段。
@MainActor
final class NotificationStore: ObservableObject {

    /// 屏 14 的四段（不是 NotificationKind——mention 是两段合一）。
    enum Segment: String, CaseIterable, Sendable {
        case comment, mention, like, notice
    }

    @Published private(set) var items: [WeiboNotification] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var reachedEnd = false
    @Published var segment: Segment = .comment
    @Published private(set) var counts = UnreadCounts()
    @Published private(set) var countsLoaded = false
    @Published var error: WeiboError?

    private let api: WeiboApi
    /// 合并段各持一条游标。
    private var cursors: [NotificationKind: String?] = [:]
    /// 一条流回包里见过 = nil 之后不再拉（reachedEnd 半段判定）。
    private var streamEnd: Set<NotificationKind> = []
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "NotificationStore")

    init(api: WeiboApi = .shared) {
        self.api = api
    }

    /// 在飞的查数任务与最近一次查完的时刻——合并并发/重复触发用。
    private var countsTask: Task<Void, Never>?
    private var lastCountsAt: ContinuousClock.Instant?
    /// 最小轮询间隔。真机实证（2026-11-26 诊断）：进消息页→tab→
    /// 返回三条生命周期事件一叠加，一秒内能连发四五发，秒级频率
    /// 会触发风控。角标是装饰，60s 足够。
    private static let countsMinInterval: Duration = .seconds(60)

    /// 未读数（navbar 角标也读这）。调用方很多（进 feed、回前台、进
    /// 消息页、退私信、下拉刷新），全部走这一个合并入口：
    /// - 有一发在飞：等它，不再发——同刻的重复触发本来就想要同一个答案；
    /// - 距上次查完不到 60s：直接返回——角标是装饰，别拿寿命换新鲜；
    /// - 失败不重置时钟以外的状态（静默吞错的理由原注释不变）。
    /// `force` 只给下拉刷新——用户明着要的，但仍在飞的那发照等不误。
    func refreshCounts(force: Bool = false) async {
        #if DEBUG
        // 假数据复核：角标直接摆 fixture（总和 >99 验 `99+`）。
        if DebugFixtures.enabled {
            counts = DebugFixtures.unreadCounts()
            countsLoaded = true
            return
        }
        #endif
        if !force, let last = lastCountsAt,
           ContinuousClock.now - last < Self.countsMinInterval {
            return
        }
        if let inFlight = countsTask {
            await inFlight.value
            return
        }
        let task = Task { [api] in
            do {
                let fresh = try await api.unreadCounts()
                self.counts = fresh
                self.countsLoaded = true
            } catch {
                // 未读数无论如何不动会话状态。三条理由：①角标是装饰，
                // 带不到就当没有；②remind 这条是装饰性端点、风控比
                // m.weibo.cn 主端点严，票活着也可能被拒——不能拿装饰性
                // 端点的拒绝处决整个登录态；③任务被页面销毁取消（-999）
                // 时更什么都没有发生。真拒因 performEnvelope 已写进
                // lastRejection，诊断不丢。票真死了，时间线自己会翻过期。
            }
            self.lastCountsAt = .now
            self.countsTask = nil
        }
        countsTask = task
        await task.value
    }

    /// 当前段第一页。
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        items = []
        cursors = [:]
        streamEnd = []
        error = nil
        #if DEBUG
        // 假数据复核：mention 段两条流各回一段，与真接口一一对应。
        if DebugFixtures.enabled {
            for kind in kinds(for: segment) {
                merge(DebugFixtures.notifications(for: kind))
                streamEnd.insert(kind)
            }
            sortItems()
            updateReachedEnd()
            return
        }
        #endif
        for kind in kinds(for: segment) {
            do {
                let page = try await api.notifications(kind: kind, maxId: nil)
                merge(page.payload)
                cursors[kind] = page.nextCursor
                if page.nextCursor == nil || page.payload.isEmpty { streamEnd.insert(kind) }
            } catch let e as WeiboError where kind == .notice && segment == .notice {
                // 候选端点核验前：挂了就当没内容，不弹错。
                streamEnd.insert(kind)
                logger.info("notice stream empty/failed: \(e.errorDescription ?? "?")")
            } catch let e as WeiboError {
                handle(e)
            } catch {
                handle(.transport(error.localizedDescription))
            }
        }
        sortItems()
        updateReachedEnd()
    }

    /// 当前段下一页。mention 段两条流各拉一页。
    func loadMore() async {
        guard !isLoading, !isLoadingMore, !reachedEnd else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        for kind in kinds(for: segment) where !streamEnd.contains(kind) {
            do {
                let page = try await api.notifications(kind: kind, maxId: cursors[kind] ?? nil)
                merge(page.payload)
                cursors[kind] = page.nextCursor
                if page.nextCursor == nil || page.payload.isEmpty { streamEnd.insert(kind) }
            } catch let e as WeiboError {
                handle(e)
            } catch {
                handle(.transport(error.localizedDescription))
            }
        }
        sortItems()
        updateReachedEnd()
    }

    /// 进段即清未读（§18.1）：本地先清零，服务端 best-effort。
    func markRead(_ segment: Segment) {
        let types: [String]
        switch segment {
        case .comment: counts.comment = 0; types = ["cmt"]
        case .mention:
            counts.mentionPost = 0
            counts.mentionComment = 0
            types = ["mention_status", "mention_cmt"]
        case .like: counts.like = 0; types = ["attitude"]
        case .notice: counts.notice = 0; types = ["notice", "msgbox"]
        }
        #if DEBUG
        // 假数据复核：真接口不清，写假服务端 counts 让角标可复核。
        if DebugFixtures.enabled {
            DebugFixtures.clearUnread(segment)
            return
        }
        #endif
        for type in types {
            Task { await api.clearUnread(type) }
        }
    }

    /// 私信入口点的红点：打开会话列表时清。
    func markDMRead() {
        counts.dm = 0
        #if DEBUG
        if DebugFixtures.enabled { DebugFixtures.clearDM() }
        #endif
    }

    private func kinds(for segment: Segment) -> [NotificationKind] {
        switch segment {
        case .comment: return [.comment]
        case .mention: return [.mentionPost, .mentionComment]
        case .like: return [.like]
        case .notice: return [.notice]
        }
    }

    private func merge(_ new: [WeiboNotification]) {
        let known = Set(items.map(\.id))
        items.append(contentsOf: new.filter { !known.contains($0.id) })
    }

    private func sortItems() {
        items.sort { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    private func updateReachedEnd() {
        let kinds = kinds(for: segment)
        reachedEnd = kinds.allSatisfy { streamEnd.contains($0) }
    }

    private func handle(_ error: WeiboError) {

        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("notifications failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}
