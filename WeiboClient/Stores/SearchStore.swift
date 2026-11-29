import Combine
import Foundation
import OSLog

/// 搜索页（屏 8/9 入口 → 搜索）：query + 建议词 + 「微博/用户」两段分页。
///
/// - `query` 直接绑输入框；`refreshSuggestions()` 在 onChange 调（内部防抖）。
/// - 两段各自翻页，`activeTab` 决定 loadMore 拉哪段。
/// - 历史记录本地存（UserDefaults，最多 10 条），`commit` 在每次搜索时记。
@MainActor
final class SearchStore: ObservableObject {

    enum Tab: String, CaseIterable, Sendable {
        case posts, users
    }

    @Published var query = ""
    @Published private(set) var suggestions: [String] = []
    @Published private(set) var history: [String] = []
    @Published var activeTab: Tab = .posts

    @Published private(set) var posts: [WeiboPost] = []
    @Published private(set) var users: [WeiboUser] = []
    @Published private(set) var isSearching = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var postsEnd = true
    @Published private(set) var usersEnd = true
    /// 有没有跑过一次搜索——空态靠它区分「还没搜」和「没结果」。
    @Published private(set) var searched = false
    @Published var error: WeiboError?

    private let api: WeiboApi
    private var postPage = 1
    private var userPage = 1
    private var suggestTask: Task<Void, Never>?
    private let historyKey = "weibo.searchHistory.v1"
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "SearchStore")

    init(api: WeiboApi = .shared) {
        self.api = api
        history = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
        #if DEBUG
        if DebugFixtures.enabled {
            // 设计复核：未搜索态也要像用过一阵子的样子。
            if history.isEmpty {
                history = DebugFixtures.searchHistory
            }
            // WEILAN_SCREEN=search 截图直接看结果态；WEILAN_NOAUTOSEARCH=1
            // 时保持未搜索态（历史+热搜入口）。
            if DebugFixtures.screen == "search", !DebugFixtures.noAutoSearch {
                query = DebugFixtures.searchQuery
                searched = true
                posts = DebugFixtures.searchPosts()
                users = DebugFixtures.searchUsers()
                postPage = 1
                userPage = 1
                postsEnd = true
                usersEnd = true
            }
        }
        #endif
    }

    /// 输入变化 → 300ms 防抖拉建议词。query 清空时连建议一起清。
    func refreshSuggestions() {
        suggestTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            suggestions = []
            return
        }
        suggestTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            #if DEBUG
            if DebugFixtures.enabled {
                self.suggestions = DebugFixtures.suggestions(for: q)
                return
            }
            #endif
            do {
                self.suggestions = try await self.api.searchSuggest(query: q)
            } catch {
                // 建议词失败不弹错——静默就好，搜索本体不受影响。
            }
        }
    }

    /// 跑搜索。两段并发拉；相同 query 重跑当刷新。
    func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        error = nil
        searched = true
        commit(q)
        suggestTask?.cancel()
        suggestions = []

        #if DEBUG
        if DebugFixtures.enabled {
            posts = DebugFixtures.searchPosts()
            users = DebugFixtures.searchUsers()
            postPage = 1
            userPage = 1
            postsEnd = true
            usersEnd = true
            return
        }
        #endif

        async let postPageResult = api.searchPosts(query: q, page: 1)
        async let userPageResult = api.searchUsers(query: q, page: 1)
        do {
            let pp = try await postPageResult
            posts = pp.payload
            postPage = 1
            postsEnd = pp.nextCursor == nil || pp.payload.isEmpty
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
        do {
            let up = try await userPageResult
            users = up.payload
            userPage = 1
            usersEnd = up.nextCursor == nil || up.payload.isEmpty
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 当前段翻一页。搜索游标就是页码（api 层约定）。
    func loadMore() async {
        guard !isLoadingMore, searched else { return }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        switch activeTab {
        case .posts where postsEnd, .users where usersEnd: return
        default: break
        }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            switch activeTab {
            case .posts:
                let page = try await api.searchPosts(query: q, page: postPage + 1)
                let known = Set(posts.map(\.id))
                posts.append(contentsOf: page.payload.filter { !known.contains($0.id) })
                postPage += 1
                postsEnd = page.nextCursor == nil || page.payload.isEmpty
            case .users:
                let page = try await api.searchUsers(query: q, page: userPage + 1)
                let known = Set(users.map(\.id))
                users.append(contentsOf: page.payload.filter { !known.contains($0.id) })
                userPage += 1
                usersEnd = page.nextCursor == nil || page.payload.isEmpty
            }
        } catch let e as WeiboError {
            handle(e)
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 历史：新词置顶、去重、截 10。
    func commit(_ q: String) {
        history.removeAll { $0 == q }
        history.insert(q, at: 0)
        if history.count > 10 { history = Array(history.prefix(10)) }
        UserDefaults.standard.set(history, forKey: historyKey)
    }

    func removeHistory(_ q: String) {
        history.removeAll { $0 == q }
        if history.isEmpty {
            UserDefaults.standard.removeObject(forKey: historyKey)
        } else {
            UserDefaults.standard.set(history, forKey: historyKey)
        }
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    // MARK: - 写侧（§17.2/§17.4：结果卡操作条同 feed）

    /// 卡片点赞/取消赞（乐观 + 回滚）。返回成败给 view 弹 `没赞上。`。
    @discardableResult
    func like(_ post: WeiboPost) async -> Bool {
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

    /// 详情回来后的赞态回写。
    func applyLike(id: String, liked: Bool, attitudes: Int) {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return }
        posts[i].liked = liked
        posts[i].attitudesCount = attitudes
    }

    /// 操作条转发确认后：成功转发数本地 +1，返回成败给 view 弹 toast。
    @discardableResult
    func repost(_ post: WeiboPost) async -> Bool {
        #if DEBUG
        if DebugFixtures.enabled {
            if let i = posts.firstIndex(where: { $0.id == post.id }) {
                posts[i].repostsCount += 1
            }
            return true
        }
        #endif
        do {
            try await api.repost(id: post.id, mid: post.mid)
            if let i = posts.firstIndex(where: { $0.id == post.id }) {
                posts[i].repostsCount += 1
            }
            return true
        } catch let e as WeiboError {
            handleWriteError(e)
            return false
        } catch {
            return false
        }
    }

    /// 写侧失败：只透 needsLogin，不弄脏搜索的 error 态（toast 由 view 弹）。
    private func handleWriteError(_ error: WeiboError) {
        logger.error("search write failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
    }

    private func handle(_ error: WeiboError) {

        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("search failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}
