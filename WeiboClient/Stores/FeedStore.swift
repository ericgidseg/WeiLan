import Combine
import Foundation
import OSLog

/// Timeline store: paged `[WeiboPost]` behind `friendsTimeline`.
/// All state mutations happen on @MainActor so the view can observe directly.
@MainActor
final class FeedStore: ObservableObject {

    /// 首页「关注」列表刷新合并结果（纯数据结构，便于单测）。
    struct RefreshMergeResult: Sendable {
        let posts: [WeiboPost]
        let targetAnchorID: String?
        let insertedAboveCount: Int
        let keptExistingTail: Bool
    }

    /// 每次刷新落定后的锚点通知事件，供 FeedView 精确恢复或回到顶部。
    struct RefreshEvent: Equatable {
        let serial: Int
        let strategy: WLRefreshPosition
        let targetAnchorID: String?
        let insertedAboveCount: Int
    }

    @Published private(set) var posts: [WeiboPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var reachedEnd = false
    @Published var error: WeiboError?
    /// Set when the API answered needsLogin — ContentView shows the
    /// 「登录过期了」state and SessionStore is notified.
    @Published var needsLogin = false
    /// 「保留阅读位置」模式下插入在当前阅读位置上方的新微博条数；>0 时顶栏下方出浮标提示。
    @Published private(set) var newPostsAboveCount = 0
    /// 每次关注流刷新完成递增发出的定位事件（驱动 FeedView 保位或回顶）。
    @Published private(set) var lastRefreshEvent: RefreshEvent?

    /// 当前关注流顶部可见帖 ID（非 @Published，滚动中同步写入不触发重绘）。
    var activeAnchorID: String?

    private let api: WeiboApi
    private var nextCursor: String?
    private var refreshSerial = 0
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "FeedStore")
    /// 在飞刷新任务——2026-11-27 冷启动空态根因修复：`.task(id: session.state)`
    /// 在登录态翻转（loggedOut→loggedIn）时会【掐掉】进行中的首次刷新任务，
    /// 被掐的任务走 transport(cancelled) 静默吞掉；而补位的第二发又撞上
    /// isLoading=true 直接放弃——两发落空、零报错，首屏永远停在空态。
    /// 修法：刷新一律放进不受调用方生命周期约束的独立任务里跑到底；
    /// 并发调用不再「看到在跑就放弃」，而是【加入】同一个在飞任务，
    /// 其结果大家共享——被掐/补位/下拉重叠全部退化成同一发，必然有终态。
    private var inFlightRefresh: Task<Void, Never>?

    init(api: WeiboApi = .shared) {
        self.api = api
        // 登录态启动先回填 SwiftData 缓存，接口慢/离线也有东西看（spec §12）。
        // v1.2 没有访客态——缓存是登录账号自己的东西，登出/未登录不读。
        if SessionStore.shared.isLoggedIn {
            posts = CacheStore.shared.posts()
        }
        #if DEBUG
        if DebugFixtures.enabled {
            // 首帧即结果态（同 HotStore.init）；refresh 里同一份假数据再覆一遍。
            posts = DebugFixtures.timelinePosts()
        }
        #endif
    }

    /// 登录态切换后清掉内存里的旧流（signOut / 重新登录），下次
    /// `refresh` 全新拉。公开 API 不变，仅内部接线用。
    func reset() {
        posts = []
        error = nil
        nextCursor = nil
        reachedEnd = false
        needsLogin = false
        newPostsAboveCount = 0
        lastRefreshEvent = nil
        activeAnchorID = nil
        #if DEBUG
        // 假数据复核：登录态翻转的 reset 和 refresh 的先后不保证——
        // 空了就没东西看，这里和 init 一样直接把假流填回来。
        if DebugFixtures.enabled {
            posts = DebugFixtures.timelinePosts()
            reachedEnd = true
        }
        #endif
    }

    /// 滚动过程中记录当前顶部可见帖 ID，并在用户上滑进入新微博时同步消减浮标计数。
    func noteVisibleAnchor(_ postID: String?) {
        activeAnchorID = postID
        guard newPostsAboveCount > 0, let postID else { return }
        if let idx = posts.firstIndex(where: { $0.id == postID }) {
            if idx == 0 {
                newPostsAboveCount = 0
            } else if idx < newPostsAboveCount {
                newPostsAboveCount = idx
            }
        }
    }

    /// 清除「上方有新微博」浮标（用户点击跳顶或主动回顶时调）。
    func clearNewPostsBanner() {
        if newPostsAboveCount != 0 {
            newPostsAboveCount = 0
        }
    }

    /// Pull-to-refresh / first load.
    /// - Parameter anchorID: 调用方传入的当前阅读锚点；nil 时自动读取 `activeAnchorID`。
    /// - Parameter forceJumpToTop: 发博成功等明确需要看顶部的场景传 true。
    /// 并发纪律见 `inFlightRefresh` 头注：加入在飞任务而非放弃。
    func refresh(anchorID: String? = nil, forceJumpToTop: Bool = false) async {
        if let inFlight = inFlightRefresh {
            await inFlight.value
            return
        }
        let capturedAnchor = anchorID ?? activeAnchorID ?? posts.first?.id
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh(anchorID: capturedAnchor, forceJumpToTop: forceJumpToTop)
        }
        inFlightRefresh = task
        await task.value
        inFlightRefresh = nil
    }

    /// 真正的刷新体——永远在独立任务里跑完，与调用方任务的取消无关。
    private func performRefresh(anchorID: String?, forceJumpToTop: Bool) async {
        isLoading = true
        defer { isLoading = false }
        error = nil

        let strategy: WLRefreshPosition = forceJumpToTop ? .jumpToTop : WLSettings.refreshPosition
        let previousNextCursor = nextCursor
        let previousReachedEnd = reachedEnd

        #if DEBUG
        if DebugFixtures.enabled {
            // 假数据复核：不碰网络、不写缓存（persist 会污染真数据）。
            let fresh = DebugFixtures.timelinePosts()
            let merge = Self.mergeRefreshedPosts(
                fresh: fresh, existing: posts, anchorID: anchorID, strategy: strategy
            )
            posts = merge.posts
            reachedEnd = true
            needsLogin = false
            emitRefreshEvent(strategy: strategy, merge: merge)
            return
        }
        #endif

        // 登出后兜底触发的 refresh（state 翻转 → refreshIfNeeded）不再
        // 发请求——打过去就是 ok=-100，把「已退出」拽成「登录过期」屏。
        guard SessionStore.shared.isLoggedIn else { return }

        do {
            let page = try await api.friendsTimeline(cursor: nil)
            let merge = Self.mergeRefreshedPosts(
                fresh: page.payload,
                existing: posts,
                anchorID: anchorID,
                strategy: strategy
            )
            posts = merge.posts
            if merge.keptExistingTail, previousNextCursor != nil || previousReachedEnd {
                nextCursor = previousNextCursor
                reachedEnd = previousReachedEnd
            } else {
                nextCursor = page.nextCursor
                reachedEnd = page.nextCursor == nil
            }
            needsLogin = false
            emitRefreshEvent(strategy: strategy, merge: merge)
            CacheStore.shared.persist(api.lastTimelineMblogs)
        } catch let error as WeiboError {
            handle(error)
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    private func emitRefreshEvent(strategy: WLRefreshPosition, merge: RefreshMergeResult) {
        switch strategy {
        case .jumpToTop:
            newPostsAboveCount = 0
        case .keepReading:
            if merge.insertedAboveCount > 0 {
                let anchorIndex = merge.targetAnchorID.flatMap { id in
                    posts.firstIndex(where: { $0.id == id })
                } ?? merge.insertedAboveCount
                newPostsAboveCount = min(anchorIndex, newPostsAboveCount + merge.insertedAboveCount)
            }
        }
        refreshSerial += 1
        lastRefreshEvent = RefreshEvent(
            serial: refreshSerial,
            strategy: strategy,
            targetAnchorID: merge.targetAnchorID,
            insertedAboveCount: merge.insertedAboveCount
        )
    }

    /// 纯合并函数：根据「首页刷新后的位置」策略决定新旧列表合并方式与目标锚点。
    /// - `.jumpToTop`：直接使用最新一页并回到首条；
    /// - `.keepReading`：新帖置顶、重叠帖用最新服务端数据更新、保留已翻出的旧尾帖，
    ///   并尽量维持用户当前阅读锚点 `anchorID` 不变，返回插入在其上方的新帖数量。
    static func mergeRefreshedPosts(
        fresh: [WeiboPost],
        existing: [WeiboPost],
        anchorID: String?,
        strategy: WLRefreshPosition,
        maxCount: Int = 300
    ) -> RefreshMergeResult {
        if strategy == .jumpToTop || existing.isEmpty {
            return RefreshMergeResult(
                posts: fresh,
                targetAnchorID: fresh.first?.id,
                insertedAboveCount: 0,
                keptExistingTail: false
            )
        }
        if fresh.isEmpty {
            return RefreshMergeResult(
                posts: existing,
                targetAnchorID: anchorID ?? existing.first?.id,
                insertedAboveCount: 0,
                keptExistingTail: true
            )
        }

        let effectiveAnchor: String? = {
            if let anchorID, existing.contains(where: { $0.id == anchorID }) {
                return anchorID
            }
            return existing.first?.id
        }()
        let oldAnchorIndex = effectiveAnchor.flatMap { id in
            existing.firstIndex(where: { $0.id == id })
        } ?? 0

        var seenFresh = Set<String>()
        seenFresh.reserveCapacity(fresh.count)
        var merged: [WeiboPost] = []
        merged.reserveCapacity(min(maxCount, fresh.count + existing.count))
        for post in fresh where seenFresh.insert(post.id).inserted {
            merged.append(post)
        }

        var keptTail = false
        for post in existing where !seenFresh.contains(post.id) {
            merged.append(post)
            keptTail = true
        }

        if merged.count > maxCount {
            let anchorIdx = effectiveAnchor.flatMap { id in
                merged.firstIndex(where: { $0.id == id })
            } ?? 0
            let limit = max(maxCount, anchorIdx + 1)
            if merged.count > limit {
                merged = Array(merged.prefix(limit))
            }
        }

        if let anchor = effectiveAnchor,
           let newAnchorIndex = merged.firstIndex(where: { $0.id == anchor }) {
            return RefreshMergeResult(
                posts: merged,
                targetAnchorID: anchor,
                insertedAboveCount: max(0, newAnchorIndex - oldAnchorIndex),
                keptExistingTail: keptTail
            )
        }
        return RefreshMergeResult(
            posts: merged,
            targetAnchorID: merged.first?.id,
            insertedAboveCount: 0,
            keptExistingTail: keptTail
        )
    }

    /// Bottom-of-list trigger. Dedupes by id — the feed occasionally repeats
    /// a card across page boundaries.
    func loadMore() async {
        guard !isLoading, !isLoadingMore, !reachedEnd, nextCursor != nil else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let page = try await api.friendsTimeline(cursor: nextCursor)
            let known = Set(posts.map(\.id))
            let fresh = page.payload.filter { !known.contains($0.id) }
            posts.append(contentsOf: fresh)
            // A page with zero new items means we walked in a circle → stop.
            nextCursor = page.nextCursor
            reachedEnd = page.nextCursor == nil || fresh.isEmpty
        } catch let error as WeiboError {
            handle(error)
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    // MARK: - 写侧（§17）

    /// 卡片点赞/取消赞（乐观更新，失败回滚）。返回成败给 view 决定要不要
    /// 弹 `没赞上。`——写失败不进 feed.error（那会误触顶部缓存条）。
    @discardableResult
    func toggleLike(_ post: WeiboPost) async -> Bool {
        guard let i = posts.firstIndex(where: { $0.id == post.id }) else { return false }
        let target = !posts[i].liked
        posts[i].liked = target
        posts[i].attitudesCount = max(0, posts[i].attitudesCount + (target ? 1 : -1))
        #if DEBUG
        if DebugFixtures.enabled { return true }
        #endif
        do {
            try await api.like(id: post.id, on: target)
            return true
        } catch let e as WeiboError {
            if let idx = posts.firstIndex(where: { $0.id == post.id }) {
                posts[idx].liked = !target
                posts[idx].attitudesCount = max(0, posts[idx].attitudesCount + (target ? -1 : 1))
            }
            handleWriteError(e)
            return false
        } catch {
            if let idx = posts.firstIndex(where: { $0.id == post.id }) {
                posts[idx].liked = !target
                posts[idx].attitudesCount = max(0, posts[idx].attitudesCount + (target ? -1 : 1))
            }
            return false
        }
    }

    /// 操作条转发（§17.2）：成功后转发数本地 +1。返回成败给 view 弹 toast。
    @discardableResult
    func repost(_ post: WeiboPost) async -> Bool {
        #if DEBUG
        if DebugFixtures.enabled {
            applyRepost(id: post.id)
            return true
        }
        #endif
        do {
            try await api.repost(id: post.id, mid: post.mid)
            applyRepost(id: post.id)
            return true
        } catch let e as WeiboError {
            handleWriteError(e)
            return false
        } catch {
            return false
        }
    }

    /// 详情页/外部回写：别处赞过的状态同步进列表（详情回来不用重拉）。
    func applyLike(id: String, liked: Bool, attitudes: Int) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].liked = liked
        posts[i].attitudesCount = attitudes
    }

    /// 乐观转发：成功转发数 +1（平台没有「已转发」态可回读）。
    func applyRepost(id: String) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].repostsCount += 1
    }

    private func handle(_ error: WeiboError) {

        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("feed failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            needsLogin = true
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }

    /// 写侧失败：只把 needsLogin 透给会话，不弄脏列表的 error 态（§17.5）。
    private func handleWriteError(_ error: WeiboError) {
        logger.error("feed write failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
    }
}
