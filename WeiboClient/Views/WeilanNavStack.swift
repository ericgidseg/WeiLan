@preconcurrency import SwiftUI

// MARK: - 微澜导航栈容器（spec v1.7 §4：三标签各持独立栈）

/// 「NavigationStack(path:) + 全部 navigationDestination + wlNavigate/openURL
/// 环境注入」复用件。底部三个标签各持一个实例、`path` 每标签独立——
/// 切标签保活不重置、不重拉；趋势/我的里点卡片进详情同样落进本标签的栈。
///
/// - 所有 destination 在每个栈上都注册，任何标签里点链接都不落空。
/// - `wlNavigate` 闭包捕获的是本栈的 path binding：深链/程序化 push
///   落到「发出点所在标签」的栈上（v1.7 多栈改造，原单栈语义平移）。
/// - `notifications` 单例共享：时间线 tray 角标、我的屏入口行角标、
///   屏 14/15 同源一份未读数。
struct WeilanNavStack<Content: View>: View {
    /// 本标签的导航路径（@State 在 ContentView 里每标签各持一份）。
    @Binding var path: NavigationPath
    /// 只传递与闭包捕获、不读取 @Published：不用 @ObservedObject，避免任意一栏
    /// 刷新/点赞/未读更新触发全部三个标签的 NavigationStack 整棵重算。
    let feed: FeedStore
    let hotFeed: HotFeedStore
    let homeChannels: HomeChannelStore
    let notifications: NotificationStore
    /// 全屏媒体呈现中心：正文/评论链接命中 sinaimg 开查看器、其余 http(s)
    /// 进 Safari 页——呈现态在根部挂死（见 MediaPresenter 头注），这里只调方法。
    let mediaPresenter: MediaPresenter
    /// 诊断日志里的标签名（时间线/趋势/我的），只进日志不进 UI。
    var tabName: String = "?"
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack(path: $path) {
            content()
                // spec §28 v1.8d：恢复左缘右滑返回——隐藏系统栏自绘顶栏把
                // UIKit 的 interactivePopGestureRecognizer 弄哑了（对整个栈生效），
                // 换「只看栈里有没有上一级」的委托按标准做法补回来。
                .wlEnableEdgeSwipeBack()
                .navigationDestination(for: WeiboPost.self) { post in
                    StatusDetailView(
                        post: post,
                        onLikeChange: { liked, count in
                            // 详情里翻赞后同步关注、推荐与全部首页频道流（§17.4）；未命中即 no-op
                            feed.applyLike(id: post.id, liked: liked, attitudes: count)
                            hotFeed.applyLike(id: post.id, liked: liked, attitudes: count)
                            homeChannels.applyLike(id: post.id, liked: liked, attitudes: count)
                        },
                        onRepost: {
                            feed.applyRepost(id: post.id)
                            hotFeed.applyRepost(id: post.id)
                            homeChannels.applyRepost(id: post.id)
                        }
                    )
                    .wlHideTabBarInPushedPage()
                }
                .navigationDestination(for: DetailLink.self) { link in
                    StatusDetailView(
                        post: link.post,
                        focusComment: link.focusComment,
                        onLikeChange: { liked, count in
                            feed.applyLike(id: link.post.id, liked: liked, attitudes: count)
                            hotFeed.applyLike(id: link.post.id, liked: liked, attitudes: count)
                            homeChannels.applyLike(id: link.post.id, liked: liked, attitudes: count)
                        },
                        onRepost: {
                            feed.applyRepost(id: link.post.id)
                            hotFeed.applyRepost(id: link.post.id)
                            homeChannels.applyRepost(id: link.post.id)
                        }
                    )
                    .wlHideTabBarInPushedPage()
                }
                .navigationDestination(for: UserLink.self) { link in
                    ProfileView(uid: link.uid)
                        .wlHideTabBarInPushedPage()
                }
                .navigationDestination(for: RelationLink.self) { link in
                    UserListView(uid: link.uid, kind: link.kind, title: link.title)
                        .wlHideTabBarInPushedPage()
                }
                .navigationDestination(for: RepostChainLink.self) { link in
                    RepostChainView(post: link.post)
                        .wlHideTabBarInPushedPage()
                }
                .navigationDestination(for: MentionLink.self) { link in
                    MentionProfileView(name: link.name)
                        .wlHideTabBarInPushedPage()
                }
                // 趋势屏点榜词 → 本标签导航栈内 push 搜索预填直出结果
                .navigationDestination(for: TermSearchLink.self) { link in
                    SearchView(initialTerm: link.term)
                        .wlHideTabBarInPushedPage()
                }
                // spec §18：屏 15 会话列表 / 屏 16 聊天页
                .navigationDestination(for: DMListLink.self) { _ in
                    DMListView(notifications: notifications)
                        .wlHideTabBarInPushedPage()
                }
                .navigationDestination(for: DMChatLink.self) { link in
                    DMChatView(link: link)
                        .wlHideTabBarInPushedPage()
                }
                #if DEBUG
                .navigationDestination(for: DebugFixtures.DebugScreenLink.self) { link in
                    // 搜索/热搜没有自己的导航 payload，复核时才有入口。
                    switch link {
                    case .search: SearchView()
                            .wlHideTabBarInPushedPage()
                    case .hot: HotListView(onPick: nil)
                            .wlHideTabBarInPushedPage()
                    case .messages: MessageCenterView(notifications: notifications)
                            .wlHideTabBarInPushedPage()
                    case .refreshPosition: RefreshPositionSettingsView()
                            .wlHideTabBarInPushedPage()
                    }
                }
                #endif
        }
        // 深链之外的程序化 push：卡片操作条「评论」→ DetailLink、我的屏
        // 头卡 → UserLink 等。必须按具体类型 append——AnyHashable 直接进
        // NavigationPath 会匹配不上 navigationDestination(for:)，落出
        // 警告占位屏。闭包捕获本栈 path binding（值类型，避开 Swift 6 下
        // @Sendable 闭包变异 actor 隔离 self 的告警）：哪个标签发出的
        // 推哪个标签的栈。
        .environment(\.wlNavigate, WLNavigate { [pathBinding = _path, tabName = self.tabName] value in
            // 「正文点击跳搜索」取证（yahaha 真机案）：每次程序化 push 记
            // payload 类型+落点标签，用户复现后看事件链一贴便知是哪条路径推的。
            let kind: String
            switch value {
            case let link as DetailLink:
                pathBinding.wrappedValue.append(link); kind = "DetailLink\(link.focusComment ? "(评论)" : "")"
            case let post as WeiboPost:
                pathBinding.wrappedValue.append(post); kind = "WeiboPost(\(post.id))"
            case let user as UserLink:
                pathBinding.wrappedValue.append(user); kind = "UserLink(\(user.uid))"
            case let link as RelationLink:
                pathBinding.wrappedValue.append(link); kind = "RelationLink"
            case let link as DMListLink:
                pathBinding.wrappedValue.append(link); kind = "DMListLink"
            case let link as DMChatLink:
                pathBinding.wrappedValue.append(link); kind = "DMChatLink"
            case let link as TermSearchLink:
                pathBinding.wrappedValue.append(link); kind = "TermSearchLink(词:\(link.term))"
            default:
                kind = "未识别:\(type(of: value))"
            }
            SessionDiagnostics.shared.log("nav", "\(tabName)栈 push \(kind)")
        })
        // weilan:// 深链接管：uid 直进屏 10；昵称走 MentionProfileView 搜人。
        // 正文/评论里的 http(s) 链接（WLText 挂在 .link 上）按宿主分发：
        // sinaimg 直链 → 单图查看器；其余 → 应用内 Safari 页。剩下的
        // 非 http(s) scheme 交回系统。
        .environment(\.openURL, OpenURLAction { [pathBinding = _path, presenter = mediaPresenter] url in
            if let target = WLDeepLink.target(of: url) {
                switch target {
                case .uid(let uid):
                    pathBinding.wrappedValue.append(UserLink(uid: uid))
                case .mention(let name):
                    pathBinding.wrappedValue.append(MentionLink(name: name))
                case .topic(let term):
                    // v1.8c：#话题# 永远进应用内搜索预填直出，不落 Safari。
                    pathBinding.wrappedValue.append(TermSearchLink(term: term))
                }
                return .handled
            }
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                if url.host?.lowercased().hasSuffix("sinaimg.cn") == true {
                    // sinaimg 直链：没有整组图可拼，单张进查看器；
                    // 点到的 URL 本身就是大图，small/large 同一条。
                    let media = WeiboMedia(small: url.absoluteString,
                                           large: url.absoluteString, videoURL: nil)
                    presenter.showPhoto(media: [media], index: 0)
                } else {
                    // v1.8c 修 403 根因：「查看图片」类链接的 href 是 t.cn 短链
                    // 或站内跳转链，不是 sinaimg 直链——直接进 Safari 的话不带
                    // Referer 请求 sinaimg 必 403。规格 §26：按展开后的最终
                    // 地址判断类型，判不准的保守进浏览器。openURL 同步返回，
                    // 展开异步做：解析完按最终地址重新分类一次。
                    Task { @MainActor in
                        let final = await LinkResolver.shared.resolve(url)
                        SessionDiagnostics.shared.log("nav", "链接展开 \(url.absoluteString) → \(final.absoluteString)")
                        if final.host?.lowercased().hasSuffix("sinaimg.cn") == true {
                            let media = WeiboMedia(small: final.absoluteString,
                                                   large: final.absoluteString, videoURL: nil)
                            presenter.showPhoto(media: [media], index: 0)
                        } else {
                            presenter.showSafari(final)
                        }
                    }
                }
                return .handled
            }
            return .systemAction
        })
    }
}


// MARK: - spec §29 v1.8e：进了一级的页面藏底部标签栏

/// 挂在 navigationDestination 返回视图的声明处——该视图进栈后底部
/// 标签栏隐藏，pop 回根页（首页/趋势/我的）自动恢复，不用手动管
/// 显隐状态。详情页的评论输入条从此直接贴屏幕底（原版微博行为）。
extension View {
    @ViewBuilder
    func wlHideTabBarInPushedPage() -> some View {
        if #available(iOS 16.0, *) {
            self.toolbar(.hidden, for: .tabBar)
        } else {
            self
        }
    }
}
