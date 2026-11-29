import SwiftUI

// MARK: - 首页（可自定义多频道顶栏：关注 / 推荐 / 榜单 / 同城 / 自定义标签）

/// 底部第一标签。自绘 54pt 玻璃顶栏承接可横向滚动的多频道切换条（默认
/// `关注 / 推荐 / 榜单 / 同城`，支持增删排序与自定义关键词/话题频道），
/// 右端置自定义频道入口（`slider.horizontal.3`）、搜索+消息玻璃胶囊与独立发微博玻璃圆钮。
///
/// - 多频道保活：外层横向分页 ScrollView 按 `homeChannels.enabledChannels`
///   渲染各频道容器；`关注` 冷启常驻，其余频道按「首次切入/边缘露头才挂载」
///   懒加载并保活滚动位置与数据态。
/// - 点击当前已选频道平滑回顶；点击其他频道平滑翻页切换；右上发微博钮跨频道常驻。
/// - spec §31.2 底栏重选：首页标签根页重选经 `reselect` 进页——单击/双击
///   首击回顶（scroll token），400ms 内第二击补一发当前活跃频道刷新（refresh token）。
struct FeedView: View {
    private enum RepostSource {
        case following
        case recommend
        case channel(ChannelFeedStore)
    }

    private struct PagerGeometry: Equatable {
        let settledIndex: Int
        let peekingIndex: Int?
    }

    @ObservedObject var feed: FeedStore
    @ObservedObject var hotFeed: HotFeedStore
    @ObservedObject var homeChannels: HomeChannelStore
    /// 消息中心未读数（nav `tray.full` 角标 + 屏 14 四段/私信入口同源）。
    @ObservedObject var notifications: NotificationStore
    /// 底栏重选中转（spec §31.2）：scroll token 驱回顶、refresh token 驱刷当前频道。
    @ObservedObject var reselect: TabReselectCenter
    @Environment(\.wlNavigate) private var navigate
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var tabIndicatorNamespace

    /// 当前活跃频道 id（默认关注）。
    @State private var selectedChannelID: String = HomeChannel.following.id
    /// 分页容器的 ScrollViewProxy——顶栏切换条在容器之外，经这里做点按切栏 scrollTo。
    @State private var pagerProxy: ScrollViewProxy?
    /// 曾进入或拖入视野的频道 id 集合：冷启仅挂载关注页，其余频道首次切入才构建并常驻保活。
    @State private var everShownChannelIDs: Set<String> = [HomeChannel.following.id]
    /// 程序化跳转（点顶栏签/管理页选签/排序重锚/DEBUG 直达）目标 id——动画途经中间页时不改选中态、不误拉中间频道。
    @State private var programmaticTargetID: String?
    @State private var programmaticResetTask: Task<Void, Never>?

    /// 首页频道管理 sheet。
    @State private var showChannelManage = false
    /// 「没刷出来，先看缓存」顶条：已有内容时刷新失败均降级为 3s toast。
    @State private var showCachedBanner = false
    @State private var cachedBannerTask: Task<Void, Never>?
    /// 屏 13 发微博 sheet（顶栏右上发微博钮触发；spec §17.1 默认 .large）。
    @State private var showCompose = false
    @State private var composeDetent: PresentationDetent = .large
    /// §17.2 转发确认弹窗目标及其所属源。
    @State private var repostTarget: (post: WeiboPost, source: RepostSource)?
    /// 关注栏滚动锚点（spec §11「回到上次的位置」冷启仅恢复关注栏）。
    @State private var followScrollAnchor: String?
    /// 防抖保存滚动锚点任务：滚动中不逐条写 UserDefaults。
    @State private var saveAnchorTask: Task<Void, Never>?
    /// 推荐栏滚动锚点（同会话内存保活，不落盘）。
    @State private var recommendScrollAnchor: String?
    /// 恢复已消费——防止切标签或切栏保活期间反复回跳（只管冷启第一次）。
    @State private var didRestorePosition = false
    /// 触发「点当前栏平滑回顶」的递增信号。
    @State private var scrollToTopToken = 0
    /// 触发嵌入榜单页「双击底栏刷新当前榜」的递增信号。
    @State private var hotBoardRefreshToken = 0
    #if DEBUG
    @State private var didApplyDebugHooks = false
    #endif

    private var currentChannel: HomeChannel? {
        homeChannels.enabledChannels.first(where: { $0.id == selectedChannelID })
            ?? homeChannels.enabledChannels.first
    }

    private var activeChannelID: String {
        currentChannel?.id ?? HomeChannel.following.id
    }

    var body: some View {
        let channels = homeChannels.enabledChannels

        // 外层横向分页 ScrollView 套各频道纵向流：水平/垂直正交手势天然解冲突，
        // 竖滑丝滑、横滑过半即换栏；LazyHStack 渲染过的频道保活不重建。
        ScrollViewReader { pager in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(channels) { channel in
                        Group {
                            if channel.kind == .following || everShownChannelIDs.contains(channel.id) {
                                channelPage(for: channel)
                            } else {
                                Color.clear
                            }
                        }
                        .id(channel.id)
                        .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            // 不挂 scrollPosition(id:) 双向绑定（v1.8e 同趋势屏点签弹回案）：
            // 双向绑定在 scrollTo 动画中途会把旧停靠值回灌，掐断动画弹回原栏；
            // 停靠追踪全靠下面的离散化 onScrollGeometryChange。
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: PagerGeometry.self) { geo in
                let count = channels.count
                guard count > 1, geo.containerSize.width > 0 else {
                    return PagerGeometry(settledIndex: 0, peekingIndex: nil)
                }
                let rawPage = (geo.contentOffset.x + geo.contentInsets.leading) / geo.containerSize.width
                let clampedPage = rawPage.clamped(to: 0...CGFloat(count - 1))
                let settled = Int((clampedPage + 0.5).rounded(.down)).clamped(to: 0...(count - 1))
                let delta = clampedPage - CGFloat(settled)
                let peeking: Int?
                if delta > 0.01 {
                    peeking = min(settled + 1, count - 1)
                } else if delta < -0.01 {
                    peeking = max(settled - 1, 0)
                } else {
                    peeking = nil
                }
                return PagerGeometry(settledIndex: settled, peekingIndex: peeking)
            } action: { _, geom in
                handlePagerGeometry(geom, channels: channels)
            }
            .onAppear {
                pagerProxy = pager
                if selectedChannelID != HomeChannel.following.id {
                    pager.scrollTo(selectedChannelID, anchor: .center)
                }
            }
        }
        .background(Color.wl.canvas)
        .navigationTitle("首页")
        .navigationBarTitleDisplayMode(.inline)
        // 自绘头栏取代系统导航栏：支持可滚动频道条、自定义按钮与无偏玻璃胶囊。
        .toolbar(.hidden, for: .navigationBar)
        // 首页频道自定义 sheet
        .sheet(isPresented: $showChannelManage) {
            HomeChannelManageSheet(store: homeChannels) { picked in
                selectChannel(picked.id, animated: true)
            }
        }
        // 屏 13：.medium+.large 两个档，默认 .large（spec §17.1），发博成功后刷新关注流并回到顶部看新博
        .sheet(isPresented: $showCompose) {
            ComposeView(store: ComposerStore()) {
                WLToastCenter.shared.show("发出去了")
                Task { await feed.refresh(forceJumpToTop: true) }
            }
            .presentationDetents([.medium, .large], selection: $composeDetent)
            .onAppear { composeDetent = .large }
        }
        .confirmationDialog("转发这条微博？", isPresented: repostBinding,
                            titleVisibility: .visible) {
            Button("转发") {
                guard let target = repostTarget else { return }
                Task {
                    let ok: Bool
                    switch target.source {
                    case .following: ok = await feed.repost(target.post)
                    case .recommend: ok = await hotFeed.repost(target.post)
                    case .channel(let store): ok = await store.repost(target.post)
                    }
                    WLToastCenter.shared.show(ok ? "已转发" : "没发出去。")
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            // spec §11「回到上次的位置」（默认关）：只在冷启第一次进首页恢复关注栏锚点
            if !didRestorePosition, WLSettings.restorePosition,
               let saved = UserDefaults.standard.string(forKey: "wl.feedScrollAnchor") {
                followScrollAnchor = saved
                feed.noteVisibleAnchor(saved)
            } else if let anchor = followScrollAnchor ?? feed.posts.first?.id {
                feed.noteVisibleAnchor(anchor)
            }
            didRestorePosition = true
            #if DEBUG
            applyDebugLaunchHooksIfNeeded()
            #endif
        }
        // 自绘头栏：覆盖在系统栏原位，顶缘延到屏幕顶遮住状态栏底色，
        // 滚动内容从 .bar 材质下穿过的观感与系统玻璃栏一致。
        .overlay(alignment: .top) {
            homeHeaderBar
        }
        .onChange(of: homeChannels.enabledChannels.map(\.id)) { _, ids in
            if !ids.contains(selectedChannelID) {
                let fallbackID = ids.first ?? HomeChannel.following.id
                selectChannel(fallbackID, animated: false)
            } else {
                // 频道重排时若当前频道顺位移动，静默重锚分页器以防落入邻页。
                programmaticTargetID = selectedChannelID
                scheduleProgrammaticReset(delayMs: 350)
                let targetID = selectedChannelID
                Task { @MainActor in
                    await Task.yield()
                    pagerProxy?.scrollTo(targetID, anchor: .center)
                }
            }
        }
        .onChange(of: followScrollAnchor) { _, anchor in
            feed.noteVisibleAnchor(anchor)
            guard WLSettings.restorePosition, let anchor else { return }
            saveAnchorTask?.cancel()
            saveAnchorTask = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                UserDefaults.standard.set(anchor, forKey: "wl.feedScrollAnchor")
            }
        }
        .onChange(of: feed.lastRefreshEvent) { _, event in
            guard let event, let target = event.targetAnchorID else { return }
            switch event.strategy {
            case .keepReading:
                guard event.insertedAboveCount > 0 else { return }
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    followScrollAnchor = target
                }
                // 下拉刷新弹回过程可能短暂覆写锚点，下一渲染帧做一次无动画稳位补校。
                Task { @MainActor in
                    await Task.yield()
                    guard followScrollAnchor != target else { return }
                    var settle = Transaction()
                    settle.disablesAnimations = true
                    withTransaction(settle) {
                        followScrollAnchor = target
                    }
                }
            case .jumpToTop:
                if followScrollAnchor != target {
                    withAnimation(.easeOut(duration: 0.25)) {
                        followScrollAnchor = target
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if showCachedBanner {
                WLCachedBanner()
                    .padding(.top, 56) // 落在 54pt 头栏下方，不遮挡顶栏频道条
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if currentChannel?.kind == .following, feed.newPostsAboveCount > 0 {
                WLNewPostsBanner(count: feed.newPostsAboveCount) {
                    feed.clearNewPostsBanner()
                    if let firstID = feed.posts.first?.id {
                        withAnimation(.easeOut(duration: 0.28)) {
                            followScrollAnchor = firstID
                        }
                    }
                }
                .padding(.top, 56)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.default, value: showCachedBanner)
        .animation(.easeOut(duration: 0.22), value: currentChannel?.kind == .following && feed.newPostsAboveCount > 0)
        // 进首页 / 回前台刷一次未读（§18.1：角标和屏 14 同一份 counts）
        .task { await notifications.refreshCounts() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await notifications.refreshCounts() }
            } else if WLSettings.restorePosition, let anchor = followScrollAnchor {
                saveAnchorTask?.cancel()
                UserDefaults.standard.set(anchor, forKey: "wl.feedScrollAnchor")
            }
        }
        // spec §31.2 底栏重选两通道：scroll token 每次根页重选都递增，
        // 复用频道切换器的 scrollToTopToken 落地；refresh token 双击成交递增，
        // 延迟 350ms 补刷成交瞬间停靠的频道。
        .onChange(of: reselect.timelineScrollToken) { _, _ in
            scrollToTopToken += 1
        }
        .onChange(of: reselect.timelineRefreshToken) { _, _ in
            let channelAtDeal = currentChannel ?? .following
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                switch channelAtDeal.kind {
                case .following:
                    await feed.refresh()
                case .recommend:
                    await hotFeed.refresh()
                case .hotBoard:
                    hotBoardRefreshToken += 1
                case .channelFeed, .customTopic:
                    await homeChannels.feedStore(for: channelAtDeal).refresh()
                }
            }
        }
        // 有内容时的刷新失败 → 顶部 3s toast「没刷出来，先看缓存」
        .onChange(of: feed.error != nil) { _, hasError in
            guard hasError, currentChannel?.kind == .following, !feed.posts.isEmpty else { return }
            triggerCachedBanner()
        }
        .onChange(of: hotFeed.error != nil) { _, hasError in
            guard hasError, currentChannel?.kind == .recommend, !hotFeed.posts.isEmpty else { return }
            triggerCachedBanner()
        }
    }

    // MARK: - 分页协调与懒加载

    private func handlePagerGeometry(_ geom: PagerGeometry, channels: [HomeChannel]) {
        guard !channels.isEmpty else { return }
        let settledIndex = geom.settledIndex.clamped(to: 0...(channels.count - 1))
        let settledChannel = channels[settledIndex]

        if let targetID = programmaticTargetID {
            if settledChannel.id == targetID {
                programmaticTargetID = nil
                programmaticResetTask?.cancel()
            }
            return
        }

        if let peekingIndex = geom.peekingIndex,
           channels.indices.contains(peekingIndex) {
            let peekingID = channels[peekingIndex].id
            if !everShownChannelIDs.contains(peekingID) {
                everShownChannelIDs.insert(peekingID)
            }
        }

        if settledChannel.id != selectedChannelID {
            selectedChannelID = settledChannel.id
            everShownChannelIDs.insert(settledChannel.id)
            ensureChannelLoaded(settledChannel)
        }
    }

    private func selectChannel(_ id: String, animated: Bool) {
        let targetChannel = homeChannels.enabledChannels.first(where: { $0.id == id })
            ?? homeChannels.enabledChannels.first
        let targetID = targetChannel?.id ?? HomeChannel.following.id

        selectedChannelID = targetID
        everShownChannelIDs.insert(targetID)
        if let targetChannel {
            ensureChannelLoaded(targetChannel)
        }

        programmaticTargetID = targetID
        scheduleProgrammaticReset(delayMs: animated ? 450 : 400)

        if animated {
            withAnimation(.easeOut(duration: 0.24)) {
                pagerProxy?.scrollTo(targetID, anchor: .center)
            }
        } else {
            pagerProxy?.scrollTo(targetID, anchor: .center)
        }
    }

    private func scheduleProgrammaticReset(delayMs: Int) {
        programmaticResetTask?.cancel()
        programmaticResetTask = Task {
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled else { return }
            programmaticTargetID = nil
        }
    }

    private func ensureChannelLoaded(_ channel: HomeChannel) {
        switch channel.kind {
        case .following:
            break
        case .recommend:
            if !hotFeed.loaded {
                Task { await hotFeed.refresh() }
            }
        case .hotBoard:
            // HomeHotBoardTab 内的 HotBoardRows 挂载即通过 .task 按需加载当前榜
            break
        case .channelFeed, .customTopic:
            let store = homeChannels.feedStore(for: channel)
            if !store.loaded {
                Task { await store.refresh() }
            }
        }
    }

    #if DEBUG
    private func applyDebugLaunchHooksIfNeeded() {
        guard DebugFixtures.enabled, !didApplyDebugHooks else { return }
        didApplyDebugHooks = true

        if DebugFixtures.screen == "compose" {
            showCompose = true
        } else if DebugFixtures.screen == "customizeTabs" {
            showChannelManage = true
        }

        if let requested = ProcessInfo.processInfo.environment["WEILAN_HOME_CHANNEL"],
           !requested.isEmpty,
           let target = homeChannels.enabledChannels.first(where: {
               $0.id == requested || $0.title == requested
           }) {
            selectChannel(target.id, animated: false)
            Task { @MainActor in
                await Task.yield()
                pagerProxy?.scrollTo(target.id, anchor: .center)
                try? await Task.sleep(for: .milliseconds(160))
                if selectedChannelID == target.id {
                    pagerProxy?.scrollTo(target.id, anchor: .center)
                }
            }
        }
    }
    #endif

    // MARK: - 频道页分发

    @ViewBuilder
    private func channelPage(for channel: HomeChannel) -> some View {
        switch channel.kind {
        case .following:
            followingTab
        case .recommend:
            recommendTab
        case .hotBoard:
            HomeHotBoardTab(
                isActive: activeChannelID == channel.id,
                scrollToTopToken: scrollToTopToken,
                refreshToken: hotBoardRefreshToken,
                onCachedError: triggerCachedBanner,
                onPickTerm: { term in
                    navigate(TermSearchLink(term: term))
                }
            )
        case .channelFeed, .customTopic:
            ChannelFeedTabView(
                store: homeChannels.feedStore(for: channel),
                isActive: activeChannelID == channel.id,
                scrollToTopToken: scrollToTopToken,
                onRepost: { post, store in
                    repostTarget = (post, .channel(store))
                },
                onCachedError: triggerCachedBanner
            )
        }
    }

    // MARK: - 自绘可自定义多频道头栏

    /// 替换系统导航栏的浮层头栏：左/中为可横向滚动频道切换条（右缘柔和渐隐、
    /// 不硬裁切），右端为自定义频道钮、搜索/消息玻璃胶囊与独立发微博玻璃圆钮；
    /// 状态栏由 .bar 材质上延覆盖。
    private var homeHeaderBar: some View {
        HStack(spacing: 2) {
            channelStrip
                .frame(maxWidth: .infinity)

            HStack(spacing: 2) {
                Button {
                    showChannelManage = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.wl.t2)
                        .frame(width: 36, height: 38)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("自定义首页频道")

                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 7) {
                        HStack(spacing: 0) {
                            NavigationLink {
                                SearchView()
                            } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 16.5, weight: .medium))
                                    .foregroundStyle(Color.wl.t2)
                                    .frame(width: 36, height: 38)
                                    .contentShape(.rect)
                            }
                            .accessibilityLabel("搜索")
                            NavigationLink {
                                MessageCenterView(notifications: notifications)
                            } label: {
                                Image(systemName: "tray.full")
                                    .font(.system(size: 16.5, weight: .medium))
                                    .foregroundStyle(Color.wl.t2)
                                    .frame(width: 38, height: 38)
                                    .contentShape(.rect)
                                    .overlay(alignment: .topTrailing) {
                                        UnreadBadge(count: notifications.counts.navBadge, compact: true)
                                            .offset(x: 0, y: -4)
                                    }
                            }
                            .accessibilityLabel("消息")
                            .accessibilityValue(
                                notifications.counts.navBadge > 0
                                    ? "\(notifications.counts.navBadge) 条新消息" : ""
                            )
                        }
                        .padding(.horizontal, 2)
                        .glassEffect(.regular, in: Capsule())

                        Button {
                            showCompose = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 16.5, weight: .semibold))
                                .foregroundStyle(Color.wl.accent)
                                .offset(x: 0.5, y: -0.5)
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: Circle())
                        .accessibilityLabel("发微博")
                        .accessibilityHint("新建一条微博")
                    }
                }
            }
            .padding(.trailing, 14)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 54)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.wl.hairline.opacity(0.6))
                .frame(height: 0.5)
        }
        .background(alignment: .top) {
            // Level 0 顶栏底：浅色纯白画布上系统 `.bar` 会偏灰白，改以 canvas 轻透叠在
            // ultraThinMaterial 上——静止与主画布无缝一体，滚动过图时仍保留柔和毛玻璃透感。
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.wl.canvas.opacity(0.88)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    private var channelStrip: some View {
        ScrollViewReader { stripProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 1) {
                    ForEach(homeChannels.enabledChannels) { channel in
                        channelTabButton(channel)
                            .id(channel.id)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 16)
                .animation(.snappy(duration: 0.24, extraBounce: 0), value: activeChannelID)
            }
            .onAppear {
                if activeChannelID != HomeChannel.following.id {
                    stripProxy.scrollTo(activeChannelID, anchor: .center)
                }
            }
            .onChange(of: activeChannelID) { _, newID in
                withAnimation(.easeOut(duration: 0.22)) {
                    stripProxy.scrollTo(newID, anchor: .center)
                }
            }
        }
        .mask {
            HStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(
                    colors: [.black, .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 14)
            }
        }
    }

    private func channelTabButton(_ channel: HomeChannel) -> some View {
        let isSelected = activeChannelID == channel.id
        return Button {
            if isSelected {
                scrollToTopToken += 1
            } else {
                selectChannel(channel.id, animated: true)
            }
        } label: {
            Text(channel.title)
                .font(.system(size: isSelected ? 17 : 16, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.wl.t1 : Color.wl.t2)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 7)
                .frame(height: 44)
                .overlay(alignment: .bottom) {
                    if isSelected {
                        Capsule()
                            .fill(Color.wl.accent)
                            .frame(width: 20, height: 2.5)
                            .matchedGeometryEffect(id: "homeChannelIndicator", in: tabIndicatorNamespace)
                            .padding(.bottom, 3)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(channel.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 关注栏

    private var followingTab: some View {
        // 回顶不用 ScrollViewReader.scrollTo：LazyVStack 是 lazy 容器，
        // 滚深之后首行早已回收，scrollTo 找不到目标行直接哑火。
        // 改 scrollPosition 锚点赋值——绑定是滚动视图的 authoritative
        // 位置描述，无论目标行实例化与否都能到达（冷启「回到上次位置」
        // 同款机制；§31.2 单击/双击回顶与点栏目名回顶共用这条通道）。
        ScrollView {
            LazyVStack(spacing: 0) {
                if feed.posts.isEmpty {
                    followingStateContent
                } else {
                    followingFeedContent
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.top, 54, for: .scrollContent)
        .contentMargins(.bottom, 16, for: .scrollContent)
        .scrollPosition(id: $followScrollAnchor, anchor: .top)
        .refreshable {
            let anchor = followScrollAnchor ?? feed.posts.first?.id
            await feed.refresh(anchorID: anchor)
        }
        .accessibilityAction(named: "刷新首页") {
            let anchor = followScrollAnchor ?? feed.posts.first?.id
            Task { await feed.refresh(anchorID: anchor) }
        }
        .onChange(of: scrollToTopToken) { _, _ in
            guard currentChannel?.kind == .following, let firstID = feed.posts.first?.id else { return }
            feed.clearNewPostsBanner()
            withAnimation(.easeOut(duration: 0.25)) {
                followScrollAnchor = firstID
            }
        }
    }

    @ViewBuilder
    private var followingFeedContent: some View {
        ForEach(feed.posts) { post in
            VStack(spacing: 0) {
                if post.id != feed.posts.first?.id {
                    Rectangle()
                        .fill(Color.wl.hairline.opacity(0.65))
                        .frame(height: 0.5)
                }
                // v1.8a §1.2：整卡不再用 NavigationLink 包住（会截胡转发块
                // 内层跳转）——裸 tap 走 wlNavigate 程序化 push，命中优先级
                // 媒体/链接/按钮 > 转发块 > 整卡由视图层级天然决定。
                StatusCard(
                    post: post,
                    onComment: {
                        navigate(DetailLink(post: post, focusComment: true))
                    },
                    onLike: { likeFollowingPost(post) },
                    onRepost: { repostTarget = (post, .following) }
                )
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .contentShape(.rect)
                .onTapGesture {
                    navigate(post)
                }
            }
            .id(post.id)
        }
        followingSentinel
    }

    private var followingSentinel: some View {
        Group {
            if feed.isLoadingMore {
                ProgressView()
                    .tint(Color.wl.accent)
            } else if feed.reachedEnd {
                Text("就这些了")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
            } else if feed.error != nil {
                Button {
                    Task {
                        if feed.posts.isEmpty { await feed.refresh() }
                        else { await feed.loadMore() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("没刷出来。").foregroundStyle(Color.wl.t2)
                        Text("重试").foregroundStyle(Color.wl.accent)
                    }
                    .font(.system(size: 13))
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    Task { await feed.loadMore() }
                } label: {
                    Text("加载更早的微博")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t3)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .task(id: feed.posts.count) {
            guard !feed.posts.isEmpty, feed.error == nil else { return }
            await feed.loadMore()
        }
    }

    @ViewBuilder
    private var followingStateContent: some View {
        if feed.isLoading {
            SkeletonFeed()
        } else if let error = feed.error {
            FeedStatePage(
                icon: "wifi.exclamationmark",
                title: "没刷出来。",
                subtitle: "检查一下网络，再拉一次试试。",
                button: "重试",
                detail: "\(error.errorDescription ?? "?")\(SessionStore.shared.lastRejection.map { " | \($0)" } ?? "")"
            ) { Task { await feed.refresh() } }
        } else {
            FeedStatePage(
                icon: "sparkles",
                title: "关注里还没有微博。",
                subtitle: "关注的人还没发微博，或者微博那头还没送来。",
                button: "刷新"
            ) { Task { await feed.refresh() } }
        }
    }

    // MARK: - 推荐栏（v1.8 由趋势屏迁入，懒加载）

    private var recommendTab: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if hotFeed.posts.isEmpty {
                    recommendStateContent
                } else {
                    recommendFeedContent
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.top, 54, for: .scrollContent)
        .contentMargins(.bottom, 16, for: .scrollContent)
        .scrollPosition(id: $recommendScrollAnchor, anchor: .top)
        .refreshable { await hotFeed.refresh() }
        .accessibilityAction(named: "刷新首页") {
            Task { await hotFeed.refresh() }
        }
        .onChange(of: scrollToTopToken) { _, _ in
            guard currentChannel?.kind == .recommend, let firstID = hotFeed.posts.first?.id else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                recommendScrollAnchor = firstID
            }
        }
    }

    @ViewBuilder
    private var recommendFeedContent: some View {
        ForEach(hotFeed.posts) { post in
            VStack(spacing: 0) {
                if post.id != hotFeed.posts.first?.id {
                    Rectangle()
                        .fill(Color.wl.hairline.opacity(0.65))
                        .frame(height: 0.5)
                }
                // v1.8a §1.2：整卡不再用 NavigationLink 包住（会截胡转发块
                // 内层跳转）——裸 tap 走 wlNavigate 程序化 push，命中优先级
                // 媒体/链接/按钮 > 转发块 > 整卡由视图层级天然决定。
                StatusCard(
                    post: post,
                    onComment: {
                        navigate(DetailLink(post: post, focusComment: true))
                    },
                    onLike: { likeRecommendPost(post) },
                    onRepost: { repostTarget = (post, .recommend) }
                )
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .contentShape(.rect)
                .onTapGesture {
                    navigate(post)
                }
            }
            .id(post.id)
        }
        recommendSentinel
    }

    private var recommendSentinel: some View {
        Group {
            if hotFeed.isLoadingMore {
                ProgressView()
                    .tint(Color.wl.accent)
            } else if hotFeed.reachedEnd {
                Text("就这些了")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
            } else if hotFeed.error != nil {
                Button {
                    Task {
                        if hotFeed.posts.isEmpty { await hotFeed.refresh() }
                        else { await hotFeed.loadMore() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("没刷出来。").foregroundStyle(Color.wl.t2)
                        Text("重试").foregroundStyle(Color.wl.accent)
                    }
                    .font(.system(size: 13))
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    Task { await hotFeed.loadMore() }
                } label: {
                    Text("加载更多微博")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t3)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .task(id: hotFeed.posts.count) {
            guard !hotFeed.posts.isEmpty, hotFeed.error == nil else { return }
            await hotFeed.loadMore()
        }
    }

    @ViewBuilder
    private var recommendStateContent: some View {
        if hotFeed.isLoading || !hotFeed.loaded {
            SkeletonFeed()
        } else if let error = hotFeed.error {
            FeedStatePage(
                icon: "wifi.exclamationmark",
                title: "推荐没刷出来。",
                subtitle: "检查一下网络，再拉一次试试。",
                button: "重试",
                detail: "\(error.errorDescription ?? "?")\(SessionStore.shared.lastRejection.map { " | \($0)" } ?? "")"
            ) { Task { await hotFeed.refresh() } }
        } else {
            FeedStatePage(
                icon: "sparkles",
                title: "这会儿没有推荐微博。",
                subtitle: "过一会儿再来看看。",
                button: "刷新"
            ) { Task { await hotFeed.refresh() } }
        }
    }

    // MARK: - 写侧与共性态

    private var repostBinding: Binding<Bool> {
        Binding(
            get: { repostTarget != nil },
            set: { if !$0 { repostTarget = nil } }
        )
    }

    /// §17.4 赞翻面：失败才弹 toast（成功无 toast，copy.md）。
    private func likeFollowingPost(_ post: WeiboPost) {
        Task {
            let ok = await feed.toggleLike(post)
            if !ok { WLToastCenter.shared.show("没赞上。") }
        }
    }

    private func likeRecommendPost(_ post: WeiboPost) {
        Task {
            let ok = await hotFeed.toggleLike(post)
            if !ok { WLToastCenter.shared.show("没赞上。") }
        }
    }

    private func triggerCachedBanner() {
        showCachedBanner = true
        cachedBannerTask?.cancel()
        cachedBannerTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            showCachedBanner = false
        }
    }
}

// MARK: - 首页嵌入「榜单」标签（五榜切换 + 实时热搜行）

/// 嵌在首页横向分页容器内的「榜单」页：五榜胶囊分段（全站 / 文娱 / 社会 /
/// 生活 / 个性化）点按切换、不嵌套第二层横滑容器，避免与首页频道横滑打架；
/// 五榜各持独立 `HotStore` 保活，点词经 `wlNavigate` 推入 `TermSearchLink`。
private struct HomeHotBoardTab: View {
    let isActive: Bool
    let scrollToTopToken: Int
    let refreshToken: Int
    let onCachedError: () -> Void
    let onPickTerm: (String) -> Void

    @State private var selectedBoard: HotStore.Board = .realtimehot
    @StateObject private var segmentProgress = WLPagerProgress()
    @StateObject private var realtimehotStore = HotStore(board: .realtimehot)
    @StateObject private var funStore = HotStore(board: .fun)
    @StateObject private var socialStore = HotStore(board: .social)
    @StateObject private var lifenavStore = HotStore(board: .lifenav)
    @StateObject private var minebandStore = HotStore(board: .mineband)
    @State private var scrollAnchors: [HotStore.Board: Int?] = [:]

    private static let topSegmentAnchorID = -1

    private static let boards: [(HotStore.Board, String)] = HotStore.Board.allCases.map { board in
        let title: String
        switch board {
        case .realtimehot: title = "全站"
        case .fun: title = "文娱"
        case .social: title = "社会"
        case .lifenav: title = "生活"
        case .mineband: title = "个性化"
        }
        return (board, title)
    }

    private func store(for board: HotStore.Board) -> HotStore {
        switch board {
        case .realtimehot: realtimehotStore
        case .fun: funStore
        case .social: socialStore
        case .lifenav: lifenavStore
        case .mineband: minebandStore
        }
    }

    private var activeStore: HotStore {
        store(for: selectedBoard)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                VStack(spacing: 0) {
                    WLHotBoardSegment(
                        boards: Self.boards,
                        progress: segmentProgress,
                        onPick: { board in
                            guard let idx = Self.boards.firstIndex(where: { $0.0 == board }) else { return }
                            withAnimation(.easeOut(duration: 0.22)) {
                                selectedBoard = board
                                segmentProgress.fraction = CGFloat(idx)
                            }
                            let targetStore = store(for: board)
                            if !targetStore.loaded {
                                Task { await targetStore.refresh() }
                            }
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 10)

                    Rectangle()
                        .fill(Color.wl.hairline.opacity(0.65))
                        .frame(height: 0.5)
                }
                .id(Self.topSegmentAnchorID)

                HotBoardRows(store: activeStore, onPick: onPickTerm)
                    .id(selectedBoard)
            }
            .scrollTargetLayout()
        }
        .contentMargins(.top, 54, for: .scrollContent)
        .contentMargins(.bottom, 16, for: .scrollContent)
        .scrollPosition(id: Binding(
            get: { scrollAnchors[selectedBoard] ?? nil },
            set: { scrollAnchors[selectedBoard] = $0 }
        ), anchor: .top)
        .refreshable {
            await activeStore.refresh()
        }
        .accessibilityAction(named: "刷新榜单") {
            Task { await activeStore.refresh() }
        }
        .onChange(of: scrollToTopToken) { _, _ in
            guard isActive else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                scrollAnchors[selectedBoard] = Self.topSegmentAnchorID
            }
        }
        .onChange(of: refreshToken) { _, _ in
            guard isActive else { return }
            Task { await activeStore.refresh() }
        }
        .onChange(of: realtimehotStore.error != nil) { _, hasError in
            notifyCachedErrorIfNeeded(board: .realtimehot, hasError: hasError)
        }
        .onChange(of: funStore.error != nil) { _, hasError in
            notifyCachedErrorIfNeeded(board: .fun, hasError: hasError)
        }
        .onChange(of: socialStore.error != nil) { _, hasError in
            notifyCachedErrorIfNeeded(board: .social, hasError: hasError)
        }
        .onChange(of: lifenavStore.error != nil) { _, hasError in
            notifyCachedErrorIfNeeded(board: .lifenav, hasError: hasError)
        }
        .onChange(of: minebandStore.error != nil) { _, hasError in
            notifyCachedErrorIfNeeded(board: .mineband, hasError: hasError)
        }
    }

    private func notifyCachedErrorIfNeeded(board: HotStore.Board, hasError: Bool) {
        guard isActive, selectedBoard == board, hasError, !store(for: board).items.isEmpty else { return }
        onCachedError()
    }
}

// MARK: - 首页频道/自定义话题流页（同城 / 科技 / 自定义关键词等）

private struct ChannelFeedTabView: View {
    @ObservedObject var store: ChannelFeedStore
    let isActive: Bool
    let scrollToTopToken: Int
    let onRepost: (WeiboPost, ChannelFeedStore) -> Void
    let onCachedError: () -> Void
    @Environment(\.wlNavigate) private var navigate

    @State private var scrollAnchor: String?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if store.posts.isEmpty {
                    stateContent
                } else {
                    feedContent
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.top, 54, for: .scrollContent)
        .contentMargins(.bottom, 16, for: .scrollContent)
        .scrollPosition(id: $scrollAnchor, anchor: .top)
        .refreshable {
            await store.refresh()
        }
        .accessibilityAction(named: "刷新\(store.channel.title)") {
            Task { await store.refresh() }
        }
        .task {
            guard !store.loaded else { return }
            await store.refresh()
        }
        .onChange(of: scrollToTopToken) { _, _ in
            guard isActive, let firstID = store.posts.first?.id else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                scrollAnchor = firstID
            }
        }
        .onChange(of: store.error != nil) { _, hasError in
            guard hasError, isActive, !store.posts.isEmpty else { return }
            onCachedError()
        }
    }

    @ViewBuilder
    private var feedContent: some View {
        ForEach(store.posts) { post in
            VStack(spacing: 0) {
                if post.id != store.posts.first?.id {
                    Rectangle()
                        .fill(Color.wl.hairline.opacity(0.65))
                        .frame(height: 0.5)
                }
                StatusCard(
                    post: post,
                    onComment: {
                        navigate(DetailLink(post: post, focusComment: true))
                    },
                    onLike: {
                        Task {
                            let ok = await store.toggleLike(post)
                            if !ok { WLToastCenter.shared.show("没赞上。") }
                        }
                    },
                    onRepost: {
                        onRepost(post, store)
                    }
                )
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .contentShape(.rect)
                .onTapGesture {
                    navigate(post)
                }
            }
            .id(post.id)
        }
        sentinel
    }

    private var sentinel: some View {
        Group {
            if store.isLoadingMore {
                ProgressView()
                    .tint(Color.wl.accent)
            } else if store.reachedEnd {
                Text("就这些了")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
            } else if store.error != nil {
                Button {
                    Task {
                        if store.posts.isEmpty { await store.refresh() }
                        else { await store.loadMore() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("没刷出来。").foregroundStyle(Color.wl.t2)
                        Text("重试").foregroundStyle(Color.wl.accent)
                    }
                    .font(.system(size: 13))
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    Task { await store.loadMore() }
                } label: {
                    Text("加载更多微博")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t3)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .task(id: store.posts.count) {
            guard !store.posts.isEmpty, store.error == nil else { return }
            await store.loadMore()
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        if store.isLoading || !store.loaded {
            SkeletonFeed()
        } else if let error = store.error {
            FeedStatePage(
                icon: "wifi.exclamationmark",
                title: "\(store.channel.title)没刷出来。",
                subtitle: "检查一下网络，再拉一次试试。",
                button: "重试",
                detail: "\(error.errorDescription ?? "?")\(SessionStore.shared.lastRejection.map { " | \($0)" } ?? "")"
            ) { Task { await store.refresh() } }
        } else {
            FeedStatePage(
                icon: "sparkles",
                title: "这会儿没有「\(store.channel.title)」微博。",
                subtitle: "过一会儿再来看看。",
                button: "刷新"
            ) { Task { await store.refresh() } }
        }
    }
}

// MARK: - 列表空态/错态通用页

private struct FeedStatePage: View {
    let icon: String
    let title: String
    let subtitle: String
    let button: String
    var detail: String? = nil
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundStyle(Color.wl.t3)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.wl.t2)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t3)
                .multilineTextAlignment(.center)
            Button(button, action: action)
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .background(Color.wl.accent, in: Capsule())
                .foregroundStyle(Color.wl.accentOn)
                .buttonStyle(.plain)
                .padding(.top, 4)
            if let detail {
                Text(detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.wl.t3.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, minHeight: 420)
    }
}

// MARK: - 骨架（3 张静态灰卡，spec §6/§12 不画 shimmer）

private struct SkeletonFeed: View {
    var body: some View {
        ForEach(0..<3, id: \.self) { index in
            if index > 0 {
                Rectangle().fill(Color.wl.hairline.opacity(0.65)).frame(height: 0.5)
            }
            SkeletonCard()
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
        }
    }
}

private struct SkeletonCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Circle().fill(Color.wl.surface2).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    bar(width: 96, height: 13)
                    bar(width: 140, height: 10)
                }
                .padding(.top, 2)
                bar(width: nil, height: 13)
                bar(width: 210, height: 13)
                bar(width: nil, height: 150)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityHidden(true)
    }

    private func bar(width: CGFloat?, height: CGFloat) -> some View {
        Color.wl.surface2
            .frame(maxWidth: width ?? .infinity, alignment: .leading)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: min(12, height / 2), style: .continuous))
    }
}

// MARK: - 缓存降级 toast（首页各栏与趋势榜共用，spec §12/§19）

struct WLCachedBanner: View {
    var body: some View {
        Text("没刷出来，先看缓存")
            .font(.system(size: 13))
            .foregroundStyle(Color.wl.t1)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.wl.surface2, in: Capsule())
            .padding(.top, 8)
            .accessibilityLabel("没刷出来，先看缓存")
    }
}

/// 关注流「保留阅读位置」模式下，上方有新微博时的浮标提示——点按平滑回到最新微博。
private struct WLNewPostsBanner: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.wl.accent)
                Text("上方有 \(count) 条新微博")
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.wl.t1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.wl.surface, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.wl.hairline.opacity(0.8), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.16), radius: 8, x: 0, y: 3)
        }
        .buttonStyle(WLPressScaleButtonStyle(scale: 0.96))
        .padding(.top, 8)
        .accessibilityLabel("上方有 \(count) 条新微博，双击回到最新微博")
    }
}
