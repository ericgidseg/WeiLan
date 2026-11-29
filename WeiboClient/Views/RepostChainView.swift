import SwiftUI

// MARK: - 转发链（屏 12，spec §16.5）

/// 顶部「原微博」区头 + compact StatusCard（≤3 行、只留计数行、非链接化），
/// 下接转发条列表：32 头像 + 名 15 Semibold + 转发言 15 + 时间 12 t3。
/// 条整行进详情；头像/名走 weilan://uid 深链进屏 10（不嵌 NavigationLink）。
struct RepostChainView: View {
    @StateObject private var store: RepostStore
    private let post: WeiboPost
    @State private var loadedOnce = false
    /// §17.2 转发确认弹窗的目标（紧凑卡「转发 N」/链行自带的转发钮）。
    @State private var repostTarget: WeiboPost?

    init(post: WeiboPost) {
        self.post = post
        _store = StateObject(wrappedValue: RepostStore(postID: post.id))
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                originalSection
                repostsSection
            }
        }
        .background(Color.wl.canvas)
        .navigationTitle("转发")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.refresh()
            loadedOnce = true
        }
        .refreshable { await store.refresh() }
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
    }

    /// 转发确认窗绑的是「有目标就显」的 Bool 桥。
    private var repostBinding: Binding<Bool> {
        Binding(
            get: { repostTarget != nil },
            set: { if !$0 { repostTarget = nil } }
        )
    }

    // MARK: - 原微博（紧凑卡，不进详情）

    private var originalSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("原微博")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.wl.t1)
                .padding(.top, 14)
                .padding(.bottom, 6)

            StatusCard(post: post, variant: .compact,
                       onRepost: { repostTarget = post })
        }
        .padding(.horizontal, 16)
    }

    // MARK: - 转发条

    @ViewBuilder
    private var repostsSection: some View {
        Rectangle()
            .fill(Color.wl.dividerBand)
            .frame(height: 6)
            .padding(.top, 12)

        if !store.reposts.isEmpty {
            ForEach(Array(store.reposts.enumerated()), id: \.element.id) { index, repost in
                if index > 0 {
                    Rectangle()
                        .fill(Color.wl.hairline.opacity(0.65))
                        .frame(height: 0.5)
                        .padding(.leading, 58)
                }
                NavigationLink(value: repost) {
                    RepostRow(post: repost,
                              onRepost: { repostTarget = repost })
                }
                .buttonStyle(.plain)
            }
            sentinel
        } else if store.isLoading || !loadedOnce {
            ProgressView()
                .tint(Color.wl.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        } else if store.error != nil {
            VStack(spacing: 8) {
                Text("没刷出来。")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.wl.t2)
                Button {
                    Task { await store.refresh() }
                } label: {
                    Text("重试")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.wl.accent)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        } else {
            Text("还没有转发")
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
        }
    }

    private var sentinel: some View {
        Group {
            if store.isLoadingMore {
                ProgressView().tint(Color.wl.accent)
            } else if store.reachedEnd {
                Text("就这些了")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
            } else if store.error != nil {
                Button {
                    Task { await store.loadMore() }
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
        .task(id: store.reposts.count) {
            guard !store.reposts.isEmpty, store.error == nil else { return }
            await store.loadMore()
        }
    }
}

// MARK: - 转发条行

/// 32 头像 + 名 15 Semibold + 转发言 15 t1（#/@/链接 accent 可点）+ 时间 12 t3。
/// 头像与名 openURL(weilan://uid/…) 跳屏 10——行外层是 NavigationLink，
/// 内嵌 tap 用 onTapGesture 而非再嵌 link（同 PicsGrid 先例）。
private struct RepostRow: View {
    let post: WeiboPost
    /// §17.2：链上转发条自身的转发入口（元行里的小转发钮）。
    var onRepost: (() -> Void)? = nil
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RemoteImage(
                url: post.user?.avatar.flatMap(URL.init(string:)),
                aspect: 1,
                bucket: .avatar
            )
            .frame(width: 32, height: 32)
            .clipShape(Circle())
            .contentShape(.rect)
            .onTapGesture { openUser() }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(post.user?.screenName ?? "未知用户")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.wl.t1)
                        .lineLimit(1)
                    if post.user?.verified == true {
                        WLVerifiedBadge(size: 12)
                    }
                }
                .contentShape(.rect)
                .onTapGesture { openUser() }

                if !post.plainText.isEmpty {
                    // v1.8c：转发言换 WLRichText——SwiftUI Text 里 @/话题是
                    // 死链，表情也不出图；UIKit 底座按字形分发链接点击。
                    WLRichText(
                        attrString: WLText.attributed(from: post.textHTML),
                        fontSize: 15,
                        lineSpacing: 4,
                        onLinkTap: { openURL($0) },
                        onTextTap: nil
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // 元行：时间 12 t3 · 转发钮（arrow.triangle.2.circlepath 15 + N）
                HStack(spacing: 4) {
                    if let date = post.createdAt {
                        Text(WLTime.relative(date))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.wl.t3)
                        Text("·")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.wl.t3)
                    }
                    Image(systemName: "arrow.2.squarepath")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.wl.t3)
                    if post.repostsCount > 0 {
                        Text("\(post.repostsCount)")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.wl.t3)
                    }
                }
                .padding(.top, 2)
                .contentShape(.rect)
                .onTapGesture { onRepost?() }
                .accessibilityLabel("转发 \(post.repostsCount)")
                .accessibilityHint("双击转发")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private func openUser() {
        guard let uid = post.user?.id else { return }
        openURL(WLDeepLink.uidURL(uid))
    }
}
