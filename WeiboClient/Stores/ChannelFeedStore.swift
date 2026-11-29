import Combine
import Foundation
import OSLog

/// 首页自定义频道（`.channelFeed` / `.customTopic`）的独立信息流 store。
///
/// 架构对齐 `HotFeedStore`：
/// - `inFlightRefresh` 单飞并发合并，避免视图切换掐断首次懒加载后永远停空态；
/// - `.channelFeed` 优先请求 `api.channelTimeline(containerid:sinceId:)`，若目标容器
///   在服务端回空/形状不兼容/暂不支持（非鉴权失败、非传输取消），自动降级到
///   `api.searchPosts(query:page:)` 保证内容可见；
/// - `.customTopic` 直接走 `api.searchPosts(query:page:)` 按页翻页并按 id 去重；
/// - 点赞乐观更新 + 按 id 安全回滚，写失败不弄脏列表 `error` 态。
@MainActor
final class ChannelFeedStore: ObservableObject {

    let channel: HomeChannel

    @Published private(set) var posts: [WeiboPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var loaded = false
    @Published private(set) var reachedEnd = false
    @Published var error: WeiboError?

    private let fetchChannel: @Sendable (String, String?) async throws -> WeiboApi.Page<[WeiboPost]>
    private let fetchSearch: @Sendable (String, Int) async throws -> WeiboApi.Page<[WeiboPost]>
    private let isLoggedInProvider: @MainActor () -> Bool
    private let likeAction: @Sendable (String, Bool) async throws -> Void
    private let repostAction: @Sendable (String, String?) async throws -> Void
    private let onNeedsLogin: @MainActor () -> Void
    private let useFixtures: Bool

    private var nextCursor: String?
    private var nextSearchPage = 1
    private var usingSearchFallback = false
    private var inFlightRefresh: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "ChannelFeedStore")

    /// 当前是否还具备继续翻页的游标/页码。
    var hasNextCursor: Bool {
        if usingSearchFallback || channel.kind == .customTopic {
            return loaded && !reachedEnd
        }
        return nextCursor != nil
    }

    init(channel: HomeChannel, api: WeiboApi = .shared) {
        self.channel = channel
        self.fetchChannel = { containerid, sinceId in
            try await api.channelTimeline(containerid: containerid, sinceId: sinceId)
        }
        self.fetchSearch = { query, page in
            try await api.searchPosts(query: query, page: page)
        }
        self.isLoggedInProvider = { SessionStore.shared.isLoggedIn }
        self.likeAction = { id, on in try await api.like(id: id, on: on) }
        self.repostAction = { id, mid in try await api.repost(id: id, mid: mid) }
        self.onNeedsLogin = { SessionStore.shared.handleNeedsLogin() }
        self.useFixtures = true
        #if DEBUG
        if DebugFixtures.enabled {
            posts = DebugFixtures.channelPosts(for: channel)
            reachedEnd = true
            loaded = true
        }
        #endif
    }

    /// 供单测注入的构造器（默认不走 DebugFixtures，避免环境变量干扰测试）。
    init(
        channel: HomeChannel,
        fetchChannel: @escaping @Sendable (String, String?) async throws -> WeiboApi.Page<[WeiboPost]>,
        fetchSearch: @escaping @Sendable (String, Int) async throws -> WeiboApi.Page<[WeiboPost]> = { _, _ in
            WeiboApi.Page(payload: [], nextCursor: nil)
        },
        isLoggedIn: @escaping @MainActor () -> Bool = { true },
        likeAction: @escaping @Sendable (String, Bool) async throws -> Void = { _, _ in },
        repostAction: @escaping @Sendable (String, String?) async throws -> Void = { _, _ in },
        onNeedsLogin: @escaping @MainActor () -> Void = {},
        useFixtures: Bool = false
    ) {
        self.channel = channel
        self.fetchChannel = fetchChannel
        self.fetchSearch = fetchSearch
        self.isLoggedInProvider = isLoggedIn
        self.likeAction = likeAction
        self.repostAction = repostAction
        self.onNeedsLogin = onNeedsLogin
        self.useFixtures = useFixtures
    }

    /// 清空当前频道内存状态（登出/换号/重置）。
    func reset() {
        posts = []
        error = nil
        nextCursor = nil
        nextSearchPage = 1
        usingSearchFallback = false
        reachedEnd = false
        loaded = false
        #if DEBUG
        if useFixtures && DebugFixtures.enabled {
            posts = DebugFixtures.channelPosts(for: channel)
            reachedEnd = true
            loaded = true
        }
        #endif
    }

    /// 下拉刷新 / 首次进入频道懒加载（单飞合并）。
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

    private func performRefresh() async {
        isLoading = true
        defer { isLoading = false }
        error = nil

        #if DEBUG
        if useFixtures && DebugFixtures.enabled {
            posts = DebugFixtures.channelPosts(for: channel)
            nextCursor = nil
            nextSearchPage = 1
            usingSearchFallback = false
            reachedEnd = true
            loaded = true
            return
        }
        #endif

        guard isLoggedInProvider() else { return }

        switch channel.kind {
        case .customTopic:
            await refreshViaSearch()
        case .channelFeed, .recommend, .following, .hotBoard:
            if let containerID = channel.containerID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !containerID.isEmpty {
                await refreshViaChannelWithFallback(containerID: containerID)
            } else {
                await refreshViaSearch()
            }
        }
    }

    private func refreshViaChannelWithFallback(containerID: String) async {
        do {
            let page = try await fetchChannel(containerID, nil)
            if !page.payload.isEmpty {
                usingSearchFallback = false
                posts = page.payload
                nextCursor = page.nextCursor
                nextSearchPage = 1
                reachedEnd = page.nextCursor == nil
                loaded = true
                return
            }
            // 容器回空时尝试用话题搜索降级填充，避免频道白屏。
            if !channel.effectiveQuery.isEmpty {
                await refreshViaSearch()
            } else {
                usingSearchFallback = false
                posts = []
                nextCursor = nil
                reachedEnd = true
                loaded = true
            }
        } catch let error as WeiboError {
            if Self.allowsSearchFallback(error), !channel.effectiveQuery.isEmpty {
                logger.info("channel \(self.channel.id) container \(containerID) fallback to search: \(error.errorDescription ?? "?")")
                await refreshViaSearch(primaryError: error)
            } else {
                handle(error)
            }
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    private func refreshViaSearch(primaryError: WeiboError? = nil) async {
        let query = channel.effectiveQuery
        guard !query.isEmpty else {
            if let primaryError {
                handle(primaryError)
            } else {
                loaded = true
                reachedEnd = true
            }
            return
        }
        do {
            let page = try await fetchSearch(query, 1)
            if let primaryError, page.payload.isEmpty, !posts.isEmpty {
                // 已有内容刷新时主通道与兜底搜索双空，保留旧列表并透出错误。
                handle(primaryError)
                return
            }
            usingSearchFallback = true
            posts = page.payload
            nextCursor = nil
            nextSearchPage = 2
            reachedEnd = page.nextCursor == nil || page.payload.isEmpty
            loaded = true
            error = nil
        } catch let error as WeiboError {
            handle(error)
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 底部翻页（按 post.id 去重）。
    func loadMore() async {
        guard !isLoading, !isLoadingMore, !reachedEnd else { return }
        guard isLoggedInProvider() else { return }

        if usingSearchFallback || channel.kind == .customTopic {
            guard loaded else { return }
            let query = channel.effectiveQuery
            guard !query.isEmpty else { return }
            isLoadingMore = true
            defer { isLoadingMore = false }
            do {
                let page = try await fetchSearch(query, nextSearchPage)
                let known = Set(posts.map(\.id))
                let fresh = page.payload.filter { !known.contains($0.id) }
                posts.append(contentsOf: fresh)
                nextSearchPage += 1
                reachedEnd = page.nextCursor == nil || fresh.isEmpty
                error = nil
            } catch let error as WeiboError {
                handle(error)
            } catch {
                handle(.transport(error.localizedDescription))
            }
            return
        }

        guard let containerID = channel.containerID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !containerID.isEmpty,
              let cursor = nextCursor else {
            return
        }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let page = try await fetchChannel(containerID, cursor)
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

    // MARK: - 写侧与外部状态回写

    func applyLike(id: String, liked: Bool, attitudes: Int) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].liked = liked
        posts[i].attitudesCount = attitudes
    }

    func applyRepost(id: String) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].repostsCount += 1
    }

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

    private static func allowsSearchFallback(_ error: WeiboError) -> Bool {
        switch error {
        case .api, .http, .shape:
            return true
        case .needsLogin, .transport:
            return false
        }
    }

    private func handle(_ error: WeiboError) {
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("channel feed [\(self.channel.id)] failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            onNeedsLogin()
        }
        self.error = error
    }
}
