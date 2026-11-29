import SwiftUI

/// 微澜根视图。spec v1.7 §4：登录态是底部三标签 TabView；未登录不进 TabView。
///
/// 登录态由 SessionStore 驱动：
/// - loggedOut → §10.5 欢迎页（微澜 + 口号 + 登录微博，全屏）
/// - needsLogin → 「登录过期了」全屏态 + 「重新登录」（v1.2 定稿全屏）
/// - loggedIn → TabView：首页 / 趋势 / 我的，各持独立 NavigationStack
///   与滚动位置（WeilanNavStack 复用件注册全部 destination + 环境注入），
///   来回切保活不重置、不重拉。§31.2 v1.8f：当前已选标签 400ms 内双击
///   = 回顶+刷当前栏/榜（检测探针与判窗中枢见 TabReselect.swift），
///   单击只回顶不发网络请求，「我的」不参与。
/// 根部共享 Store 容器（无 @Published）：让 ContentView 稳定持有各 Store 实例，
/// 同时不因 feed/hotFeed/notifications/tabReselect/mediaPresenter 的高频变动
/// 重算整棵 TabView 与三个标签栈。
@MainActor
private final class RootStores: ObservableObject {
    let feed = FeedStore()
    let hotFeed = HotFeedStore()
    let homeChannels = HomeChannelStore()
    let mediaPresenter = MediaPresenter()
    let notifications = NotificationStore()
    let tabReselect = TabReselectCenter()
}

/// 独立观察 MediaPresenter 的盖页宿主：打开/关闭图片查看器、视频页、Safari 页
/// 只触发此轻量修饰器，不重算 TabView 主树。
private struct MediaPresenterHost: ViewModifier {
    @ObservedObject var mediaPresenter: MediaPresenter

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $mediaPresenter.viewer) { payload in
                PhotoViewer(media: payload.media, index: payload.index)
            }
            .fullScreenCover(item: $mediaPresenter.video) { payload in
                VideoSheet(payload: payload)
            }
            .sheet(item: $mediaPresenter.safari) { payload in
                SafariSheet(url: payload.url)
            }
    }
}

struct ContentView: View {
    @ObservedObject private var session = SessionStore.shared
    @StateObject private var root = RootStores()
    private var feed: FeedStore { root.feed }
    private var hotFeed: HotFeedStore { root.hotFeed }
    private var homeChannels: HomeChannelStore { root.homeChannels }
    private var mediaPresenter: MediaPresenter { root.mediaPresenter }
    private var notifications: NotificationStore { root.notifications }
    private var tabReselect: TabReselectCenter { root.tabReselect }
    @State private var showLogin = false
    /// 底部页签选中态——选中时图标换 .fill 变体（spec §4 图标配对）。
    @State private var selectedTab = WLTab.timeline
    /// 三标签各自独立的导航路径：程序化 push / weilan:// 深链落进
    /// 「发出点所在标签」的栈（见 WeilanNavStack 环境注入）。
    @State private var timelinePath = NavigationPath()
    @State private var trendingPath = NavigationPath()
    @State private var minePath = NavigationPath()
    #if DEBUG
    /// 假数据复核：是否已经推过 WEILAN_SCREEN 指定的屏（防 task 重放）。
    @State private var didDebugDrive = false
    #endif

    /// 底部三页签（spec v1.8 §4/copy.md v1.8：首页 / 趋势 / 我的）。
    enum WLTab: Hashable {
        case timeline, trending, mine
    }

    var body: some View {
        Group {
            switch session.state {
            case .loggedOut:
                welcomeView
            case .needsLogin:
                needsLoginView
            case .loggedIn:
                tabView
            }
        }
        // 写侧 toast 统一出口（spec §17.5：底黑胶囊 safe+64，2s 自散）
        .overlay(alignment: .bottom) { WLToastOverlay() }
        // §31.2 底栏 tap 检测（v1.8f 真机验证后重做）：iOS 27 的 SwiftUI TabView
        // 是原生实现——视图树里没有 UITabBarController 可钩，单击回顶/双击刷新
        // 全靠这套窗口级被动观察器（细节见 TabReselect.swift）。
        // 挂根部不挂 TabView 背景：Group 恒渲染保证安装，登出态挂着也无害
        // （底栏不存在，命中辨认自然落空）。
        // 两个快照闭包都在【落指瞬间】被调用：抬指时 SwiftUI 已完成切换/可能
        // 已 pop，跨标签会被误算成重选、深页会被误算成根页。闭包直接引用
        // 视图成员：wrappedValue 直通 @State 存储读到活状态（bb014ed 已验证）。
        .background {
            TabTapSpy(
                snapshotSelection: {
                    switch selectedTab {
                    case .timeline: return 0
                    case .trending: return 1
                    case .mine: return 2
                    }
                },
                snapshotPathEmpty: { tab in
                    switch tab {
                    case 0: return timelinePath.isEmpty
                    case 1: return trendingPath.isEmpty
                    default: return true
                    }
                },
                onTap: { tab, reselected, pathEmpty in
                    // iOS 27 没有系统 pop-to-root（原生底栏）——手动补上原版微博
                    // 语义：点已选标签且栈在深层 → 清栈回根。path 清空是即时值
                    // 更新，下一击落指快照读到的已是根页，双击节奏自然接续；
                    // 这一击本身不进双击计时（noteTabTap 的 pathEmpty 分支）。
                    if reselected, !pathEmpty {
                        switch tab {
                        case 0: timelinePath = NavigationPath()
                        case 1: trendingPath = NavigationPath()
                        case 2: minePath = NavigationPath()
                        default: break
                        }
                    }
                    tabReselect.noteTabTap(tab: tab, reselected: reselected, pathEmpty: pathEmpty)
                }
            )
            // 不限零尺寸（v1.8f 第二轮加固）：SwiftUI 对零尺寸 representable
            // 是否实例化无文档承诺——铺成背景全尺寸，反正是空绘制、
            // isUserInteractionEnabled=false 不吃命中，零成本换确定性。
            .accessibilityHidden(true)
        }
        .fullScreenCover(isPresented: $showLogin) {
            // LoginView harvests WebView cookies into cookieStore and calls
            // markLoggedIn itself; the state flip refires .task(id:) below.
            LoginView(isPresented: $showLogin)
        }
        // 全屏媒体盖页：宿主是根 Group（独立 MediaPresenterHost 观察，不触发 TabView 重算）。
        .modifier(MediaPresenterHost(mediaPresenter: mediaPresenter))
        .environmentObject(mediaPresenter)
        .task(id: session.state) { await feed.refreshIfNeeded() }
        // 登录态切换后清掉内存里的旧流再重新拉（退出/换号/过期重登）。
        // 真登出（换号）时三个标签的栈也一起清——path 挂在 ContentView 的
        // @State 上，不清理重登后会把上一个号的导航现场还回来。
        // needsLogin 不清：重登回来栈还在，和 feed 同一份「都在」的语义。
        .onChange(of: session.state) { _, state in
            feed.reset()
            hotFeed.reset()
            homeChannels.resetFeeds()
            if state == .loggedOut {
                timelinePath = NavigationPath()
                trendingPath = NavigationPath()
                minePath = NavigationPath()
            }
        }
        #if DEBUG
        .task { await debugDriveIfNeeded() }
        #endif
    }

    // MARK: - 底部三标签（spec v1.7 §4：系统玻璃底栏，滚动下沉收起）

    private var tabView: some View {
        TabView(selection: $selectedTab) {
            // 首页：house / house.fill · 可自定义多频道顶栏（关注 / 推荐 / 榜单 / 同城 / 自定义标签）
            Tab(value: WLTab.timeline) {
                WeilanNavStack(path: $timelinePath, feed: feed, hotFeed: hotFeed,
                               homeChannels: homeChannels, notifications: notifications,
                               mediaPresenter: mediaPresenter, tabName: "首页") {
                    FeedView(feed: feed, hotFeed: hotFeed, homeChannels: homeChannels,
                             notifications: notifications, reselect: tabReselect)
                }
            } label: {
                Label("首页", systemImage: selectedTab == .timeline ? "house.fill" : "house")
                    .accessibilityLabel("首页标签")
                    // spec §31.2 a11y：双击语义只进 hint 不进主 label。
                    .accessibilityHint("双击回到顶部并刷新")
            }
            // 趋势：flame / flame.fill · 屏 17（v1.8 只留热搜五榜）
            Tab(value: WLTab.trending) {
                WeilanNavStack(path: $trendingPath, feed: feed, hotFeed: hotFeed,
                               homeChannels: homeChannels, notifications: notifications,
                               mediaPresenter: mediaPresenter, tabName: "趋势") {
                    // 点榜词 → 留在趋势标签，直接在趋势自己的导航栈内 push
                    // 搜索预填直出结果；返回退回趋势原位，不切底栏、不动首页栈。
                    TrendingView(reselect: tabReselect) { term in
                        trendingPath.append(TermSearchLink(term: term))
                        SessionDiagnostics.shared.log("nav", "趋势栈 push TermSearchLink(词:\(term))")
                    }
                }
            } label: {
                Label("趋势", systemImage: selectedTab == .trending ? "flame.fill" : "flame")
                    .accessibilityHint("双击回到顶部并刷新")
            }
            // 我的：person.crop.circle / .fill · 屏 18
            Tab("我的",
                systemImage: selectedTab == .mine ? "person.crop.circle.fill" : "person.crop.circle",
                value: WLTab.mine) {
                WeilanNavStack(path: $minePath, feed: feed, hotFeed: hotFeed,
                               homeChannels: homeChannels, notifications: notifications,
                               mediaPresenter: mediaPresenter, tabName: "我的") {
                    MineView(notifications: notifications)
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown) // iOS 26：滚下收起底栏
        // 跨标签切换通道（spec §22/§19）：搜索内热搜行 → 趋势标签等。
        // 声明序即文档序：0=首页 1=趋势 2=我的。
        .environment(\.wlSelectTab, WLSelectTab { index in
            switch index {
            case 1:
                // 已在趋势标签（如从热搜进入搜索后点「热搜」）时退回趋势根页看榜单
                if selectedTab == .trending {
                    trendingPath = NavigationPath()
                } else {
                    selectedTab = .trending
                }
            case 2: selectedTab = .mine
            default: selectedTab = .timeline
            }
        })
    }

    #if DEBUG
    // MARK: - 假数据复核（WEILAN_FIXTURES=1，不进 Release）

    /// 假登录进 Feed，再把 WEILAN_SCREEN 指定的屏推上时间线标签的导航栈。
    /// 等 0.5s 让根视图落定再推，否则推的时机会被登录态翻转吃掉。
    @MainActor
    private func debugDriveIfNeeded() async {
        guard DebugFixtures.enabled, !didDebugDrive else { return }
        didDebugDrive = true
        SessionStore.shared.markLoggedIn(uid: DebugFixtures.ownUID)
        guard let key = DebugFixtures.screen else { return }
        try? await Task.sleep(for: .milliseconds(500))
        // v1.7 多栈：复核推屏全部落在默认选中的时间线标签栈上。
        switch key {
        case "search": timelinePath.append(DebugFixtures.DebugScreenLink.search)
        case "hot": timelinePath.append(DebugFixtures.DebugScreenLink.hot)
        // §18 三屏复核：消息中心 → 会话列表 → 聊天页逐层推
        case "messages": timelinePath.append(DebugFixtures.DebugScreenLink.messages)
        case "dm":
            timelinePath.append(DebugFixtures.DebugScreenLink.messages)
            timelinePath.append(DMListLink())
        case "chat":
            timelinePath.append(DebugFixtures.DebugScreenLink.messages)
            timelinePath.append(DMListLink())
            timelinePath.append(DMChatLink(uid: DebugFixtures.chatPeerUID))
        case "profile": timelinePath.append(UserLink(uid: DebugFixtures.profileUID))
        case "relation": timelinePath.append(RelationLink(
            uid: DebugFixtures.profileUID, kind: .following, title: "关注"))
        case "repost": timelinePath.append(RepostChainLink(post: DebugFixtures.repostOriginal()))
        // 屏 13 / 自定义频道复核：feed 的 onAppear 自己弹 sheet（sheet 不走路径）
        case "compose", "customizeTabs": break
        case "detail": timelinePath.append(DetailLink(post: DebugFixtures.commentPost()))
        case "mine": selectedTab = .mine
        case "refreshPosition":
            selectedTab = .mine
            minePath.append(DebugFixtures.DebugScreenLink.refreshPosition)
        // v1.8b 播放器复核：直接呈现全屏播放器（sheet 盖在 feed 上）。
        // fullScreenCover 过早调用会被 SwiftUI 吞掉，等 feed 稳定后再弹。
        case "video":
            if let url = URL(string: "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4") {
                try? await Task.sleep(for: .milliseconds(1600))
                mediaPresenter.showVideo(url: url)
            }
        default: break
        }
    }
    #endif

    // MARK: - 欢迎页（spec §10.5；全屏，产品名+口号只在这和关于页出现）

    private var welcomeView: some View {
        VStack(spacing: 0) {
            Spacer()
            WLRippleMark(size: 56)
                .padding(.bottom, 18)
            Text("微澜")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Color.wl.t1)
            Text("微波之间，静观世界")
                .font(.system(size: 15))
                .foregroundStyle(Color.wl.t2)
                .padding(.top, 10)
            Button {
                showLogin = true
            } label: {
                Text("登录微博")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.wl.accentOn)
                    .padding(.horizontal, 36)
                    .frame(height: 44)
                    .background(Color.wl.accent, in: Capsule())
            }
            .buttonStyle(WLPressScaleButtonStyle())
            .padding(.top, 28)
            Spacer()
            Text("在微博官方页面登录，微澜不保存你的密码")
                .font(.footnote) // 13pt
                .foregroundStyle(Color.wl.t2) // spec §10.5：13 t2
                .multilineTextAlignment(.center)
                .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .background(Color.wl.bg)
    }

    // MARK: - 登录过期（v1.2：全屏态，不是弹层；spec §10.5：22 Bold t1 + 44pt 胶囊）

    private var needsLoginView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Color.wl.t3)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text("登录过期了")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color.wl.t1)
            Text("微博的登录状态会定期失效，重新登录一次就好，你的东西都在微博上。")
                .font(.system(size: 14))
                .foregroundStyle(Color.wl.t2)
                .lineSpacing(3)
                .multilineTextAlignment(.center)
            Button {
                showLogin = true
            } label: {
                Text("重新登录")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.wl.accentOn)
                    .padding(.horizontal, 32)
                    .frame(height: 44)
                    .background(Color.wl.accent, in: Capsule())
            }
            .buttonStyle(WLPressScaleButtonStyle())
            .padding(.top, 12)
            // 诊断行：最后一次被拒的响应码 + 带出的 Cookie 名——
            // 修没修对截图一眼可见，真机没有 log 可看。
            if let note = SessionStore.shared.lastRejection {
                Text(note)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.wl.t3.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
            }
            // 过期屏上直接放复制——用户到得了这里，设置不一定进得去。
            Button {
                Task {
                    UIPasteboard.general.string = await SessionDiagnostics.shared.report()
                    WLToastCenter.shared.show("已复制，直接贴过来就行")
                }
            } label: {
                Text("复制诊断信息")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
                    .underline()
                    .frame(minHeight: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .background(Color.wl.bg)
    }
}

// MARK: - 首次加载

private extension FeedStore {
    /// Fires on appear and again when login state flips — after LoginView
    /// succeeds we want an immediate fetch even if the last try errored.
    func refreshIfNeeded() async {
        // spec §11「打开时自动刷新」（默认开）：「每次打开微澜，首页
        // 自动刷到最新」——冷启只刷关注流（推荐流保持懒加载），与列表空不空无关
        // （有缓存先看着，新的刷出来覆盖）。关了只靠下拉手势，空态的「刷新」钮还在。
        guard WLSettings.autoRefresh else { return }
        if !isLoading {
            await refresh()
        }
    }
}

#Preview {
    ContentView()
}
