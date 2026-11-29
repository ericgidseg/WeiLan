import SwiftUI

// MARK: - 搜索（屏 8，spec §16.1）

/// 系统 `.searchable` + 「微博|用户」胶囊分段（pin 在搜索框下 8pt）。
/// 未输入态：历史 + 热搜入口；结果态两段各自翻页。
/// 历史单删：SearchStore 只有 commit/clear 公开 API——按「保序重放」
/// （clearHistory 再逆序 commit）落 UserDefaults，不重写磁盘键。
struct SearchView: View {
    @StateObject private var store = SearchStore()
    @Environment(\.wlNavigate) private var navigate
    /// 趋势屏点榜词进来时预填的搜索词（spec §19）：进页即设词并直接搜。
    var initialTerm: String? = nil
    /// 防止 initialTerm 在视图重建时重复触发搜索。
    @State private var didApplyInitialTerm = false
    /// 跨标签切换（spec §22：热搜行 → 趋势标签）
    @Environment(\.wlSelectTab) private var selectTab
    /// §17.2 转发确认弹窗的目标微博。
    @State private var repostTarget: WeiboPost?

    /// 热搜行点后回这里：设词 + 直接搜（HotListView 自己 dismiss）。
    private var pickWord: (String) -> Void {
        { word in
            store.query = word
            store.activeTab = .posts
            Task { await store.search() }
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                // spec v1.6：分段挪进滚动内容第一行——滚下去跟搜索框一起走，
                // 不再钉在屏幕上。未输入态不出现（没有结果可切），保未输入态原样。
                if store.searched {
                    CapsuleSegment(
                        selection: $store.activeTab,
                        options: [(SearchStore.Tab.posts, "微博"), (SearchStore.Tab.users, "用户")]
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)   // spec §16.1：分段在搜索框下 8pt
                    .padding(.bottom, 10)
                }
                content
            }
        }
        .background(Color.wl.canvas)
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        // 常显搜索框：未搜态立即可输入，结果态也随时可见当前关键词并一键修改。
        .searchable(
            text: $store.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜微博"
        )
        .searchSuggestions {
            ForEach(store.suggestions, id: \.self) { word in
                Text(word).searchCompletion(word)
            }
        }
        .onSubmit(of: .search) {
            Task { await store.search() }
        }
        .task {
            // spec §19：趋势屏点榜词 → 预填直出结果。一次性，进页即搜。
            guard !didApplyInitialTerm, let term = initialTerm else { return }
            didApplyInitialTerm = true
            store.query = term
            store.activeTab = .posts
            await store.search()
        }
        .onChange(of: store.query) { _, _ in
            store.refreshSuggestions()
        }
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

    /// §17.4 赞翻面：失败才弹 toast（成功无 toast，copy.md）。
    private func likePost(_ post: WeiboPost) {
        Task {
            let ok = await store.like(post)
            if !ok { WLToastCenter.shared.show("没赞上。") }
        }
    }

    // MARK: - 三态

    @ViewBuilder
    private var content: some View {
        if !store.searched {
            unsearchedContent
        } else {
            resultContent
        }
    }

    // MARK: 未输入态：hint + 历史 + 热搜入口

    private var unsearchedContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("输入关键词搜微博或用户")
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t3)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)

            if !store.history.isEmpty {
                HStack {
                    Text("搜索历史")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.wl.t1)
                    Spacer()
                    Button {
                        store.clearHistory()
                    } label: {
                        Text("清空")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.wl.t2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 24)
                .padding(.bottom, 8)

                ForEach(Array(store.history.enumerated()), id: \.element) { index, word in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.wl.hairline)
                            .frame(height: 0.5)
                            .padding(.leading, 40)
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "clock")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.wl.t3)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        Text(word)
                            .font(.system(size: 16))
                            .foregroundStyle(Color.wl.t1)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                            .onTapGesture { pickWord(word) }
                            .accessibilityLabel("历史搜索 \(word)")
                            .accessibilityHint("双击搜索")
                        Button {
                            removeHistory(word)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.wl.t3)
                                .frame(width: 44, height: 44, alignment: .trailing)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("历史搜索 \(word)，双击删除")
                    }
                    .padding(.horizontal, 16)
                }

                Rectangle()
                    .fill(Color.wl.hairline)
                    .frame(height: 0.5)
                    .padding(.top, 4)
            }

            // 热搜入口（spec §16.1：flame accent + 热搜 16 t1 + chevron t3）
            // v1.7 §22：屏 9 不再是独立 push 屏——热搜搬进了趋势标签，
            // 这里点行 = 切标签到趋势（不再是 NavigationLink）。
            Button {
                selectTab(1)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "flame")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.wl.accent)
                        .frame(width: 16)
                    Text("热搜")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.wl.t1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t3)
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .accessibilityLabel("打开热搜榜")
        }
    }

    /// 单删：直走 store.removeHistory（单次落盘，避免 N+1 次写 UserDefaults）。
    private func removeHistory(_ word: String) {
        withAnimation(.easeOut(duration: 0.16)) {
            store.removeHistory(word)
        }
    }

    // MARK: 结果态

    @ViewBuilder
    private var resultContent: some View {
        let activePosts = store.activeTab == .posts
        let itemsEmpty = activePosts ? store.posts.isEmpty : store.users.isEmpty
        let itemsEnd = activePosts ? store.postsEnd : store.usersEnd

        if store.isSearching && itemsEmpty {
            ProgressView()
                .tint(Color.wl.accent)
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
        } else if store.error != nil && itemsEmpty {
            VStack(spacing: 12) {
                Text("没搜出来。")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.wl.t2)
                Button {
                    Task { await store.search() }
                } label: {
                    Text("重试")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.wl.accentOn)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                        .background(Color.wl.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        } else if itemsEmpty {
            // 「没找到。换个词试试，或看看热搜。」——「热搜」accent 可点进屏 9
            VStack(spacing: 2) {
                Text("没找到。换个词试试，或看看")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.wl.t2)
                // v1.7 §22：热搜在趋势标签里，这里同样是切标签不 push。
                Button {
                    selectTab(1)
                } label: {
                    Text("热搜")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.wl.accent)
                        + Text("。")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.wl.t2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开热搜榜")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        } else if activePosts {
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
            sentinel(isLoadingMore: store.isLoadingMore, reachedEnd: itemsEnd,
                     hasError: store.error != nil, count: store.posts.count)
        } else {
            ForEach(Array(store.users.enumerated()), id: \.element.id) { index, user in
                if index > 0 {
                    Rectangle()
                        .fill(Color.wl.hairline.opacity(0.65))
                        .frame(height: 0.5)
                        .padding(.leading, 66)
                }
                NavigationLink(value: UserLink(uid: user.id)) {
                    UserRow(user: user).padding(.horizontal, 16)
                }
                .buttonStyle(.plain)
            }
            sentinel(isLoadingMore: store.isLoadingMore, reachedEnd: itemsEnd,
                     hasError: store.error != nil, count: store.users.count)
        }
    }

    /// 与 FeedView 同款哨兵：转圈 / 就这些了 / 失败重试 / 透明触发位。
    private func sentinel(isLoadingMore: Bool, reachedEnd: Bool,
                          hasError: Bool, count: Int) -> some View {
        Group {
            if isLoadingMore {
                ProgressView().tint(Color.wl.accent)
            } else if reachedEnd {
                Text("就这些了")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
            } else if hasError {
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
        .task(id: "\(store.activeTab.rawValue)-\(count)") {
            guard count > 0, store.error == nil else { return }
            await store.loadMore()
        }
    }
}
