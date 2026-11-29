import Combine
import Foundation
import OSLog

/// 首页「推荐」栏的推荐微博流（v1.8 由趋势屏迁入首页，沿用 containerid=102803）。
///
/// 与 FeedStore 同语义、不同源：`api.hotTimeline`（containerid=102803）。
/// 内存态 store——不进 SwiftData 缓存（推荐是外面世界的流水，磁盘缓存只服务
/// 关注流）；冷启不预拉，首次切进「推荐」才懒加载；空页防抹规则一分不减：
/// 首屏空成功（软风控假死）由接口层抛 shape，这里视同接口错——
/// 有内容原位保留（且不清空已有分页游标，用户仍可继续翻页），toast 由视图层按 spec §12 渲染。
@MainActor
final class HotFeedStore: ObservableObject {

    @Published private(set) var posts: [WeiboPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var reachedEnd = false
    @Published private(set) var loaded = false
    @Published var error: WeiboError?

    private let fetchPage: @Sendable (String?) async throws -> WeiboApi.Page<[WeiboPost]>
    private let isLoggedInProvider: @MainActor () -> Bool
    private let likeAction: @Sendable (String, Bool) async throws -> Void
    private let repostAction: @Sendable (String, String?) async throws -> Void
    private let onNeedsLogin: @MainActor () -> Void
    private let useFixtures: Bool
    private var nextCursor: String?
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "HotFeedStore")
    /// 在飞刷新任务——与 FeedStore.inFlightRefresh 同一修法（2026-11-27）：
    /// 推荐栏懒加载的触发点（分页滚动的 onScrollGeometryChange / .task）
    /// 会被视图生命周期掐断，补位调用又撞 isLoading 放弃——两发落空。
    /// 并发调用加入同一个在飞任务，其结果共享，必然有终态。
    private var inFlightRefresh: Task<Void, Never>?

    /// 当前是否还持有下一页游标（供单测验证刷新失败后游标保留）。
    var hasNextCursor: Bool { nextCursor != nil }

    init(api: WeiboApi = .shared) {
        self.fetchPage = { sinceId in try await api.hotTimeline(sinceId: sinceId) }
        self.isLoggedInProvider = { SessionStore.shared.isLoggedIn }
        self.likeAction = { id, on in try await api.like(id: id, on: on) }
        self.repostAction = { id, mid in try await api.repost(id: id, mid: mid) }
        self.onNeedsLogin = { SessionStore.shared.handleNeedsLogin() }
        self.useFixtures = true
        #if DEBUG
        if DebugFixtures.enabled {
            posts = DebugFixtures.recommendedPosts()
            reachedEnd = true
            loaded = true
        }
        #endif
    }

    /// 供单测注入的构造器（默认不走 DebugFixtures，避免环境变量干扰测试）。
    init(
        fetchPage: @escaping @Sendable (String?) async throws -> WeiboApi.Page<[WeiboPost]>,
        isLoggedIn: @escaping @MainActor () -> Bool = { true },
        likeAction: @escaping @Sendable (String, Bool) async throws -> Void = { _, _ in },
        repostAction: @escaping @Sendable (String, String?) async throws -> Void = { _, _ in },
        onNeedsLogin: @escaping @MainActor () -> Void = {},
        useFixtures: Bool = false
    ) {
        self.fetchPage = fetchPage
        self.isLoggedInProvider = isLoggedIn
        self.likeAction = likeAction
        self.repostAction = repostAction
        self.onNeedsLogin = onNeedsLogin
        self.useFixtures = useFixtures
    }

    /// 登录态切换后清掉内存里的旧推荐流（退出/换号/过期重登），下次切进推荐栏重新拉。
    func reset() {
        posts = []
        error = nil
        nextCursor = nil
        reachedEnd = false
        loaded = false
        #if DEBUG
        if useFixtures && DebugFixtures.enabled {
            posts = DebugFixtures.recommendedPosts()
            reachedEnd = true
            loaded = true
        }
        #endif
    }

    /// 下拉刷新/首次进段。首屏空成功已被接口层抛成 shape 错误——
    /// 失败时不替换已有 posts 也不提前抹掉 nextCursor，保证已有内容仍可继续上拉加载更多。
    /// 并发纪律：加入在飞任务而非放弃（见 inFlightRefresh 头注）。
    func refresh() async {
        if let inFlight = inFlightRefresh {
            await inFlight.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performRefresh()
        }
        inFlightRefresh = task
        await task.value
        inFlightRefresh = nil
    }

    /// 真正的刷新体——永远在独立任务里跑完，与调用方任务的取消无关。
    private func performRefresh() async {
        isLoading = true
        defer { isLoading = false }
        error = nil

        #if DEBUG
        if useFixtures && DebugFixtures.enabled {
            posts = DebugFixtures.recommendedPosts()
            nextCursor = nil
            reachedEnd = true
            loaded = true
            return
        }
        #endif

        guard isLoggedInProvider() else { return }

        do {
            let page = try await fetchPage(nil)
            posts = page.payload
            nextCursor = page.nextCursor
            reachedEnd = page.nextCursor == nil
            loaded = true
        } catch let error as WeiboError {
            handle(error)
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 翻页哨兵。id 去重——推荐流跨页重复是常态（热门位轮换）。
    func loadMore() async {
        guard !isLoading, !isLoadingMore, !reachedEnd, let cursor = nextCursor else { return }
        guard isLoggedInProvider() else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let page = try await fetchPage(cursor)
            let known = Set(posts.map(\.id))
            let fresh = page.payload.filter { !known.contains($0.id) }
            posts.append(contentsOf: fresh)
            nextCursor = page.nextCursor
            reachedEnd = page.nextCursor == nil || fresh.isEmpty
            error = nil
        } catch let error as WeiboError {
            handle(error)
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 详情页/外部回写赞态（同 FeedStore.applyLike 口径——详情回来不重拉）。
    func applyLike(id: String, liked: Bool, attitudes: Int) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].liked = liked
        posts[i].attitudesCount = attitudes
    }

    /// 详情页/外部回写转发计数（同 FeedStore.applyRepost 口径）。
    func applyRepost(id: String) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].repostsCount += 1
    }

    /// 卡片点赞/取消赞（乐观更新，失败回滚）——与关注流同行为（§17.4）。
    @discardableResult
    func toggleLike(_ post: WeiboPost) async -> Bool {
        guard let i = posts.firstIndex(where: { $0.id == post.id }) else { return false }
        let target = !posts[i].liked
        posts[i].liked = target
        posts[i].attitudesCount = max(0, posts[i].attitudesCount + (target ? 1 : -1))
        #if DEBUG
        if useFixtures && DebugFixtures.enabled { return true }
        #endif
        do {
            try await likeAction(post.id, target)
            return true
        } catch let e as WeiboError {
            if let idx = posts.firstIndex(where: { $0.id == post.id }) {
                posts[idx].liked = !target
                posts[idx].attitudesCount = max(0, posts[idx].attitudesCount + (target ? -1 : 1))
            }
            if case .needsLogin = e {
                onNeedsLogin()
            }
            return false
        } catch {
            if let idx = posts.firstIndex(where: { $0.id == post.id }) {
                posts[idx].liked = !target
                posts[idx].attitudesCount = max(0, posts[idx].attitudesCount + (target ? -1 : 1))
            }
            return false
        }
    }

    /// 操作条转发：成功后转发数本地 +1（同 FeedStore.repost 口径）。
    @discardableResult
    func repost(_ post: WeiboPost) async -> Bool {
        #if DEBUG
        if useFixtures && DebugFixtures.enabled {
            applyRepost(id: post.id)
            return true
        }
        #endif
        do {
            try await repostAction(post.id, post.mid)
            applyRepost(id: post.id)
            return true
        } catch let e as WeiboError {
            if case .needsLogin = e {
                onNeedsLogin()
            }
            return false
        } catch {
            return false
        }
    }

    private func handle(_ error: WeiboError) {
        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("hot feed failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            onNeedsLogin()
        }
        self.error = error
    }
}
