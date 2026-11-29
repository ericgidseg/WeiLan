import Foundation

/// 首页频道标签类型。
enum HomeChannelKind: String, Codable, Hashable, Sendable {
    /// 关注时间线（`FeedStore`）
    case following
    /// 热门/推荐流（`HotFeedStore`，`containerid=102803`）
    case recommend
    /// 首页内嵌热搜榜单（`HotStore` 五榜）
    case hotBoard
    /// 微博内置垂直频道（同城 `102803_2222` 及 `102803_ctg1_*` 分类流，支持搜索降级）
    case channelFeed
    /// 用户自定义关键词/话题标签（走 `searchPosts`）
    case customTopic
}

/// 首页可自定义频道标签模型。
struct HomeChannel: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    let kind: HomeChannelKind
    var containerID: String?
    var query: String?
    var isBuiltIn: Bool
    var isLocked: Bool

    init(
        id: String,
        title: String,
        kind: HomeChannelKind,
        containerID: String? = nil,
        query: String? = nil,
        isBuiltIn: Bool = false,
        isLocked: Bool = false
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.containerID = containerID
        self.query = query
        self.isBuiltIn = isBuiltIn
        self.isLocked = isLocked
    }

    /// 搜索降级或自定义话题使用的有效查询词。
    var effectiveQuery: String {
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            return q
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 默认内置核心频道

    static let following = HomeChannel(
        id: "following",
        title: "关注",
        kind: .following,
        containerID: nil,
        query: nil,
        isBuiltIn: true,
        isLocked: true
    )

    static let recommend = HomeChannel(
        id: "recommend",
        title: "推荐",
        kind: .recommend,
        containerID: "102803",
        query: nil,
        isBuiltIn: true,
        isLocked: false
    )

    static let hotBoard = HomeChannel(
        id: "hotBoard",
        title: "榜单",
        kind: .hotBoard,
        containerID: nil,
        query: nil,
        isBuiltIn: true,
        isLocked: false
    )

    /// 同城频道：`m.weibo.cn/api/config/list` 与桌面端 `allGroups` 实测 `containerid=102803_2222`，
    /// 若账号无定位或容器回空则自动降级到 `query: "同城"` 搜索流。
    static let local = HomeChannel(
        id: "local",
        title: "同城",
        kind: .channelFeed,
        containerID: "102803_2222",
        query: "同城",
        isBuiltIn: true,
        isLocked: false
    )

    // MARK: - 可选内置垂直频道（实测 m.weibo.cn / weibo.com 官方 102803_ctg1_* 容器 ID）

    static let tech = HomeChannel(
        id: "tech",
        title: "科技",
        kind: .channelFeed,
        containerID: "102803_ctg1_2088_-_ctg1_2088",
        query: "科技",
        isBuiltIn: true,
        isLocked: false
    )

    static let digital = HomeChannel(
        id: "digital",
        title: "数码",
        kind: .channelFeed,
        containerID: "102803_ctg1_5088_-_ctg1_5088",
        query: "数码",
        isBuiltIn: true,
        isLocked: false
    )

    static let entertainment = HomeChannel(
        id: "entertainment",
        title: "娱乐",
        kind: .channelFeed,
        containerID: "102803_ctg1_4288_-_ctg1_4288",
        query: "娱乐",
        isBuiltIn: true,
        isLocked: false
    )

    static let sports = HomeChannel(
        id: "sports",
        title: "体育",
        kind: .channelFeed,
        containerID: "102803_ctg1_1388_-_ctg1_1388",
        query: "体育",
        isBuiltIn: true,
        isLocked: false
    )

    static let food = HomeChannel(
        id: "food",
        title: "美食",
        kind: .channelFeed,
        containerID: "102803_ctg1_2688_-_ctg1_2688",
        query: "美食",
        isBuiltIn: true,
        isLocked: false
    )

    static let travel = HomeChannel(
        id: "travel",
        title: "旅游",
        kind: .channelFeed,
        containerID: "102803_ctg1_2588_-_ctg1_2588",
        query: "旅游",
        isBuiltIn: true,
        isLocked: false
    )

    static let movie = HomeChannel(
        id: "movie",
        title: "电影",
        kind: .channelFeed,
        containerID: "102803_ctg1_3288_-_ctg1_3288",
        query: "电影",
        isBuiltIn: true,
        isLocked: false
    )

    static let gaming = HomeChannel(
        id: "gaming",
        title: "游戏",
        kind: .channelFeed,
        containerID: "102803_ctg1_4888_-_ctg1_4888",
        query: "游戏",
        isBuiltIn: true,
        isLocked: false
    )

    static let humor = HomeChannel(
        id: "humor",
        title: "搞笑",
        kind: .channelFeed,
        containerID: "102803_ctg1_4388_-_ctg1_4388",
        query: "搞笑",
        isBuiltIn: true,
        isLocked: false
    )

    static let finance = HomeChannel(
        id: "finance",
        title: "财经",
        kind: .channelFeed,
        containerID: "102803_ctg1_6388_-_ctg1_6388",
        query: "财经",
        isBuiltIn: true,
        isLocked: false
    )

    static let photography = HomeChannel(
        id: "photography",
        title: "摄影",
        kind: .channelFeed,
        containerID: "102803_ctg1_4988_-_ctg1_4988",
        query: "摄影",
        isBuiltIn: true,
        isLocked: false
    )

    static let society = HomeChannel(
        id: "society",
        title: "社会",
        kind: .channelFeed,
        containerID: "102803_ctg1_4188_-_ctg1_4188",
        query: "社会",
        isBuiltIn: true,
        isLocked: false
    )

    // MARK: - 目录集合

    static let defaultEnabled: [HomeChannel] = [
        .following,
        .recommend,
        .hotBoard,
        .local,
    ]

    static let builtInCatalog: [HomeChannel] = defaultEnabled + [
        .tech,
        .digital,
        .entertainment,
        .sports,
        .food,
        .travel,
        .movie,
        .gaming,
        .humor,
        .finance,
        .photography,
        .society,
    ]
}
