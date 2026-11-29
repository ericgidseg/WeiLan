import SwiftUI

// MARK: - 消息中心（spec §18.1 屏 14）

/// 私信入口行 + `评论 | 提到我的 | 赞 | 通知` 四段（提到我的 = 微博@ +
/// 评论@ 合并流，store 里已经合好）。进段即清该段未读，返回时
/// `refreshCounts` 让导航角标同步减。
///
/// `notifications` 由 FeedView 的 @StateObject 传进来——与时间线
/// `tray.full` 角标同一个实例，角标和屏 14 同源。
struct MessageCenterView: View {
    @ObservedObject var notifications: NotificationStore
    @Environment(\.wlNavigate) private var navigate
    @Environment(\.openURL) private var openURL

    private static let segmentTitles: [NotificationStore.Segment: String] = [
        .comment: "评论", .mention: "提到我的", .like: "赞", .notice: "通知",
    ]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                dmEntry
                segmentPicker
                content
            }
        }
        .background(Color.wl.canvas)
        .navigationTitle("消息")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await notifications.refreshCounts()
            // 首次进来才拉——切回本屏不整段重拉，保留浏览位置。
            if notifications.items.isEmpty {
                notifications.markRead(notifications.segment)
                await notifications.load()
            }
        }
        .onChange(of: notifications.segment) { _, segment in
            // 进段即清该段未读（§18.1）：本地先清零，服务端 best-effort。
            notifications.markRead(segment)
            Task { await notifications.load() }
        }
        // 返回时间线时重拉一次未读，tray 角标跟着减。
        .onDisappear { Task { await notifications.refreshCounts() } }
        .refreshable {
            await notifications.refreshCounts(force: true)
            await notifications.load()
        }
    }

    // MARK: - 私信入口行（56 高，满宽 hairline）

    private var dmEntry: some View {
        VStack(spacing: 0) {
            NavigationLink(value: DMListLink()) {
                HStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.wl.accent)
                        .accessibilityHidden(true)
                    Text("私信")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.wl.t1)
                    Spacer(minLength: 8)
                    if notifications.counts.dm > 0 {
                        Text("\(notifications.counts.dm)")
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(Color.wl.t2)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t3)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(height: 56)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("私信")
            .accessibilityValue(
                notifications.counts.dm > 0
                    ? "\(notifications.counts.dm) 条未读" : ""
            )

            Rectangle()
                .fill(Color.wl.hairline.opacity(0.65))
                .frame(height: 0.5)
        }
    }

    // MARK: - 分段（胶囊同款，默认评论）

    private var segmentPicker: some View {
        CapsuleSegment(
            selection: $notifications.segment,
            options: NotificationStore.Segment.allCases.map {
                ($0, Self.segmentTitles[$0] ?? $0.rawValue)
            }
        )
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    // MARK: - 四段列表

    @ViewBuilder
    private var content: some View {
        if !notifications.items.isEmpty {
            ForEach(Array(notifications.items.enumerated()), id: \.element.id) {
                index, item in
                if index > 0 {
                    Rectangle()
                        .fill(Color.wl.hairline.opacity(0.65))
                        .frame(height: 0.5)
                        .padding(.leading, 66)
                }
                NotificationRow(
                    item: item,
                    onOpen: { open(item) },
                    onUser: { openUser(item) }
                )
            }
            sentinel
        } else if notifications.isLoading {
            ListSkeletonRows()
        } else if notifications.error != nil {
            VStack(spacing: 12) {
                Text("没加载出来。")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.wl.t2)
                Button {
                    Task { await notifications.load() }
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
        } else {
            Text("还没有消息")
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t3)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        }
    }

    /// 点行 → 落点微博详情；评论段聚焦评论条（§18.1「跳到详情评论区」）。
    private func open(_ item: WeiboNotification) {
        guard let post = item.targetPost else { return }
        navigate(DetailLink(post: post, focusComment: item.kind == .comment))
    }

    /// 点名/头像 → 屏 10（weilan://uid 深链，全产品一条通道）。
    private func openUser(_ item: WeiboNotification) {
        guard let uid = item.user?.id else { return }
        openURL(WLDeepLink.uidURL(uid))
    }

    /// 底部哨兵：转菊花 / 「就这些了」 / 重试 / 隐形触发位（feed 同款口径）。
    private var sentinel: some View {
        Group {
            if notifications.isLoadingMore {
                ProgressView().tint(Color.wl.accent)
            } else if notifications.reachedEnd {
                Text("就这些了")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
            } else if notifications.error != nil {
                Button {
                    Task { await notifications.loadMore() }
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
        .task(id: notifications.items.count) {
            guard !notifications.items.isEmpty, notifications.error == nil else { return }
            await notifications.loadMore()
        }
    }
}

// MARK: - 消息行（spec §18.1：40 头像 + 名 15 Semibold + 摘要 13 t2 + 右端时间 12 t3）

/// 整行 Button 走 `onOpen`（进详情）；头像/名各自 onTap 走 `onUser`——
/// 与评论行同款：按钮里不能再嵌 NavigationLink。
/// 层级对齐全站：Level 0 `canvas` 画布承载列表，引用原评论/原微博摘要使用 Level 1
/// `cardSurface` + `cardBorder` 微沉容器（绝不出现灰白底嵌纯白卡反转）。
private struct NotificationRow: View {
    let item: WeiboNotification
    let onOpen: () -> Void
    let onUser: () -> Void

    /// 摘要一行：赞段显行为文案（`赞了你的微博`），其余显正文摘要。
    private var summary: String {
        item.kind == .like ? item.actionLabel : item.summary
    }

    /// 引用上下文摘要（优先被回复/被赞的原评论，其次落点原微博；不与正文重复）。
    private var quotedContext: (text: String, thumbURL: URL?)? {
        let replyPlain = HTMLStripper.strip(item.replyTextHTML)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !replyPlain.isEmpty {
            return (replyPlain, nil)
        }
        if item.kind == .mentionPost {
            if let retweeted = item.targetPost?.retweetedPost {
                let author = retweeted.user.map { $0.screenName.isEmpty ? "" : "@\($0.screenName)：" } ?? ""
                let body = retweeted.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    let thumb = (retweeted.pics.first?.small ?? retweeted.pics.first?.large)
                        .flatMap(URL.init(string:))
                    return ("\(author)\(body)", thumb)
                }
            }
            return nil
        }
        if let target = item.targetPost {
            let body = target.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty, body != summary {
                let author = target.user.map { $0.screenName.isEmpty ? "" : "@\($0.screenName)：" } ?? ""
                let thumb = (target.pics.first?.small ?? target.pics.first?.large)
                    .flatMap(URL.init(string:))
                return ("\(author)\(body)", thumb)
            }
        }
        return nil
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 10) {
                RemoteImage(
                    url: item.user?.avatar.flatMap(URL.init(string:)),
                    aspect: 1,
                    bucket: .avatar
                )
                .frame(width: 40, height: 40)
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .strokeBorder(Color.wl.hairline.opacity(0.4), lineWidth: 0.5)
                }
                .contentShape(.rect)
                .onTapGesture(perform: onUser)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        HStack(spacing: 4) {
                            Text(item.user?.screenName ?? "微博用户")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.wl.t1)
                                .lineLimit(1)
                                .contentShape(.rect)
                                .onTapGesture(perform: onUser)
                            if item.user?.verified == true {
                                WLVerifiedBadge(size: 13)
                            }
                        }

                        Spacer(minLength: 8)

                        if let date = item.createdAt {
                            Text(WLTime.relative(date))
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(Color.wl.meta)
                        }
                    }

                    Text(summary)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.wl.t1.opacity(0.92))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let quoted = quotedContext {
                        HStack(alignment: .center, spacing: 8) {
                            Text(quoted.text)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.wl.t2)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if let thumbURL = quoted.thumbURL {
                                RemoteImage(url: thumbURL, aspect: 1, bucket: .thumb)
                                    .frame(width: 36, height: 36)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            Color.wl.cardSurface,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.wl.cardBorder, lineWidth: 0.5)
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 60)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(item.user?.screenName ?? "微博用户")，\(summary)"
        )
        .accessibilityHint(item.targetPost == nil ? "" : "双击打开微博")
    }
}
