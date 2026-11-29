import Combine
import Foundation
import OSLog

/// 转发链页（详情「转发 N」进去）：这条微博的所有公开转发，页码翻页。
/// 每行还是一个 `WeiboPost`（`retweetedPost` 套着原微博）——UI 直接复用卡片。
@MainActor
final class RepostStore: ObservableObject {

    @Published private(set) var reposts: [WeiboPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var reachedEnd = false
    @Published var error: WeiboError?

    private let api: WeiboApi
    private let postID: String
    private var page = 1
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "RepostStore")

    init(postID: String, api: WeiboApi = .shared) {
        self.postID = postID
        self.api = api
        #if DEBUG
        if DebugFixtures.enabled {
            // 首帧即结果态（同 HotStore.init）。
            reposts = DebugFixtures.reposts()
            reachedEnd = true
        }
        #endif
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        #if DEBUG
        if DebugFixtures.enabled {
            reposts = DebugFixtures.reposts()
            page = 1
            reachedEnd = true
            return
        }
        #endif
        do {
            let result = try await api.repostTimeline(id: postID, page: 1)
            reposts = result.payload
            page = 1
            reachedEnd = result.nextCursor == nil || result.payload.isEmpty
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, !reachedEnd else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let result = try await api.repostTimeline(id: postID, page: page + 1)
            let known = Set(reposts.map(\.id))
            reposts.append(contentsOf: result.payload.filter { !known.contains($0.id) })
            page += 1
            reachedEnd = result.nextCursor == nil || result.payload.isEmpty
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    // MARK: - 写侧（§17.2：链上转发条/紧凑卡「转发 N」→ 确认弹窗）

    /// 原样转发一条（转发的转发）。行内计数不就地 +1（链行本来就不显
    /// 自己的转发数），成败返回给 view 弹 toast。
    @discardableResult
    func repost(_ post: WeiboPost) async -> Bool {
        #if DEBUG
        if DebugFixtures.enabled { return true }
        #endif
        do {
            try await api.repost(id: post.id, mid: post.mid)
            return true
        } catch let e as WeiboError {
            logger.error("repost failed: \(e.errorDescription ?? "?")")
            if case .needsLogin = e {
                SessionStore.shared.handleNeedsLogin()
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
        logger.error("repostTimeline failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}
