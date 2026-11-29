import Combine
import Foundation
import OSLog

/// 某个人的主页（屏 10）：资料头 + ta 的微博列表。`uid` 初始化注入。
@MainActor
final class ProfileStore: ObservableObject {

    @Published private(set) var user: WeiboUser?
    @Published private(set) var posts: [WeiboPost] = []
    @Published private(set) var isLoadingProfile = false
    @Published private(set) var isLoadingPosts = false
    @Published private(set) var postsEnd = false
    @Published var error: WeiboError?

    /// 关注/取关进行中（按钮转圈）；actionFailed 给 view 弹一句 toast。
    @Published private(set) var isTogglingFollow = false
    @Published var followFailed = false

    let uid: String
    private let api: WeiboApi
    private var postPage = 1
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "ProfileStore")

    init(uid: String, api: WeiboApi = .shared) {
        self.uid = uid
        self.api = api
        #if DEBUG
        if DebugFixtures.enabled {
            // 首帧即结果态（同 HotStore.init）。
            let fixtureUser = DebugFixtures.user(for: uid)
            user = fixtureUser
            posts = DebugFixtures.posts(authoredBy: fixtureUser)
            postsEnd = true
        }
        #endif
    }

    /// 进来拉一遍：资料与列表并发。
    func refresh() async {
        async let profile: () = refreshProfile()
        async let list: () = refreshPosts()
        _ = await (profile, list)
    }

    func refreshProfile() async {
        guard !isLoadingProfile else { return }
        isLoadingProfile = true
        defer { isLoadingProfile = false }
        #if DEBUG
        if DebugFixtures.enabled {
            user = DebugFixtures.user(for: uid)
            return
        }
        #endif
        do {
            user = try await api.userProfile(uid: uid)
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    func refreshPosts() async {
        guard !isLoadingPosts else { return }
        isLoadingPosts = true
        defer { isLoadingPosts = false }
        #if DEBUG
        if DebugFixtures.enabled {
            posts = DebugFixtures.posts(authoredBy: DebugFixtures.user(for: uid))
            postPage = 1
            postsEnd = true
            return
        }
        #endif
        do {
            let page = try await api.userTimeline(uid: uid, page: 1)
            posts = page.payload
            postPage = 1
            postsEnd = page.nextCursor == nil || page.payload.isEmpty
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    func loadMorePosts() async {
        guard !isLoadingPosts, !postsEnd else { return }
        isLoadingPosts = true
        defer { isLoadingPosts = false }
        do {
            let page = try await api.userTimeline(uid: uid, page: postPage + 1)
            let known = Set(posts.map(\.id))
            posts.append(contentsOf: page.payload.filter { !known.contains($0.id) })
            postPage += 1
            postsEnd = page.nextCursor == nil || page.payload.isEmpty
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    /// 关注/取关（屏 10 关注按钮；关系列表行内按钮也走这）。
    /// 乐观翻转 `user.following` —— 失败回滚并置 `followFailed`。
    func toggleFollow() async {
        guard let user, !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let target = !user.following
        self.user = userWithFollowing(user, target)
        do {
            try await api.follow(uid: uid, on: target)
            followFailed = false
        } catch let e as WeiboError {
            self.user = userWithFollowing(user, !target)
            followFailed = true
            handle(e)
        } catch {
            self.user = userWithFollowing(user, !target)
            followFailed = true
            handle(.transport(error.localizedDescription))
        }
    }

    private func userWithFollowing(_ u: WeiboUser, _ on: Bool) -> WeiboUser {
        WeiboUser(
            id: u.id, screenName: u.screenName, avatar: u.avatar, verified: u.verified,
            followersCount: max(0, u.followersCount + (on && !u.following ? 1 : (!on && u.following ? -1 : 0))),
            friendsCount: u.friendsCount, statusesCount: u.statusesCount,
            verifiedReason: u.verifiedReason, following: on, followMe: u.followMe,
            description: u.description
        )
    }

    // MARK: - 写侧（§17.2/§17.4：主页卡操作条同 feed）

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

    /// 详情回来后的赞态回写（进详情点赞后主页列表不用重拉）。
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

    /// 写侧失败：只透 needsLogin，不把 error 塞进列表态（toast 由 view 弹）。
    private func handleWriteError(_ error: WeiboError) {
        logger.error("profile write failed: \(error.errorDescription ?? "?")")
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
        logger.error("profile failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}

/// 关注/粉丝列表（屏 11）。`kind` + `uid` 注入；游标语义 api 层定好了：
/// 关注=页码，粉丝=已拉条数。
@MainActor
final class RelationStore: ObservableObject {

    @Published private(set) var users: [WeiboUser] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var reachedEnd = false
    @Published private(set) var loaded = false
    @Published var error: WeiboError?

    private let api: WeiboApi
    private let uid: String
    private let kind: WeiboApi.RelationKind
    private var cursor: String?
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "RelationStore")

    init(uid: String, kind: WeiboApi.RelationKind, api: WeiboApi = .shared) {
        self.uid = uid
        self.kind = kind
        self.api = api
        #if DEBUG
        if DebugFixtures.enabled {
            // 首帧即结果态（同 HotStore.init）。
            users = DebugFixtures.relationUsers()
            reachedEnd = true
            loaded = true
        }
        #endif
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        cursor = nil
        #if DEBUG
        if DebugFixtures.enabled {
            users = DebugFixtures.relationUsers()
            reachedEnd = true
            loaded = true
            return
        }
        #endif
        do {
            let page = try await api.relations(uid: uid, kind: kind, cursor: nil)
            users = page.payload
            cursor = page.nextCursor
            reachedEnd = page.nextCursor == nil || page.payload.isEmpty
            loaded = true
        } catch let e as WeiboError { handle(e) } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, !reachedEnd else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await api.relations(uid: uid, kind: kind, cursor: cursor)
            let known = Set(users.map(\.id))
            users.append(contentsOf: page.payload.filter { !known.contains($0.id) })
            cursor = page.nextCursor
            reachedEnd = page.nextCursor == nil || page.payload.isEmpty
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
        logger.error("relations failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}
