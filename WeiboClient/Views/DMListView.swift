import SwiftUI

// MARK: - 私信会话列表（spec §18.2 屏 15）

/// 44 头像 + 名 + 最近一条摘要 + 时间 + 未读胶囊；行高 64、hairline。
/// 没有「标记已读」接口：`DMStore.markOpened` 本地记已读时间，行红点
/// 由 `hasUnread`（服务端 unread + 本地打开时间）判定。
/// 一期无推送：进入时全量刷新 + `.refreshable`，不做后台轮询。
struct DMListView: View {
    /// 屏 14 的未读中心传进来——进屏 15 清私信入口红点（`markDMRead`），
    /// 返回时再 `refreshCounts` 同步导航角标。
    @ObservedObject var notifications: NotificationStore
    @StateObject private var store = DMStore()

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                content
            }
        }
        .background(Color.wl.bg)
        .navigationTitle("私信")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refresh() }
        .refreshable { await store.refresh() }
        .onAppear { notifications.markDMRead() }
        .onDisappear { Task { await notifications.refreshCounts() } }
    }

    @ViewBuilder
    private var content: some View {
        if !store.conversations.isEmpty {
            ForEach(Array(store.conversations.enumerated()), id: \.element.id) {
                index, conversation in
                if index > 0 {
                    Rectangle()
                        .fill(Color.wl.hairline)
                        .frame(height: 0.5)
                        .padding(.leading, 70)
                }
                ConversationRow(
                    conversation: conversation,
                    unread: store.hasUnread(conversation)
                ) {
                    store.markOpened(conversation.id)
                }
            }
            sentinel
        } else if store.isLoading || !store.loaded {
            ListSkeletonRows(rowHeight: 64)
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
            Text("还没有私信")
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
        .task(id: store.conversations.count) {
            guard !store.conversations.isEmpty, store.error == nil else { return }
            await store.loadMore()
        }
    }
}

// MARK: - 会话行（44 头像 + 名 15 Semibold + 摘要 13 t2 + 时间 12 t3 + 未读胶囊）

/// 点行进屏 16：Button → `onOpen` 本地记已读（markOpened）→ wlNavigate
/// 推 DMChatLink。不用 NavigationLink(value:)，保证先记已读再跳转。
private struct ConversationRow: View {
    let conversation: DMConversation
    let unread: Bool
    let onOpen: () -> Void
    @Environment(\.wlNavigate) private var navigate

    var body: some View {
        Button {
            onOpen()
            navigate(DMChatLink(conversation: conversation))
        } label: {
            HStack(alignment: .center, spacing: 10) {
                RemoteImage(
                    url: conversation.user?.avatar.flatMap(URL.init(string:)),
                    aspect: 1,
                    bucket: .avatar
                )
                .frame(width: 44, height: 44)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(conversation.user?.screenName ?? "私信")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.wl.t1)
                            .lineLimit(1)
                        if conversation.user?.verified == true {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.wl.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(conversation.previewText)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t2)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 6) {
                    if let date = conversation.createdAt {
                        Text(WLTime.relative(date))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.wl.t3)
                    }
                    if unread {
                        UnreadBadge(count: max(conversation.unread, 1))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 64)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(conversation.user?.screenName ?? "私信")，最近一条 "
            + String(conversation.previewText.prefix(40))
            + (unread ? "，\(conversation.unread) 条未读" : "")
        )
    }
}
