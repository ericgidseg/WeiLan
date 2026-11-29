import SwiftUI

// MARK: - 关注 / 粉丝列表（屏 11，spec §16.4）

/// UserRow 60pt 行 + hairline；游标翻页。行点进屏 10。
/// 支持两种入口：主页直进单段（`showSegment == false`），「我的」合并行进顶部分段
/// 切换（`showSegment == true`，spec §20，关注/粉丝各持独立 store 保活）。
struct UserListView: View {
    @StateObject private var followingStore: RelationStore
    @StateObject private var followersStore: RelationStore
    @State private var activeKind: WeiboApi.RelationKind
    private let title: String
    private let showSegment: Bool

    init(uid: String, kind: WeiboApi.RelationKind, title: String, showSegment: Bool = false) {
        _followingStore = StateObject(wrappedValue: RelationStore(uid: uid, kind: .following))
        _followersStore = StateObject(wrappedValue: RelationStore(uid: uid, kind: .followers))
        _activeKind = State(initialValue: kind)
        self.title = title
        self.showSegment = showSegment
    }

    private var activeStore: RelationStore {
        activeKind == .following ? followingStore : followersStore
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if showSegment {
                    CapsuleSegment(
                        selection: $activeKind,
                        options: [
                            (WeiboApi.RelationKind.following, "关注"),
                            (WeiboApi.RelationKind.followers, "粉丝"),
                        ]
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                }
                RelationListContent(
                    store: activeStore,
                    emptyText: activeKind == .following ? "还没有关注" : "还没有粉丝"
                )
            }
        }
        .background(Color.wl.bg)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: activeKind) {
            if !activeStore.loaded {
                await activeStore.refresh()
            }
        }
        .refreshable { await activeStore.refresh() }
    }
}

private struct RelationListContent: View {
    @ObservedObject var store: RelationStore
    let emptyText: String

    var body: some View {
        if !store.users.isEmpty {
            ForEach(Array(store.users.enumerated()), id: \.element.id) { index, user in
                if index > 0 {
                    Rectangle()
                        .fill(Color.wl.hairline)
                        .frame(height: 0.5)
                        .padding(.leading, 66)
                }
                NavigationLink(value: UserLink(uid: user.id)) {
                    UserRow(user: user).padding(.horizontal, 16)
                }
                .buttonStyle(.plain)
            }
            sentinel
        } else if store.isLoading || !store.loaded {
            ListSkeletonRows()
        } else if store.error != nil {
            VStack(spacing: 12) {
                Text("没加载出来。")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.wl.t2)
                Button {
                    Task { await store.refresh() }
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
            .padding(.top, 120)
        } else {
            Text(emptyText)
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t3)
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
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
        .task(id: store.users.count) {
            guard !store.users.isEmpty, store.error == nil else { return }
            await store.loadMore()
        }
    }
}
