import Combine
import Foundation
import OSLog

/// One post + its comments.
///
/// Comments strategy (api-notes): hotflow is the logged-in stream with
/// infinite `max_id` paging; anonymous or a needsLogin rejection falls back
/// to `comments/show` paged by `page`. First fetch tries hot when the
/// session believes we're logged in.
@MainActor
final class DetailStore: ObservableObject {

    /// 详情底部互动列表分段：评论 / 赞 / 转发（对齐 Image 2 顶栏标签）。
    enum Tab: Hashable, Sendable {
        case comments
        case likes
        case reposts
    }

    @Published private(set) var post: WeiboPost
    @Published private(set) var comments: [WeiboComment] = []
    @Published private(set) var isLoadingPost = false
    @Published private(set) var isLoadingComments = false
    @Published private(set) var commentsEnd = false
    @Published var error: WeiboError?
    /// 评论区专属错误（与 `error` 隔离：后者属详情正文刷新）。评论区
    /// 有内容时错误只重拉后清零，不抹掉已显示的评论。
    @Published var commentsError: WeiboError?
    @Published var needsLogin = false

    // MARK: - 赞 / 转发分段状态
    @Published private(set) var likes: [WeiboAttitude] = []
    @Published private(set) var isLoadingLikes = false
    @Published private(set) var likesEnd = false
    @Published private(set) var likesLoaded = false
    @Published var likesError: WeiboError?

    @Published private(set) var reposts: [WeiboPost] = []
    @Published private(set) var isLoadingReposts = false
    @Published private(set) var repostsEnd = false
    @Published private(set) var repostsLoaded = false
    @Published var repostsError: WeiboError?

    /// 评论排序（spec §7「热门 | 最新」分段，默认热门）。
    /// true → hotflow 热排流；false → `comments/show` 时序流。切换时
    /// 重置翻页状态并发一次 loadComments。
    @Published var sortHot = true {
        didSet {
            guard sortHot != oldValue else { return }
            plainMode = !sortHot || !SessionStore.shared.isLoggedIn
            comments = []
            commentsEnd = false
            nextMaxID = nil
            plainPage = 0
            Task { await loadComments() }
        }
    }

    private let api: WeiboApi
    private var nextMaxID: String?
    private var plainMode = false
    private var plainPage = 0
    private var likesPage = 0
    private var repostsPage = 0
    /// 评论请求的世代号：每次重拉（首载/切排序/下拉刷新）递增，
    /// 在飞请求回来后世代对不上即丢弃——快速来回切「热门/最新」时
    /// 旧排序的回包不会盖掉新排序的内容。
    private var commentsGeneration = 0
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "DetailStore")

    /// Seed with the list row's post so the detail page renders instantly;
    /// `refreshPost()` then pulls `statuses/show` + long text.
    init(post: WeiboPost, api: WeiboApi = .shared) {
        self.post = post
        self.api = api
        // An anonymous session cannot hotflow — start on the public endpoint.
        self.plainMode = !SessionStore.shared.isLoggedIn
    }

    /// Fetch detail + expand long text. Non-fatal failures keep the seeded post.
    func refreshPost() async {
        guard !isLoadingPost else { return }
        isLoadingPost = true
        defer { isLoadingPost = false }
        #if DEBUG
        if DebugFixtures.enabled { return } // 假数据复核：种子帖即详情
        #endif
        do {
            post = try await api.postDetail(id: post.id)
            if post.isLongText, let html = try? await api.longText(id: post.id) {
                post.longTextHTML = html
            }
            needsLogin = false
        } catch let error as WeiboError {
            logger.error("detail refresh failed: \(error.errorDescription ?? "?")")
            self.error = error
            if case .needsLogin = error {
                needsLogin = true
                SessionStore.shared.handleNeedsLogin()
            }
        } catch {
            self.error = .transport(error.localizedDescription)
        }
    }

    /// First page of comments — hot when logged in, public otherwise.
    ///
    /// 不设 isLoadingComments 入口守卫：快速切排序时新世代的重拉
    /// 必须发得出去，旧回包由世代号丢掉——守卫会反过来吞掉新请求。
    func loadComments() async {
        commentsGeneration += 1
        let generation = commentsGeneration
        isLoadingComments = true
        defer {
            if commentsGeneration == generation {
                isLoadingComments = false
            }
        }
        comments = []
        commentsError = nil
        commentsEnd = false
        nextMaxID = nil
        plainPage = 0

        #if DEBUG
        if DebugFixtures.enabled {
            // 假数据复核：固定一组评论（含楼中楼/已赞），切换热门/最新按赞数或时间重排。
            let base = DebugFixtures.comments()
            comments = sortHot
                ? base.sorted { $0.likeCount > $1.likeCount }
                : base
            commentsEnd = true
            return
        }
        #endif

        do {
            try await fetchNextCommentPage()
        } catch let error as WeiboError where error == .needsLogin && !plainMode {
            // Hot needs login — degrade to the public comments endpoint once.
            plainMode = true
            do {
                try await fetchNextCommentPage()
            } catch let error as WeiboError {
                handleCommentError(error)
            } catch {
                handleCommentError(.transport(error.localizedDescription))
            }
        } catch let error as WeiboError {
            handleCommentError(error)
        } catch {
            handleCommentError(.transport(error.localizedDescription))
        }
    }

    /// Infinite scroll for comments.
    func loadMoreComments() async {
        guard !isLoadingComments, !commentsEnd else { return }
        let generation = commentsGeneration
        isLoadingComments = true
        defer {
            if commentsGeneration == generation {
                isLoadingComments = false
            }
        }
        do {
            try await fetchNextCommentPage()
        } catch let error as WeiboError {
            handleCommentError(error)
        } catch {
            handleCommentError(.transport(error.localizedDescription))
        }
    }

    private func fetchNextCommentPage() async throws {
        // Only the public endpoint consumes `page`; advancing it before a
        // failed hot attempt would skip page 1 on the needsLogin retry.
        if plainMode { plainPage += 1 }
        let generation = commentsGeneration
        let page = try await api.comments(
            id: post.id,
            maxId: plainMode ? nil : nextMaxID,
            page: max(plainPage, 1),
            hot: !plainMode
        )
        // 世代不符 = 用户已经切走排序/又拉了一次，这批回包直接丢。
        guard generation == commentsGeneration else { return }
        let known = Set(comments.map(\.id))
        comments.append(contentsOf: page.payload.filter { !known.contains($0.id) })
        if !plainMode {
            nextMaxID = page.nextCursor
        }
        // 到底统一判定：无下一页游标（时序流 `page >= max`、热门无 max_id）
        // 或空页——空页游标继续翻是死循环，宁停勿翻。
        commentsEnd = page.nextCursor == nil || page.payload.isEmpty
    }

    // MARK: - 赞 / 转发分段加载

    func loadLikes(force: Bool = false) async {
        if !force, likesLoaded { return }
        guard !isLoadingLikes else { return }
        isLoadingLikes = true
        defer { isLoadingLikes = false }
        likesError = nil
        likesPage = 1
        likesEnd = false

        #if DEBUG
        if DebugFixtures.enabled {
            let now = Date()
            likes = DebugFixtures.relationUsers().enumerated().map { idx, user in
                WeiboAttitude(
                    id: "fixture-like-\(user.id)",
                    user: user,
                    createdAt: now.addingTimeInterval(-Double((idx + 1) * 900)),
                    createdAtRaw: nil
                )
            }
            likesEnd = true
            likesLoaded = true
            return
        }
        #endif

        do {
            let page = try await api.attitudes(id: post.id, page: 1)
            likes = page.payload
            likesEnd = page.nextCursor == nil || page.payload.isEmpty
            likesLoaded = true
        } catch let error as WeiboError {
            handleLikesError(error)
        } catch {
            handleLikesError(.transport(error.localizedDescription))
        }
    }

    func loadMoreLikes() async {
        guard !isLoadingLikes, !likesEnd else { return }
        isLoadingLikes = true
        defer { isLoadingLikes = false }
        let nextPage = likesPage + 1
        do {
            let page = try await api.attitudes(id: post.id, page: nextPage)
            let known = Set(likes.map(\.id))
            likes.append(contentsOf: page.payload.filter { !known.contains($0.id) })
            likesPage = nextPage
            likesEnd = page.nextCursor == nil || page.payload.isEmpty
        } catch let error as WeiboError {
            handleLikesError(error)
        } catch {
            handleLikesError(.transport(error.localizedDescription))
        }
    }

    func loadReposts(force: Bool = false) async {
        if !force, repostsLoaded { return }
        guard !isLoadingReposts else { return }
        isLoadingReposts = true
        defer { isLoadingReposts = false }
        repostsError = nil
        repostsPage = 1
        repostsEnd = false

        #if DEBUG
        if DebugFixtures.enabled {
            reposts = DebugFixtures.reposts()
            repostsEnd = true
            repostsLoaded = true
            return
        }
        #endif

        do {
            let page = try await api.repostTimeline(id: post.id, page: 1)
            reposts = page.payload
            repostsEnd = page.nextCursor == nil || page.payload.isEmpty
            repostsLoaded = true
        } catch let error as WeiboError {
            handleRepostsError(error)
        } catch {
            handleRepostsError(.transport(error.localizedDescription))
        }
    }

    func loadMoreReposts() async {
        guard !isLoadingReposts, !repostsEnd else { return }
        isLoadingReposts = true
        defer { isLoadingReposts = false }
        let nextPage = repostsPage + 1
        do {
            let page = try await api.repostTimeline(id: post.id, page: nextPage)
            let known = Set(reposts.map(\.id))
            reposts.append(contentsOf: page.payload.filter { !known.contains($0.id) })
            repostsPage = nextPage
            repostsEnd = page.nextCursor == nil || page.payload.isEmpty
        } catch let error as WeiboError {
            handleRepostsError(error)
        } catch {
            handleRepostsError(.transport(error.localizedDescription))
        }
    }

    // MARK: - 收藏

    var isFavorited: Bool { FavoriteStateStore.shared.isFavorited(post) }

    @discardableResult
    func toggleFavorite() async -> Bool {
        let ok = await FavoriteStateStore.shared.toggle(post)
        if ok {
            post.favorited = FavoriteStateStore.shared.isFavorited(post)
        }
        return ok
    }

    // MARK: - 写侧（§17）

    /// 详情页点赞/取消赞。乐观翻转，失败回滚；返回成败给 view 弹
    /// `没赞上。`。成功后 view 可把 `post.liked`/`attitudesCount` 回写
    /// FeedStore（`applyLike`）。
    @discardableResult
    func toggleLike() async -> Bool {
        let target = !post.liked
        post.liked = target
        post.attitudesCount = max(0, post.attitudesCount + (target ? 1 : -1))
        #if DEBUG
        if DebugFixtures.enabled { return true }
        #endif
        do {
            try await api.like(id: post.id, on: target)
            return true
        } catch let e as WeiboError {
            post.liked = !target
            post.attitudesCount = max(0, post.attitudesCount + (target ? -1 : 1))
            handleWriteError(e)
            return false
        } catch {
            post.liked = !target
            post.attitudesCount = max(0, post.attitudesCount + (target ? -1 : 1))
            return false
        }
    }

    /// 转发（一期不带转发言）。成功后 `repostDone` 置 true 给 view 弹
    /// toast；失败 `repostFailed`。转发数 +1 乐观显示。
    @Published var repostDone = false
    @Published var repostFailed = false
    @Published private(set) var isReposting = false
    func repost() async {
        guard !isReposting else { return }
        isReposting = true
        defer { isReposting = false }
        #if DEBUG
        if DebugFixtures.enabled {
            post.repostsCount += 1
            repostDone = true
            return
        }
        #endif
        do {
            try await api.repost(id: post.id, mid: post.mid)
            post.repostsCount += 1
            repostDone = true
        } catch let e as WeiboError {
            repostFailed = true
            handleWriteError(e)
        } catch {
            repostFailed = true
        }
    }

    /// 发一条顶层评论。成功：返回的新评论插到列表头（不等重拉）。
    @Published var commentSent = false
    @Published private(set) var isCommenting = false
    @Published var commentFailed = false
    func sendComment(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCommenting else { return }
        isCommenting = true
        defer { isCommenting = false }
        #if DEBUG
        if DebugFixtures.enabled {
            if let created = DebugFixtures.sentComment(text: trimmed) {
                comments.insert(created, at: 0)
            }
            post.commentsCount += 1
            commentSent = true
            return
        }
        #endif
        do {
            if let created = try await api.commentCreate(id: post.id, mid: post.mid,
                                                       content: trimmed) {
                comments.insert(created, at: 0)
            } else {
                await loadComments()
            }
            post.commentsCount += 1
            commentSent = true
            commentFailed = false
        } catch let e as WeiboError {
            commentFailed = true
            handleWriteError(e)
        } catch {
            commentFailed = true
        }
    }

    /// 回复某条评论（顶层或楼中楼——`cid` 传被回复那条）。成功把新回复
    /// 插进它的 `replies` 前头。
    func replyComment(cid: String, text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCommenting else { return false }
        isCommenting = true
        defer { isCommenting = false }
        #if DEBUG
        if DebugFixtures.enabled {
            if let created = DebugFixtures.sentComment(text: trimmed),
               let i = comments.firstIndex(where: { $0.id == cid }) {
                var parent = comments[i]
                parent.insertReply(created)
                comments[i] = parent
            }
            post.commentsCount += 1
            return true
        }
        #endif
        do {
            guard let created = try await api.commentReply(id: post.id, cid: cid,
                                                           content: trimmed,
                                                           mid: post.mid) else {
                await loadComments()
                post.commentsCount += 1
                return true
            }
            if let i = comments.firstIndex(where: { $0.id == cid }) {
                var parent = comments[i]
                parent.insertReply(created)
                comments[i] = parent
            }
            post.commentsCount += 1
            return true
        } catch let e as WeiboError {
            handleWriteError(e)
            return false
        } catch {
            return false
        }
    }

    /// 评论点赞（`comment/like` 那套，不是 attitudes）。乐观翻转，
    /// 失败回滚；返回成败给 view 弹 `没赞上。`。
    @discardableResult
    func toggleCommentLike(_ comment: WeiboComment) async -> Bool {
        guard let i = comments.firstIndex(where: { $0.id == comment.id }) else { return false }
        let target = !comments[i].liked
        comments[i].liked = target
        comments[i].likeCount = max(0, comments[i].likeCount + (target ? 1 : -1))
        #if DEBUG
        if DebugFixtures.enabled { return true }
        #endif
        do {
            try await api.likeComment(id: comment.id, on: target)
            return true
        } catch let e as WeiboError {
            if let idx = comments.firstIndex(where: { $0.id == comment.id }) {
                comments[idx].liked = !target
                comments[idx].likeCount = max(0, comments[idx].likeCount + (target ? -1 : 1))
            }
            handleWriteError(e)
            return false
        } catch {
            if let idx = comments.firstIndex(where: { $0.id == comment.id }) {
                comments[idx].liked = !target
                comments[idx].likeCount = max(0, comments[idx].likeCount + (target ? -1 : 1))
            }
            return false
        }
    }

    private func handleCommentError(_ error: WeiboError) {

        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("comments failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            needsLogin = true
            SessionStore.shared.handleNeedsLogin()
        }
        self.commentsError = error
    }

    private func handleLikesError(_ error: WeiboError) {
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("likes failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            needsLogin = true
            SessionStore.shared.handleNeedsLogin()
        }
        self.likesError = error
    }

    private func handleRepostsError(_ error: WeiboError) {
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("reposts failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            needsLogin = true
            SessionStore.shared.handleNeedsLogin()
        }
        self.repostsError = error
    }

    /// 写侧失败：只把 needsLogin 透给会话——失败 toast 由 view 按返回 Bool
    /// /失败旗标弹，不把 error 塞进评论区（§17.5 统一句式）。
    private func handleWriteError(_ error: WeiboError) {
        logger.error("detail write failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            needsLogin = true
            SessionStore.shared.handleNeedsLogin()
        }
    }
}
