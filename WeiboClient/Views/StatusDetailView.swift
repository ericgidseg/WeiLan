import SwiftUI
import UIKit

// MARK: - 微博详情（Image 2 视觉改版 + 写侧交互 + 保留 commit 9780302 不自动弹键盘铁律）

/// 顶部浮层玻璃返回圆钮 + 收藏/更多双钮胶囊；正文复用 `StatusCard(.detail)`；
/// 轻分隔带下接「评论 N | 赞 N | 转发 N」标签栏（含热/时排序切换与短下划线）与两列评论行；
/// 底部浮层胶囊「写评论...」+ 转发/点赞双圆钮，仅在用户主动点输入条或回复时展开键盘。
struct StatusDetailView: View {
    @StateObject private var store: DetailStore
    @ObservedObject private var favorites = FavoriteStateStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.wlNavigate) private var navigate

    @State private var safari: SafariURL?
    @State private var showRepostDialog = false
    @State private var activeTab: DetailStore.Tab = .comments
    @Namespace private var tabUnderlineNS

    // 底部评论输入条（commit 9780302：进详情一律收起为浮层胶囊，绝不自动弹键盘）
    @State private var isComposing = false
    @State private var draft = ""
    /// 回复态：被点的那条评论（顶层或楼中楼——cid 传它）。
    @State private var replyTarget: (id: String, name: String)?
    @FocusState private var commentFocused: Bool

    /// 进详情一律不弹键盘（commit 9780302 / yahaha 2026-11-28 + Ato 拍板）：
    /// 标记保留：DetailLink 链路和「评论通知跳评论区」语义位照留，只是不再驱动聚焦。
    private let focusComment: Bool
    /// 赞翻面后回写宿主列表（feed/hotFeed/profile/search 的 applyLike），可空。
    private let onLikeChange: ((Bool, Int) -> Void)?
    /// 转发成功后回写宿主列表（feed/hotFeed 的 applyRepost），可空。
    private let onRepost: (() -> Void)?

    init(post: WeiboPost, focusComment: Bool = false,
         onLikeChange: ((Bool, Int) -> Void)? = nil,
         onRepost: (() -> Void)? = nil) {
        self.focusComment = focusComment
        self.onLikeChange = onLikeChange
        self.onRepost = onRepost
        _store = StateObject(wrappedValue: DetailStore(post: post))
    }

    private var isFavorited: Bool {
        favorites.isFavorited(store.post)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                StatusCard(
                    post: store.post,
                    variant: .detail,
                    onComment: { openComposer(replyTo: nil) },
                    onLike: likePost,
                    onRepost: { showRepostDialog = true }
                )
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 16)

                // 正文与互动区的轻分隔带（Image 2）
                Rectangle()
                    .fill(Color.wl.dividerBand)
                    .frame(height: 6)

                interactionSection
            }
            .padding(.bottom, 20)
        }
        .background(Color.wl.canvas)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.wl.t1)
                }
                .accessibilityLabel("返回")
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    favoritePost()
                } label: {
                    Image(systemName: isFavorited ? "star.fill" : "star")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isFavorited ? Color.wl.starActive : Color.wl.t1)
                        .symbolEffect(.bounce, value: isFavorited)
                }
                .accessibilityLabel(isFavorited ? "取消收藏" : "收藏")

                Menu {
                    Button("在微博上打开") { safari = SafariURL(store.post.permalink) }
                    Button("复制链接") { UIPasteboard.general.url = store.post.permalink }
                    // 外链直交系统浏览器——不能走 openURL 环境通道（WeilanNavStack 接管）
                    Button("浏览器打开") { UIApplication.shared.open(store.post.permalink) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.wl.t1)
                }
                .accessibilityLabel("菜单")
            }
        }
        .sheet(item: $safari) { SafariSheet(url: $0.url) }
        .confirmationDialog("转发这条微博？", isPresented: $showRepostDialog,
                            titleVisibility: .visible) {
            Button("转发") { Task { await store.repost() } }
            Button("取消", role: .cancel) {}
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .refreshable {
            await store.refreshPost()
            switch activeTab {
            case .comments: await store.loadComments()
            case .likes: await store.loadLikes(force: true)
            case .reposts: await store.loadReposts(force: true)
            }
        }
        .task {
            await store.refreshPost()
            await store.loadComments()
        }
        .onChange(of: activeTab) { _, tab in
            switch tab {
            case .comments: break
            case .likes:
                Task { await store.loadLikes() }
            case .reposts:
                Task { await store.loadReposts() }
            }
        }
        .onChange(of: commentFocused) { wasFocused, nowFocused in
            if wasFocused && !nowFocused {
                withAnimation(.easeOut(duration: 0.18)) {
                    isComposing = false
                }
            }
        }
        .onChange(of: store.commentSent) { _, sent in
            guard sent else { return }
            store.commentSent = false
            draft = ""
            replyTarget = nil
            commentFocused = false
            withAnimation(.easeOut(duration: 0.18)) {
                isComposing = false
            }
            WLToastCenter.shared.show("评论发出去了")
        }
        .onChange(of: store.commentFailed) { _, failed in
            guard failed else { return }
            store.commentFailed = false
            WLToastCenter.shared.show("没发出去。")
        }
        .onChange(of: store.repostDone) { _, done in
            guard done else { return }
            store.repostDone = false
            onRepost?()
            WLToastCenter.shared.show("已转发")
        }
        .onChange(of: store.repostFailed) { _, failed in
            guard failed else { return }
            store.repostFailed = false
            WLToastCenter.shared.show("没发出去。")
        }
        // 详情里赞过/取消，回写宿主列表（§17.4 赞态全链一致）
        .onChange(of: store.post.liked) { _, _ in
            onLikeChange?(store.post.liked, store.post.attitudesCount)
        }
    }

    // MARK: - 写侧动作

    private func openComposer(replyTo target: (id: String, name: String)?) {
        replyTarget = target
        withAnimation(.easeOut(duration: 0.18)) {
            isComposing = true
        }
        Task { @MainActor in
            await Task.yield()
            commentFocused = true
        }
    }

    private func favoritePost() {
        Task {
            let ok = await store.toggleFavorite()
            if !ok { WLToastCenter.shared.show("没收藏上。") }
        }
    }

    private func likePost() {
        Task {
            let ok = await store.toggleLike()
            if !ok { WLToastCenter.shared.show("没赞上。") }
        }
    }

    private func likeComment(_ comment: WeiboComment) {
        Task {
            let ok = await store.toggleCommentLike(comment)
            if !ok { WLToastCenter.shared.show("没赞上。") }
        }
    }

    private func sendComment() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let target = replyTarget {
            Task {
                let ok = await store.replyComment(cid: target.id, text: text)
                if ok {
                    draft = ""
                    replyTarget = nil
                    commentFocused = false
                    withAnimation(.easeOut(duration: 0.18)) {
                        isComposing = false
                    }
                    WLToastCenter.shared.show("评论发出去了")
                } else {
                    WLToastCenter.shared.show("没发出去。")
                }
            }
        } else {
            Task { await store.sendComment(text) }
        }
    }

    private func selectTab(_ tab: DetailStore.Tab) {
        withAnimation(.easeOut(duration: 0.2)) {
            activeTab = tab
        }
    }

    // MARK: - 底部浮层栏（默认收起态：胶囊「写评论...」+ 转发/点赞双圆钮；点击才展开输入与键盘）

    @ViewBuilder
    private var bottomBar: some View {
        if isComposing {
            expandedComposerBar
        } else {
            collapsedBottomBar
        }
    }

    private var collapsedBottomBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    openComposer(replyTo: replyTarget)
                } label: {
                    HStack(spacing: 6) {
                        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        let placeholder = replyTarget.map { "回复 @\($0.name)..." } ?? "写评论..."
                        Text(trimmed.isEmpty ? placeholder : trimmed)
                            .font(.system(size: 15))
                            .foregroundStyle(trimmed.isEmpty ? Color.wl.meta : Color.wl.t1)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.wl.cardBorder.opacity(0.7), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("写评论")

                Button {
                    showRepostDialog = true
                } label: {
                    Image(systemName: "arrow.2.squarepath")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.wl.t1)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.wl.cardBorder.opacity(0.7), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("转发")

                Button {
                    likePost()
                } label: {
                    Image(systemName: store.post.liked ? "heart.fill" : "heart")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(store.post.liked ? Color.wl.likeActive : Color.wl.t1)
                        .symbolEffect(.bounce, value: store.post.liked)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.wl.cardBorder.opacity(0.7), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel(store.post.liked ? "取消赞" : "赞")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background {
            LinearGradient(
                colors: [
                    Color.wl.canvas.opacity(0),
                    Color.wl.canvas.opacity(0.92),
                    Color.wl.canvas,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(.container, edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    private var expandedComposerBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.wl.hairline).frame(height: 0.5)

            if let target = replyTarget {
                HStack(spacing: 4) {
                    Text("回复 @\(target.name)：")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.wl.meta)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        replyTarget = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.wl.meta)
                            .frame(width: 28, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除回复")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            HStack(spacing: 10) {
                TextField(
                    replyTarget.map { "回复 @\($0.name)..." } ?? "写评论...",
                    text: $draft
                )
                .font(.system(size: 15))
                .foregroundStyle(Color.wl.t1)
                .submitLabel(.send)
                .focused($commentFocused)
                .onSubmit { sendComment() }
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(Color.wl.surface2, in: Capsule())
                .accessibilityLabel("评论输入框")

                Button { sendComment() } label: {
                    Text("发送")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canSend ? Color.wl.accentOn : Color.wl.t2.opacity(0.6))
                        .padding(.horizontal, 16)
                        .frame(height: 38)
                        .background(
                            canSend ? Color.wl.accent : Color.wl.surface2,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(canSend ? "发送" : "发送，已禁用")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color.wl.surface)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !store.isCommenting
    }

    // MARK: - 互动标签栏（评论 N | 赞 N | 转发 N）与列表区

    private var interactionSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            interactionTabBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)

            Group {
                switch activeTab {
                case .comments:
                    commentsContent
                case .likes:
                    likesContent
                case .reposts:
                    repostsContent
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var interactionTabBar: some View {
        HStack(alignment: .top, spacing: 26) {
            // 评论 N + 左侧热/时排序切换图标（Image 2）
            HStack(alignment: .top, spacing: 4) {
                Button {
                    if activeTab == .comments {
                        withAnimation(.easeOut(duration: 0.18)) {
                            store.sortHot.toggle()
                        }
                    } else {
                        selectTab(.comments)
                    }
                } label: {
                    Image(systemName: store.sortHot ? "thermometer.sun" : "clock")
                        .font(.system(size: 15, weight: activeTab == .comments ? .medium : .regular))
                        .foregroundStyle(activeTab == .comments ? Color.wl.t1 : Color.wl.meta)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 22, height: 22, alignment: .center)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.sortHot ? "按热度排序，轻点切换最新" : "按时间排序，轻点切换热门")

                tabButton(
                    tab: .comments,
                    title: "评论",
                    count: store.post.commentsCount,
                    onAlreadySelected: {
                        withAnimation(.easeOut(duration: 0.18)) {
                            store.sortHot.toggle()
                        }
                    }
                )
            }

            tabButton(tab: .likes, title: "赞", count: store.post.attitudesCount)
            tabButton(tab: .reposts, title: "转发", count: store.post.repostsCount)

            Spacer(minLength: 0)
        }
    }

    private func tabButton(
        tab: DetailStore.Tab,
        title: String,
        count: Int,
        onAlreadySelected: (() -> Void)? = nil
    ) -> some View {
        let isSelected = activeTab == tab
        return Button {
            if isSelected {
                onAlreadySelected?()
            } else {
                selectTab(tab)
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                VStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.wl.t1 : Color.wl.meta)

                    ZStack {
                        Color.clear.frame(width: 18, height: 2.5)
                        if isSelected {
                            Capsule()
                                .fill(Color.wl.t1)
                                .frame(width: 18, height: 2.5)
                                .matchedGeometryEffect(id: "detailTabIndicator", in: tabUnderlineNS)
                        }
                    }
                }
                Text(Self.formatTabCount(count))
                    .font(.system(size: 15, weight: isSelected ? .medium : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.wl.t1 : Color.wl.meta)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(count)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func formatTabCount(_ count: Int) -> String {
        if count >= 100_000_000 {
            let v = String(format: "%.1f", Double(count) / 100_000_000)
            return (v.hasSuffix(".0") ? String(v.dropLast(2)) : v) + "亿"
        }
        if count >= 10_000 {
            let v = String(format: "%.1f", Double(count) / 10_000)
            return (v.hasSuffix(".0") ? String(v.dropLast(2)) : v) + "万"
        }
        return "\(count)"
    }

    // MARK: - 评论列表

    @ViewBuilder
    private var commentsContent: some View {
        if !store.comments.isEmpty {
            ForEach(store.comments) { comment in
                CommentRow(
                    comment: comment,
                    onReplyTap: { tapped in
                        openComposer(replyTo: (id: tapped.id,
                                               name: tapped.user?.screenName ?? ""))
                    },
                    onLike: { tapped in likeComment(tapped) }
                )
            }
            commentsFooter
        } else if store.isLoadingComments || store.isLoadingPost {
            ProgressView()
                .tint(Color.wl.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
        } else if store.commentsError != nil {
            tabErrorView(message: "评论加载失败") {
                Task { await store.loadComments() }
            }
        } else {
            tabEmptyView("还没有评论")
        }
    }

    @ViewBuilder
    private var commentsFooter: some View {
        if store.isLoadingComments {
            ProgressView()
                .tint(Color.wl.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        } else if !store.commentsEnd {
            Button {
                Task { await store.loadMoreComments() }
            } label: {
                Text("查看更多评论")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.wl.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 赞列表

    @ViewBuilder
    private var likesContent: some View {
        if !store.likes.isEmpty {
            ForEach(store.likes) { item in
                DetailLikeRow(item: item)
            }
            if store.isLoadingLikes {
                ProgressView()
                    .tint(Color.wl.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else if !store.likesEnd {
                Button {
                    Task { await store.loadMoreLikes() }
                } label: {
                    Text("查看更多赞")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.wl.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        } else if store.isLoadingLikes || !store.likesLoaded {
            ProgressView()
                .tint(Color.wl.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
        } else if store.likesError != nil {
            tabErrorView(message: "赞列表加载失败") {
                Task { await store.loadLikes(force: true) }
            }
        } else {
            tabEmptyView("还没有赞")
        }
    }

    // MARK: - 转发列表

    @ViewBuilder
    private var repostsContent: some View {
        if !store.reposts.isEmpty {
            ForEach(store.reposts) { repost in
                DetailRepostRow(post: repost) {
                    navigate(repost)
                }
            }
            if store.isLoadingReposts {
                ProgressView()
                    .tint(Color.wl.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else if !store.repostsEnd {
                Button {
                    Task { await store.loadMoreReposts() }
                } label: {
                    Text("查看更多转发")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.wl.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        } else if store.isLoadingReposts || !store.repostsLoaded {
            ProgressView()
                .tint(Color.wl.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
        } else if store.repostsError != nil {
            tabErrorView(message: "转发列表加载失败") {
                Task { await store.loadReposts(force: true) }
            }
        } else {
            tabEmptyView("还没有转发")
        }
    }

    private func tabErrorView(message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t2)
            Button(action: retry) {
                Text("重试")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.wl.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private func tabEmptyView(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 14))
            .foregroundStyle(Color.wl.t3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
    }
}

// MARK: - 评论行（Image 2 两列舒朗排布：左 35 头像，右 昵称+粉丝牌 / 正文 / 日期·属地+回复+右下心形赞）

private struct CommentRow: View {
    let comment: WeiboComment
    var onReplyTap: ((WeiboComment) -> Void)? = nil
    var onLike: ((WeiboComment) -> Void)? = nil

    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var mediaPresenter: MediaPresenter
    @State private var repliesExpanded = false

    private let avatarSize: CGFloat = 35
    private let columnSpacing: CGFloat = 11

    /// 服务端 replyCount（total_number）常大于已下发条数，计数取大的。
    private var replyTotal: Int { max(comment.replyCount, comment.replyList.count) }
    private var visibleReplies: [WeiboComment] {
        repliesExpanded ? comment.replyList : Array(comment.replyList.prefix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: columnSpacing) {
                RemoteImage(
                    url: comment.user?.avatar.flatMap(URL.init(string:)),
                    aspect: 1,
                    bucket: .avatar
                )
                .frame(width: avatarSize, height: avatarSize)
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.wl.hairline.opacity(0.4), lineWidth: 0.5)
                }
                .contentShape(.rect)
                .onTapGesture { openUser() }

                VStack(alignment: .leading, spacing: 6) {
                    // Line 1：柔和次深色昵称 + 可选粉丝牌胶囊（无数据时干净省略）
                    HStack(alignment: .center, spacing: 6) {
                        Text(comment.user?.screenName ?? "未知用户")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Color.wl.t2)
                            .lineLimit(1)
                            .contentShape(.rect)
                            .onTapGesture { openUser() }

                        if let badge = comment.fanBadge {
                            FanBadgePill(badge: badge)
                        }

                        Spacer(minLength: 0)
                    }

                    // Line 2：主正文（保留行内表情与链接点击分发）
                    WLRichText(
                        attrString: WLText.attributed(from: comment.textHTML),
                        fontSize: 15.5,
                        lineSpacing: 4,
                        onLinkTap: { openURL($0) },
                        onTextTap: { onReplyTap?(comment) }
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(comment.plainText)

                    if let pic = comment.pic {
                        CommentPicThumb(media: pic, mediaPresenter: mediaPresenter)
                            .padding(.top, 2)
                    }

                    // Line 3：左侧「日期 · 来自 属地   回复」+ 右侧贴边心形赞
                    metaLine
                }
                .background(
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { onReplyTap?(comment) }
                )
            }

            // 楼中楼回复块：左缘与父评论正文列齐平
            if !visibleReplies.isEmpty || (replyTotal > 2 && !repliesExpanded) {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(visibleReplies) { reply in
                        ReplyRow(reply: reply, onReplyTap: onReplyTap)
                    }
                    if replyTotal > 2, !repliesExpanded {
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                repliesExpanded = true
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("查看 \(replyTotal) 条回复")
                                    .font(.system(size: 13, weight: .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(Color.wl.accent)
                            .frame(minHeight: 26, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.wl.nestedSurface,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.wl.nestedBorder.opacity(0.75), lineWidth: 0.5)
                }
                .padding(.leading, avatarSize + columnSpacing)
                .padding(.top, 8)
            }
        }
        .padding(.vertical, 12)
    }

    private var metaLine: some View {
        HStack(alignment: .center, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                if let text = dateAndRegionText {
                    Text(text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.wl.meta)
                        .lineLimit(1)
                }

                Button {
                    onReplyTap?(comment)
                } label: {
                    Text("回复")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.wl.t2)
                        .frame(minHeight: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("回复 \(comment.user?.screenName ?? "")")
            }

            Spacer(minLength: 8)

            Button {
                onLike?(comment)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: comment.liked ? "heart.fill" : "heart")
                        .font(.system(size: 14))
                        .symbolEffect(.bounce, value: comment.liked)
                    Text("\(comment.likeCount)")
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                }
                .foregroundStyle(comment.liked ? Color.wl.likeActive : Color.wl.meta)
                .frame(minWidth: 36, minHeight: 28, alignment: .trailing)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(comment.liked ? "已赞，\(comment.likeCount) 次赞" : "赞 \(comment.likeCount)")
            .accessibilityHint("双击点赞")
        }
        .padding(.top, 1)
    }

    /// 拼装「11月25日 · 来自 上海」；无 IP 属地时干净省略「· 来自 ...」。
    private var dateAndRegionText: String? {
        let dateText = wlFormatCommentDate(createdAt: comment.createdAt, raw: comment.createdAtRaw)
        var parts: [String] = []
        if let dateText, !dateText.isEmpty {
            parts.append(dateText)
        }
        if let region = comment.ipRegion, !region.isEmpty {
            parts.append("来自 \(region)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func openUser() {
        guard let uid = comment.user?.id else { return }
        openURL(WLDeepLink.uidURL(uid))
    }
}

@MainActor
private func wlFormatCommentDate(createdAt: Date?, raw: String?) -> String? {
    if let createdAt {
        return WLTime.comment(createdAt)
    }
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    // 时序流 /api/comments/show 常下发 "10-07" 短串：转成「10月7日」与 Image 2 对齐
    let segments = trimmed.split(separator: "-")
    if segments.count == 2, let m = Int(segments[0]), let d = Int(segments[1]),
       (1...12).contains(m), (1...31).contains(d) {
        return "\(m)月\(d)日"
    }
    return trimmed
}

// MARK: - 粉丝牌胶囊（铁粉蓝 / 金粉金 / 钻粉紫，仅在模型有值时展示）

private struct FanBadgePill: View {
    let badge: WeiboFanBadge

    var body: some View {
        HStack(spacing: 2.5) {
            if let icon = iconName {
                Image(systemName: icon)
                    .font(.system(size: 7.5, weight: .bold))
            }
            Text(badge.label)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 4))
        .accessibilityLabel(badge.label)
    }

    private var iconName: String? {
        switch badge.kind {
        case .iron: return "diamond.fill"
        case .gold: return "crown.fill"
        case .diamond: return "sparkles"
        case .other: return nil
        }
    }

    private var backgroundColor: Color {
        switch badge.kind {
        case .iron:
            return Color(uiColor: WL.dyn(0x3D8AE5, 0x5CA6F9))
        case .gold:
            return Color(uiColor: WL.dyn(0xD99B26, 0xF5B93B))
        case .diamond:
            return Color(uiColor: WL.dyn(0x7E64E6, 0x8B72F2))
        case .other:
            return Color.wl.surface2
        }
    }

    private var foregroundColor: Color {
        switch badge.kind {
        case .iron, .gold, .diamond:
            return .white
        case .other:
            return Color.wl.t2
        }
    }
}

// MARK: - 楼中楼回复行

private struct ReplyRow: View {
    let reply: WeiboComment
    var onReplyTap: ((WeiboComment) -> Void)? = nil

    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var mediaPresenter: MediaPresenter

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RemoteImage(
                url: reply.user?.avatar.flatMap(URL.init(string:)),
                aspect: 1,
                bucket: .avatar
            )
            .frame(width: 22, height: 22)
            .clipShape(Circle())
            .contentShape(.rect)
            .onTapGesture { openUser() }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(reply.user?.screenName ?? "未知用户")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.wl.t2)
                        .lineLimit(1)
                        .contentShape(.rect)
                        .onTapGesture { openUser() }
                    if let badge = reply.fanBadge {
                        FanBadgePill(badge: badge)
                    }
                }
                WLRichText(
                    attrString: WLText.attributed(from: reply.textHTML),
                    fontSize: 14,
                    lineSpacing: 3,
                    onLinkTap: { openURL($0) },
                    onTextTap: { onReplyTap?(reply) }
                )
                .accessibilityLabel(reply.plainText)
                if let pic = reply.pic {
                    CommentPicThumb(media: pic, mediaPresenter: mediaPresenter)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { onReplyTap?(reply) }
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(reply.user?.screenName ?? "") 回复：\(String(reply.plainText.prefix(40)))"
        )
    }

    private func openUser() {
        guard let uid = reply.user?.id else { return }
        openURL(WLDeepLink.uidURL(uid))
    }
}

// MARK: - 赞分段行（两列对齐）

private struct DetailLikeRow: View {
    let item: WeiboAttitude
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            RemoteImage(
                url: item.user?.avatar.flatMap(URL.init(string:)),
                aspect: 1,
                bucket: .avatar
            )
            .frame(width: 35, height: 35)
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(Color.wl.hairline.opacity(0.4), lineWidth: 0.5)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.user?.screenName ?? "未知用户")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.wl.t1)
                        .lineLimit(1)
                    if item.user?.verified == true {
                        WLVerifiedBadge(size: 13)
                    }
                }
                if let bio = item.user?.description, !bio.isEmpty {
                    Text(bio)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.wl.meta)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let dateText = wlFormatCommentDate(createdAt: item.createdAt, raw: item.createdAtRaw) {
                Text(dateText)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.wl.meta)
            }
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
        .onTapGesture {
            guard let uid = item.user?.id else { return }
            openURL(WLDeepLink.uidURL(uid))
        }
    }
}

// MARK: - 转发分段行（两列对齐，点行进转发帖详情）

private struct DetailRepostRow: View {
    let post: WeiboPost
    let onOpenDetail: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            RemoteImage(
                url: post.user?.avatar.flatMap(URL.init(string:)),
                aspect: 1,
                bucket: .avatar
            )
            .frame(width: 35, height: 35)
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(Color.wl.hairline.opacity(0.4), lineWidth: 0.5)
            }
            .contentShape(.rect)
            .onTapGesture { openUser() }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(post.user?.screenName ?? "未知用户")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Color.wl.t2)
                        .lineLimit(1)
                    if post.user?.verified == true {
                        WLVerifiedBadge(size: 12.5)
                    }
                }
                .contentShape(.rect)
                .onTapGesture { openUser() }

                let text = post.plainText.isEmpty ? "转发微博" : post.textHTML
                WLRichText(
                    attrString: WLText.attributed(from: text),
                    fontSize: 15,
                    lineSpacing: 4,
                    onLinkTap: { openURL($0) },
                    onTextTap: onOpenDetail
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                if let date = post.createdAt {
                    Text(WLTime.comment(date))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.wl.meta)
                        .padding(.top, 1)
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(.rect)
        .onTapGesture(perform: onOpenDetail)
    }

    private func openUser() {
        guard let uid = post.user?.id else { return }
        openURL(WLDeepLink.uidURL(uid))
    }
}

// MARK: - 评论附图缩略（pic 对象形状，与「查看图片」文字锚点并存）

private struct CommentPicThumb: View {
    let media: WeiboMedia
    let mediaPresenter: MediaPresenter
    @State private var rawRatio: CGFloat?

    init(media: WeiboMedia, mediaPresenter: MediaPresenter) {
        self.media = media
        self.mediaPresenter = mediaPresenter
        let url = (media.small ?? media.large).flatMap(URL.init(string:))
        let initial = media.aspectRatio ?? url.flatMap { WeiboImageLoader.shared.cachedAspectRatio(for: $0) }
        _rawRatio = State(initialValue: initial)
    }

    var body: some View {
        let url = (media.small ?? media.large).flatMap(URL.init(string:))
        let spec = WLMediaLayout.singleImage(ratio: rawRatio, context: .comment)
        RemoteImage(
            url: url,
            aspect: spec.aspectRatio,
            bucket: .thumb,
            cropAlignment: spec.cropAlignment,
            cornerRadius: 8,
            onImage: { image in
                let ratio = url.flatMap { WeiboImageLoader.shared.cachedAspectRatio(for: $0) }
                    ?? (image.size.width / max(image.size.height, 1))
                if rawRatio == nil || abs((rawRatio ?? 0) - ratio) > 0.02 {
                    rawRatio = ratio
                }
            }
        )
        .frame(maxWidth: spec.maxWidth, alignment: .leading)
        .overlay(alignment: .bottomLeading) {
            if spec.isLongImage {
                Text("长图")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(.rect)
        .onTapGesture {
            mediaPresenter.showPhoto(media: [media], index: 0)
        }
        .accessibilityLabel(spec.isLongImage ? "评论长图，双击查看" : "评论附图，双击查看")
    }
}
