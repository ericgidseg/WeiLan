import SwiftUI
import UIKit

// MARK: - 个人主页（屏 10，spec §16.3）

/// 头部 16pt 边距不卡片化：64 头像 + 名 20 Semibold + 认证 + 简介 ≤2 行；
/// 统计行「微博 N · 关注 N · 粉丝 N」（关注/粉丝可点进屏 11，微博只读）；
/// hairline 下微博流复用 StatusCard + 哨兵。
/// 一期无关注钮（spec §16.3 未列）；关注钮已有 ProfileStore.toggleFollow 预留。
struct ProfileView: View {
    @StateObject private var store: ProfileStore
    @Environment(\.wlNavigate) private var navigate
    @State private var safari: SafariURL?
    /// §17.2 转发确认弹窗的目标微博。
    @State private var repostTarget: WeiboPost?
    /// 首次 refresh 完成前不亮空态（store 无 loaded 标记，view 侧记一笔）。
    @State private var loadedOnce = false

    init(uid: String) {
        _store = StateObject(wrappedValue: ProfileStore(uid: uid))
    }

    private var profileURL: URL {
        URL(string: "https://m.weibo.cn/u/\(store.uid)")!
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                header
                Rectangle().fill(Color.wl.dividerBand).frame(height: 6)
                postsSection
            }
        }
        .background(Color.wl.canvas)
        .navigationTitle(store.user?.screenName ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // 2026-11-26 菜单定稿（§25.2）：系统紧凑菜单锚定按钮旁。
                Menu {
                    Button("在微博上打开主页") { safari = SafariURL(profileURL) }
                    Button("复制主页链接") { UIPasteboard.general.url = profileURL }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.wl.t2)
                }
                .accessibilityLabel("菜单")
            }
        }
        .sheet(item: $safari) { SafariSheet(url: $0.url) }
        .confirmationDialog("转发这条微博？", isPresented: repostBinding,
                            titleVisibility: .visible) {
            Button("转发") {
                guard let target = repostTarget else { return }
                Task {
                    let ok = await store.repost(target)
                    WLToastCenter.shared.show(ok ? "已转发" : "没发出去。")
                }
            }
            Button("取消", role: .cancel) {}
        }
        .task {
            await store.refresh()
            loadedOnce = true
        }
        .refreshable { await store.refresh() }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                if store.user == nil {
                    // 资料未回前给中性占位——RemoteImage(nil) 会亮错误块
                    Circle()
                        .fill(Color.wl.surface2)
                        .frame(width: 64, height: 64)
                } else {
                    RemoteImage(
                        url: store.user?.avatar.flatMap(URL.init(string:)),
                        aspect: 1,
                        bucket: .avatar
                    )
                    .frame(width: 64, height: 64)
                    .clipShape(Circle())
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(store.user?.screenName ?? "…")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.wl.t1)
                            .lineLimit(1)
                        if store.user?.verified == true {
                            WLVerifiedBadge(size: 15)
                        }
                    }
                    if let reason = store.user?.verifiedReason, !reason.isEmpty {
                        Text(reason)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.wl.t2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            if let bio = store.user?.description, !bio.isEmpty {
                Text(bio)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.wl.t2)
                    .lineSpacing(3)
                    .lineLimit(2)
            }

            // 独立满宽统计行（对齐 MineHeaderCard 与 spec §16.3，避免大数字与头像同行溢出截断）
            statsRow
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    /// 「微博 N · 关注 N · 粉丝 N」：数字 17 Semibold t1（千分位 + 等宽数字）、词 13 t2。
    private var statsRow: some View {
        HStack(spacing: 8) {
            stat(word: "微博", count: store.user?.statusesCount)
            dot
            NavigationLink(value: RelationLink(uid: store.uid,
                                               kind: .following, title: "关注")) {
                stat(word: "关注", count: store.user?.friendsCount)
                    .frame(minHeight: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            dot
            NavigationLink(value: RelationLink(uid: store.uid,
                                               kind: .followers, title: "粉丝")) {
                stat(word: "粉丝", count: store.user?.followersCount)
                    .frame(minHeight: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
    }

    private var dot: some View {
        Text("·")
            .font(.system(size: 13))
            .foregroundStyle(Color.wl.t3)
    }

    private func stat(word: String, count: Int?) -> some View {
        HStack(spacing: 4) {
            Text(count?.formatted(.number) ?? "—")
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.wl.t1)
            Text(word)
                .font(.system(size: 13))
                .foregroundStyle(Color.wl.t2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(word == "微博" ? "微博 \(count ?? 0) 条" : "\(word) \(count ?? 0) 人")
    }

    // MARK: - 微博流

    @ViewBuilder
    private var postsSection: some View {
        Text("微博")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.wl.t1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)

        if !store.posts.isEmpty {
            ForEach(Array(store.posts.enumerated()), id: \.element.id) { index, post in
                if index > 0 {
                    Rectangle().fill(Color.wl.hairline.opacity(0.65)).frame(height: 0.5)
                }
                StatusCard(
                    post: post,
                    onComment: {
                        navigate(DetailLink(post: post, focusComment: true))
                    },
                    onLike: { likePost(post) },
                    onRepost: { repostTarget = post }
                )
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .contentShape(.rect)
                .onTapGesture {
                    navigate(post)
                }
            }
            sentinel
        } else if store.isLoadingPosts || !loadedOnce {
            ProgressView()
                .tint(Color.wl.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        } else if let error = store.error {
            if isRestricted(error) {
                // 他人设私/半年可见 → api errno（spec §16.3「内容不公开」）
                Text("内容不公开")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.wl.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
            } else {
                postsError
            }
        } else {
            Text("还没有微博")
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        }
    }

    /// 资料拿到了但列表被 errno 拒（未关注不可见等）——按「内容不公开」收。
    private func isRestricted(_ error: WeiboError) -> Bool {
        guard store.user != nil, case .api = error else { return false }
        return true
    }

    private var postsError: some View {
        VStack(spacing: 8) {
            Text("没刷出来。")
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t2)
            Button {
                Task { await store.refreshPosts() }
            } label: {
                Text("重试")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.wl.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    /// 转发确认窗绑的是「有目标就显」的 Bool 桥。
    private var repostBinding: Binding<Bool> {
        Binding(
            get: { repostTarget != nil },
            set: { if !$0 { repostTarget = nil } }
        )
    }

    /// §17.4 赞翻面：失败才弹 toast（成功无 toast，copy.md）。
    private func likePost(_ post: WeiboPost) {
        Task {
            let ok = await store.like(post)
            if !ok { WLToastCenter.shared.show("没赞上。") }
        }
    }

    private var sentinel: some View {
        Group {
            if store.isLoadingPosts {
                ProgressView().tint(Color.wl.accent)
            } else if store.postsEnd {
                Text("就这些了")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
            } else if store.error != nil {
                Button {
                    Task { await store.loadMorePosts() }
                } label: {
                    HStack(spacing: 4) {
                        Text("没刷出来。").foregroundStyle(Color.wl.t2)
                        Text("重试").foregroundStyle(Color.wl.accent)
                    }
                    .font(.system(size: 13))
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .task(id: store.posts.count) {
            guard !store.posts.isEmpty, store.error == nil else { return }
            await store.loadMorePosts()
        }
    }
}

// MARK: - @昵称 落地页（spec §6/§16.3：正文 @用户 链接跳主页）

/// 正文里的 `@昵称` 只有名字没有 uid——拿 `searchUsers` 换第一条命中进主页。
/// 解出前显示一行菊花；解出后页面本体就是 ProfileView（pop 直接回上一层）。
struct MentionProfileView: View {
    let name: String
    @State private var resolvedUID: String?
    @State private var failed = false

    var body: some View {
        Group {
            if let resolvedUID {
                ProfileView(uid: resolvedUID)
            } else {
                VStack(spacing: 12) {
                    if failed {
                        Text("没找到这个人")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.wl.t2)
                        Button {
                            failed = false
                            Task { await resolve() }
                        } label: {
                            Text("重试")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.wl.accent)
                        }
                        .buttonStyle(.plain)
                    } else {
                        ProgressView().tint(Color.wl.accent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.wl.canvas)
            }
        }
        .navigationTitle("@\(name)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await resolve() }
    }

    private func resolve() async {
        guard resolvedUID == nil else { return }
        #if DEBUG
        // 假数据复核：昵称解 uid 不走网络（接口本身没有 fixture 短路），
        // 命中 fixture 用户表直接解出——@链点击才能落到屏 10。
        if DebugFixtures.enabled, let fixtureUser = DebugFixtures.fixtureUser(named: name) {
            resolvedUID = fixtureUser.id
            return
        }
        #endif
        do {
            let page = try await WeiboApi.shared.searchUsers(query: name, page: 1)
            if let user = page.payload.first {
                resolvedUID = user.id
            } else {
                failed = true
            }
        } catch let e as WeiboError {
            if case .needsLogin = e { SessionStore.shared.handleNeedsLogin() }
            failed = true
        } catch {
            failed = true
        }
    }
}
