#if DEBUG
import Foundation

/// 设计复核用的假数据层（**DEBUG 限定，不进 Release**）。
///
/// 开启方式（模拟器 launch 环境变量）：
/// - `WEILAN_FIXTURES=1`：各 Store 的 refresh/search 直接回假数据，不走网络。
/// - `WEILAN_SCREEN=<key>`：ContentView 自动登录并把目标屏推上导航栈——
///   `search` / `hot` / `profile` / `relation` / `repost`（spec v1.3 §16 五屏）。
/// - `WEILAN_NOAUTOSEARCH=1`：配合 `search` 用，停在「未搜索」态看历史+热搜入口。
///
/// 图片走 picsum.photos 公网图床（无需微博 cookie），截图看起来像真实内容。
/// 模型一律经 `init?(json:)` 喂 JSONValue 造出来（WeiboPost/WeiboComment 没有
/// memberwise init）；WeiboUser 走公开 memberwise。
enum DebugFixtures {

    /// 搜索/热搜/消息中心没有自己的导航 payload——复核时靠 WEILAN_SCREEN 推屏。
    enum DebugScreenLink: Hashable {
        case search
        case hot
        /// spec §18 屏 14 消息中心（dm/chat 靠它垫底逐级推）。
        case messages
        /// 阅读设置：首页刷新后的位置
        case refreshPosition
    }

    static let enabled = ProcessInfo.processInfo.environment["WEILAN_FIXTURES"] == "1"
    static let screen: String? = ProcessInfo.processInfo.environment["WEILAN_SCREEN"]
    static let noAutoSearch = ProcessInfo.processInfo.environment["WEILAN_NOAUTOSEARCH"] == "1"

    /// 假登录账号 uid（`SessionStore.markLoggedIn`）。
    static let ownUID = "1000000001"
    /// 屏 10/11 复核用的主页 uid——UserLink / RelationLink 都指它。
    static let profileUID = "2656274875"

    // MARK: - 用户（memberwise init）

    private static func u(
        _ id: String, _ name: String, _ seed: String,
        verified: Bool = false, verifiedReason: String? = nil,
        followers: Int, friends: Int, statuses: Int,
        following: Bool = false, followMe: Bool = false, bio: String? = nil
    ) -> WeiboUser {
        WeiboUser(
            id: id, screenName: name,
            avatar: "https://picsum.photos/seed/\(seed)/200/200",
            verified: verified, followersCount: followers, friendsCount: friends,
            statusesCount: statuses, verifiedReason: verifiedReason,
            following: following, followMe: followMe, description: bio
        )
    }

    private static func followed(_ x: WeiboUser) -> WeiboUser {
        WeiboUser(id: x.id, screenName: x.screenName, avatar: x.avatar,
                  verified: x.verified, followersCount: x.followersCount,
                  friendsCount: x.friendsCount, statusesCount: x.statusesCount,
                  verifiedReason: x.verifiedReason, following: true,
                  followMe: x.followMe, description: x.description)
    }

    static let photographer = u(
        profileUID, "林小满在拍照", "weilan-xiaoman",
        verified: true, verifiedReason: "摄影博主",
        followers: 128_600, friends: 312, statuses: 2_874,
        bio: "人像与街头摄影，常驻北京。每周三晚 8 点直播修图，合作请私信。")
    static let techXin = u(
        "1742566624", "科技小辛", "weilan-techxin",
        verified: true, verifiedReason: "数码博主",
        followers: 2_340_000, friends: 588, statuses: 9_412,
        bio: "数码评测 · 不吹不黑。商务合作请私信。")
    static let oldHuang = u(
        "1987654321", "数码圈老黄", "weilan-laohuang",
        followers: 86_400, friends: 402, statuses: 5_120,
        bio: "混了十年的数码媒体老兵，什么机器都摸过。")
    static let cityWatcher = u(
        "5123456780", "城市观察者", "weilan-city",
        followers: 45_200, friends: 230, statuses: 1_864,
        bio: "记录城市缝隙里的光。")
    static let mayKitchen = u(
        "3298761205", "阿may的小厨房", "weilan-may",
        followers: 23_700, friends: 198, statuses: 942,
        bio: "家常菜 · 烘焙 · 一人食。")
    static let radioFM = u(
        "4455667788", "深夜电台FM", "weilan-radio",
        followers: 156_800, friends: 96, statuses: 3_330,
        bio: "每晚 23 点，用音乐和故事陪你入睡。")
    static let corgi = u(
        "2200119988", "一只柯基", "weilan-corgi",
        followers: 67_900, friends: 154, statuses: 1_205,
        bio: "柯基多多的日常，屁股比脸圆。")
    static let traveler = u(
        "6677889900", "旅行青蛙菌", "weilan-travel",
        followers: 31_400, friends: 287, statuses: 2_041,
        bio: "背包在路上，一年十二个城市。")
    static let jayFans = u(
        "1729338451", "周杰伦歌迷会", "weilan-jayfans",
        verified: true, verifiedReason: "周杰伦歌迷会官方微博",
        followers: 892_000, friends: 78, statuses: 15_640,
        bio: "杰迷聚集地 · 演唱会资讯 · 应援公告。")
    static let concertDesk = u(
        "1665448390", "演唱会资讯台", "weilan-concert",
        followers: 204_500, friends: 132, statuses: 8_977, following: true,
        bio: "全国演出排期、开票提醒、座位图。")
    static let maimai = u(
        "5544332211", "麦兜不是兜", "weilan-maidou",
        followers: 5_820, friends: 341, statuses: 667,
        bio: "在电影院和演唱会之间来回横跳。")
    static let tinbox = u(
        "8899776655", "半岛铁盒", "weilan-tinbox",
        followers: 1_243, friends: 129, statuses: 310,
        bio: "听歌、看演出、记录生活。")

    private static let allUsers: [WeiboUser] = [
        photographer, techXin, oldHuang, cityWatcher, mayKitchen, radioFM,
        corgi, traveler, jayFans, concertDesk, maimai, tinbox,
    ]

    /// 屏 10 头区：uid 命中 fixture 用户就用本人，否则造一个同名同 uid 的路人。
    static func user(for uid: String) -> WeiboUser {
        if uid == ownUID {
            return u(ownUID, "微澜内测账号", "weilan-self",
                     followers: 128, friends: 96, statuses: 45,
                     bio: "微澜设计复核专用账号。")
        }
        return allUsers.first { $0.id == uid }
            ?? u(uid, "微博用户\(uid.suffix(4))", "weilan-\(uid)",
                 followers: 1_024, friends: 256, statuses: 88,
                 bio: "这个人很懒，什么都没有留下。")
    }

    /// 昵称反查 fixture 用户（@ 链复核用）：MentionProfileView 的昵称解 uid
    /// 在假数据模式下不走网络，靠这里命中。全量扫本文件定义的 fixture 用户
    /// + 内测账号（通知假数据里全是 @微澜内测账号），screenName 精确匹配。
    static func fixtureUser(named name: String) -> WeiboUser? {
        let all: [WeiboUser] = [
            photographer, techXin, oldHuang, cityWatcher, mayKitchen, radioFM,
            corgi, traveler, jayFans, concertDesk, maimai, tinbox, weiboAdmin,
            user(for: ownUID),
        ]
        return all.first { $0.screenName == name }
    }

    // MARK: - JSON 造模型（WeiboPost 只能走 init?(json:)）

    /// `seconds` 秒前的微博时间戳（"Tue Oct 15 15:02:18 +0800 2024" 同款，东八区）。
    private static func ago(_ seconds: TimeInterval) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        f.dateFormat = "EEE MMM d HH:mm:ss Z yyyy"
        return f.string(from: Date(timeIntervalSinceNow: -seconds))
    }

    private static func userJSON(_ x: WeiboUser) -> JSONValue {
        var o: [String: JSONValue] = [
            "idstr": .string(x.id),
            "screen_name": .string(x.screenName),
            "followers_count": .int(x.followersCount),
            "friends_count": .int(x.friendsCount),
            "statuses_count": .int(x.statusesCount),
            "verified": .bool(x.verified),
            "following": .bool(x.following),
            "follow_me": .bool(x.followMe),
        ]
        if let avatar = x.avatar { o["avatar_hd"] = .string(avatar) }
        if let reason = x.verifiedReason { o["verified_reason"] = .string(reason) }
        if let bio = x.description { o["description"] = .string(bio) }
        return .object(o)
    }

    private static func picJSON(_ seed: String, width: Int = 600, height: Int = 400) -> JSONValue {
        let url = "https://picsum.photos/seed/\(seed)/\(width)/\(height)"
        let geo: JSONValue = .object(["width": .int(width), "height": .int(height)])
        return .object([
            "url": .string(url),
            "geo": geo,
            "large": .object(["url": .string(url), "geo": geo]),
        ])
    }

    private static func postJSON(
        _ id: String, _ bid: String, _ secondsAgo: TimeInterval,
        user: WeiboUser, text: String, source: String = "微博 weibo.com",
        reposts: Int = 0, comments: Int = 0, likes: Int = 0,
        pics: [String] = [], retweeted: JSONValue? = nil
    ) -> JSONValue {
        var o: [String: JSONValue] = [
            "idstr": .string(id),
            "bid": .string(bid),
            "mid": .string(id),
            "created_at": .string(ago(secondsAgo)),
            "text": .string(text),
            "source": .string(source),
            "reposts_count": .int(reposts),
            "comments_count": .int(comments),
            "attitudes_count": .int(likes),
            "user": userJSON(user),
        ]
        if !pics.isEmpty {
            o["pics"] = .array(pics.map { picJSON($0) })
        }
        if let retweeted {
            o["retweeted_status"] = retweeted
        }
        return .object(o)
    }

    /// fixture JSON 写错时 DEBUG 下尽早炸出来，比静默空列表好排查。
    private static func post(_ json: JSONValue) -> WeiboPost {
        guard let post = WeiboPost(json: json) else {
            assertionFailure("DebugFixtures: malformed post JSON")
            // assertion 不拦 release-of-debug，兜底一条空帖防崩。
            return WeiboPost(json: .object([
                "idstr": .string("0"), "text": .string(""),
            ]))!
        }
        return post
    }

    // MARK: - 时间线（feed 打底用，推屏后在它背后）

    static func timelinePosts() -> [WeiboPost] {
        let noodle = postJSON(
            "5168002001", "PxInner1", 5_400,
            user: mayKitchen,
            text: "深夜放毒：刚出锅的葱油拌面，浇头是自己熬的虾籽酱。有没有人跟我一样喜欢把蛋黄戳破拌进去？[馋嘴]",
            reposts: 312, comments: 89, likes: 2_300,
            pics: ["weilan-noodle1", "weilan-noodle2"])
        return [
            postJSON(
                "5168001001", "Px00001", 720,
                user: photographer,
                // 首条信息流帖带链接命中复核料（WEILAN_SCREEN=detail 驱动不可靠，
                // 复核靠点信息流首条进详情）：裸 @、锚点 @、t.cn 短链跳转「查看图片」
                // （v1.8c 真机形态，验展开后分类）、sinaimg 直链「原图」（验不展开直进
                // 查看器）、纯文本 #话题#、裸 t.cn 短链、[允悲] 表情行内图——
                // 与 commentPost() 同一配方。
                text: "傍晚在胡同口蹲到的光，转角的猫很配合[允悲]。@阿may的小厨房 说好要的原图这就放出来 <a href=\"/n/科技小辛\">@科技小辛</a> 帮我看看后期 <a href=\"https://t.cn/A6imgtest\">查看图片</a> 和 <a href=\"https://wx1.sinaimg.cn/large/006XxXxXx.jpg\">原图</a> #胡同摄影# 机位笔记 https://t.cn/A6test #扫街日记#",
                source: "微博相机",
                reposts: 45, comments: 128, likes: 2_100,
                pics: ["weilan-street1", "weilan-street2", "weilan-street3"]),
            postJSON(
                "5168001002", "Px00002", 3_600,
                user: techXin,
                text: "新一期体验视频剪完了。@数码圈老黄 帮我把最后一段分镜补完，成片周日发。先说结论——这代续航真的能打 https://t.cn/A6Demo\n\n短链图片：<a href=\"https://t.cn/A6imgtest\">查看图片</a>\n直链图片：<a href=\"https://wx1.sinaimg.cn/large/006XxXxXx.jpg\">查看图片</a>",
                reposts: 230, comments: 412, likes: 5_600),
            postJSON(
                "5168001003", "Px00003", 7_200,
                user: traveler,
                text: "这个拌面给我看饿了，转发一下让更多人看到",
                reposts: 18, comments: 34, likes: 460,
                retweeted: noodle),
            postJSON(
                "5168001004", "Px00004", 10_800,
                user: cityWatcher,
                text: "晚高峰的环线，车灯拖成了一条河。今天随手拍里最喜欢的一张。",
                reposts: 12, comments: 56, likes: 980,
                pics: ["weilan-city1"]),
            // v1.8a 验收用：n=2 原博满宽配图转发块 + 原文已删转发块。
            postJSON(
                "5168001007", "Px00007", 14_400,
                user: maimai,
                text: "这两张现场图氛围太好了，存一个",
                reposts: 7, comments: 21, likes: 130,
                retweeted: postJSON(
                    "5168001008", "Px00008", 20_000,
                    user: concertDesk,
                    text: "昨夜小场地收官：安可两次，灯海亮起来的瞬间全场合唱。",
                    reposts: 88, comments: 142, likes: 2_100,
                    pics: ["weilan-rec-live1", "weilan-rec-stage1"])),
            postJSON(
                "5168001009", "Px00009", 21_600,
                user: techXin,
                text: "原博删了也留个记录，当时这条分析挺到位的",
                reposts: 3, comments: 9, likes: 45,
                retweeted: .object([
                    // 原文已删：对象还在、有 id，但服务端不再下发 user 字段
                    // （模型 parse 出 retweeted.user == nil → 不可点占位块）。
                    "idstr": .string("5168001010"),
                    "bid": .string("Px00010"),
                    "text": .string("此微博已被作者删除"),
                ])),
            postJSON(
                "5168001005", "Px00005", 18_000,
                user: radioFM,
                text: "今天不聊歌了。电台后台收到一封来信，听众说他连续加班三周，每天回家的路上都听我们重播。他说凌晨一点的立交桥没什么车，广播里放到《夜曲》的时候，他突然觉得这座城也没那么冷。我们把这条留言念了出来，然后放了整整一小时的慢歌。晚安，路上的每一个人。",
                reposts: 1_204, comments: 2_317, likes: 18_900),
            postJSON(
                "5168001006", "Px00006", 28_800,
                user: oldHuang,
                text: "年度旗舰横评拖更一周，主要是被这三台机器的续航测试搞麻了[跪了]数据明天放出来，先留个悬念：第一名不是最贵的那台。",
                reposts: 96, comments: 301, likes: 3_400),
        ].map(post)
    }

    // MARK: - 首页「推荐」流（v1.8，与「关注」流 id 与内容均独立便于切换辨识）

    static func recommendedPosts() -> [WeiboPost] {
        let concertOrigin = postJSON(
            "5178002001", "PxRecIn1", 4_800,
            user: concertDesk,
            text: "十二月华东演出日历整理好了：上海、杭州、南京三城共 19 场，热门场次记得提前设开票提醒。#演出日历#",
            reposts: 1_540, comments: 612, likes: 11_200,
            pics: ["weilan-rec-stage1"])
        return [
            postJSON(
                "5178001001", "PxRec01", 480,
                user: corgi,
                text: "今天带多多去公园晒太阳，追着落叶跑了半小时，现在趴在地铁口一动不动，彻底没电了[笑cry]#萌宠日常#",
                source: "微博轻享版",
                reposts: 326, comments: 518, likes: 9_420,
                pics: ["weilan-rec-corgi1", "weilan-rec-corgi2", "weilan-rec-corgi3", "weilan-rec-corgi4"]),
            postJSON(
                "5178001002", "PxRec02", 1_900,
                user: jayFans,
                text: "【现场花絮】彩排试音段流出，弦乐编排比去年更厚实，听完前十秒鸡皮疙瘩起来了。#音乐现场#",
                source: "微博视频号",
                reposts: 2_890, comments: 3_412, likes: 38_600,
                pics: ["weilan-rec-live1"]),
            postJSON(
                "5178001003", "PxRec03", 5_100,
                user: maimai,
                text: "收藏了！正好打算下个月去杭州看一场周末场，有没有一起拼车的",
                reposts: 44, comments: 109, likes: 830,
                retweeted: concertOrigin),
            postJSON(
                "5178001004", "PxRec04", 9_600,
                user: mayKitchen,
                text: "降温第一顿热汤面：番茄牛腩炖足两小时，汤头酸甜浓郁，连喝两碗整个人都暖过来了。做法写在评论区，厨房新手也能一次成。",
                reposts: 1_120, comments: 785, likes: 16_300,
                pics: ["weilan-rec-soup1", "weilan-rec-soup2"]),
            postJSON(
                "5178001005", "PxRec05", 16_200,
                user: tinbox,
                text: "翻出十年前买的第一张实体专辑，歌词本边角都起毛了。现在流媒体切歌只要半秒，但反而很少从头到尾安安静静听完一张唱片。你们还留着哪些舍不得扔的老物件？",
                reposts: 412, comments: 1_640, likes: 12_900),
            postJSON(
                "5178001006", "PxRec06", 25_200,
                user: traveler,
                text: "清晨六点的西湖断桥几乎没人，薄雾把远山化成淡墨色。早起虽然痛苦，但推开窗那一刻觉得值了。#城市清晨#",
                reposts: 268, comments: 390, likes: 7_540,
                pics: ["weilan-rec-lake1"]),
        ].map(post)
    }

    // MARK: - 屏 10 个人主页

    /// 林小满在拍照 的微博流（uid == profileUID 时用）。
    static func profilePosts() -> [WeiboPost] {
        let exhibition = postJSON(
            "5169002001", "PxProf01", 172_800,
            user: techXin,
            text: "本周最值得看的十个影像展，北京占三个。#周末去看展#",
            reposts: 88, comments: 45, likes: 1_200)
        return [
            postJSON(
                "5169001001", "PxProf11", 3_600,
                user: photographer,
                text: "新镜头第一拍。35mm 的视角比想象中难驾驭，但空间感是真的好。#器材党#",
                source: "微博相机",
                reposts: 23, comments: 87, likes: 1_540,
                pics: ["weilan-lens1"]),
            postJSON(
                "5169001002", "PxProf12", 86_400,
                user: photographer,
                text: "下周开一个人像布光小课，线上免费，报名链接在置顶评论。从自然光讲到单灯，适合刚入手相机的朋友。",
                reposts: 156, comments: 342, likes: 2_800),
            postJSON(
                "5169001003", "PxProf13", 178_000,
                user: photographer,
                text: "这个展单收藏了，周末走起",
                reposts: 4, comments: 12, likes: 210,
                retweeted: exhibition),
            postJSON(
                "5169001004", "PxProf14", 259_200,
                user: photographer,
                text: "上个月拍的胶片冲扫回来了。颗粒感是数码永远给不了的东西。",
                reposts: 67, comments: 198, likes: 3_900,
                pics: ["weilan-film1", "weilan-film2"]),
            postJSON(
                "5169001005", "PxProf15", 345_600,
                user: photographer,
                text: "直播预告：周三晚八点，聊一组客片从拍摄到修图的全过程，有问题评论区先攒着。",
                reposts: 34, comments: 156, likes: 1_100),
            postJSON(
                "5169001006", "PxProf16", 432_000,
                user: photographer,
                text: "傍晚的什刹海，滑冰的人还没散。",
                reposts: 12, comments: 44, likes: 876,
                pics: ["weilan-ice1", "weilan-ice2", "weilan-ice3"]),
        ].map(post)
    }

    /// ProfileStore 注入点：profileUID 给专属流，其他 uid 也给两条通用帖。
    static func posts(authoredBy user: WeiboUser) -> [WeiboPost] {
        if user.id == profileUID { return profilePosts() }
        return [
            postJSON(
                "5169100001", "PxOther1", 7_200,
                user: user,
                text: "最近更新有点慢，月底集中发一波存货。",
                reposts: 8, comments: 42, likes: 560),
            postJSON(
                "5169100002", "PxOther2", 86_400,
                user: user,
                text: "谢谢大家的关注，有问题可以在评论区交流。",
                reposts: 3, comments: 18, likes: 210),
        ].map(post)
    }

    // MARK: - 屏 9 热搜榜

    /// 12 行：rank 1 置顶、2/3 沸爆、几个 热/新，热度串照 desc_extr 口径。
    static func hotItems() -> [WeiboHotItem] {
        // (词, 文字角标或 nil, 热度串, 置顶, icon 文件名角标或 nil)
        // 真实回包形状（2026-11-27 取证）：card_type_name 常常为空，角标藏在
        // icon 图片 URL 文件名（moter/flags/N_0.png）。fixture 两种形状各留
        // 一半——文字形走老路径，文件名形走新映射路径。
        let rows: [(String, String?, String, Bool, String?,)] = [
            ("2026跨年晚会全阵容官宣", nil, "", true, nil),
            ("周杰伦上海演唱会加场", "沸", "782.4万", false, nil),
            ("国足公布新一期集训名单", "爆", "4569000", false, nil),
            ("全国多地降温超10℃", nil, "210.3万", false, "2"),
            ("高校图书馆凌晨一幕", nil, "98.6万", false, "1"),
            ("新款折叠屏手机发布", nil, "76.2万", false, nil),
            ("大熊猫美香回国", nil, "65.4万", false, nil),
            ("女子地铁让座收到手写感谢信", nil, "52.1万", false, nil),
            ("苹果明年计划启用自研基带", nil, "44.8万", false, "16"),
            ("螺蛳粉申请非遗引热议", nil, "39.5万", false, nil),
            ("年轻人开始流行周末种地", nil, "31.2万", false, nil),
            ("北京下雪", "新", "28.7万", false, nil),
        ]
        var items = rows.enumerated().compactMap { index, row -> WeiboHotItem? in
            var o: [String: JSONValue] = [
                "desc": .string(row.0),
                "scheme": .string("/search?containerid=100103type%3D1%26t%3D10%26q%3D\(row.0)"),
                // 普通条目 pic 是名次图 img_search_N.png（真实回包形状）；
                // 置顶条的 pic 是 img_search_stick@3x.png——置顶身份就靠
                // 这个文件名认，不给任何 is_top/hint 照顾路径。
                "pic": .string(row.3
                    ? "https://simg.s.weibo.com/20180205110043_img_search_stick%403x.png"
                    : "https://simg.s.weibo.com/wb_search_img_search_\(index + 1).png"),
            ]
            // 置顶条照真实回包形状造：不带 desc_extr（原版微博置顶无热度）、
            // 不传 is_top 字段，置顶身份靠 pic 文件名里的 stick 认定。
            if !row.3 {
                o["desc_extr"] = .string(row.2)
            }
            if let label = row.1 {
                o["card_type_name"] = .string(label)
            }
            if let iconKind = row.4 {
                // 文件名形角标：card_type_name 缺省，icon URL 文件名带类型
                // 文件名形角标照真实形状：moter/flags/N_0.png，N 是徽标码
                o["icon"] = .string("https://simg.s.weibo.com/moter/flags/\(iconKind)_0.png")
            }
            return WeiboHotItem(json: .object(o), rank: index + 1)
        }
        // 趋势屏滚动位置记忆的验证需要「比一屏长」的榜：fixture 加长到 40 行
        // （真榜通常 50 条，加长更接近真实手感；重复词按 rank 区分锚点）。
        if items.count < 40 {
            for rank in (items.count + 1)...40 {
                let word = "热搜长尾验证词\(rank)"
                let o: [String: JSONValue] = [
                    "desc": .string(word),
                    "desc_extr": .string("\(50 - rank).\(rank)万"),
                    "scheme": .string("/search?containerid=100103type%3D1%26t%3D10%26q%3D\(word)"),
                ]
                if let item = WeiboHotItem(json: .object(o), rank: rank) {
                    items.append(item)
                }
            }
        }
        return items
    }

    // MARK: - 屏 8 搜索

    /// 结果态默认词（未搜索态不自动搜，见 noAutoSearch）。
    static let searchQuery = "周杰伦"

    static func searchPosts() -> [WeiboPost] {
        var videoPost = postJSON(
            "5172001000", "PxSch00", 900, user: concertDesk,
            text: "周杰伦上海站首场全记录，万人大合唱《七里香》现场，泪目预警。",
            reposts: 3_210, comments: 4_150, likes: 31_000)
        // 视频帖：横屏 16:9 封面（模拟线上真实 page_pic 带宽高），验横屏视频占满列宽。
        if var obj = videoPost.object {
            obj["page_info"] = .object([
                "type": .string("video"),
                "page_pic": .object([
                    "url": .string("https://picsum.photos/seed/weilan-jayv/640/360"),
                    "width": .int(640),
                    "height": .int(360),
                ]),
                "media_info": .object([
                    "mp4_hd_url": .string("https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4"),
                    "duration": .int(754),
                    "video_orientation": .string("horizontal"),
                ]),
            ])
            videoPost = .object(obj)
        }
        // 竖屏 9:16 视频帖：验竖屏视频按原比收口，不再被硬裁成 16:9 横条。
        var verticalVideoPost = postJSON(
            "5172001010", "PxSch10", 680, user: jayFans,
            text: "竖屏现场安可直拍：手机随手录了一段《晴天》大合唱。",
            reposts: 640, comments: 890, likes: 11_400)
        if var obj = verticalVideoPost.object {
            obj["page_info"] = .object([
                "type": .string("video"),
                "page_pic": .object([
                    "url": .string("https://picsum.photos/seed/weilan-jayv-vert/360/640"),
                    "width": .int(360),
                    "height": .int(640),
                ]),
                "media_info": .object([
                    "mp4_hd_url": .string("https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_1MB.mp4"),
                    "duration": .int(42),
                    "video_orientation": .string("vertical"),
                ]),
            ])
            verticalVideoPost = .object(obj)
        }
        // 竖版单图帖（9:16）：带真实 geo 尺寸，走 WLMediaLayout 竖图自然比例。
        var portraitPicPost = postJSON(
            "5172001009", "PxSch09", 450, user: concertDesk,
            text: "竖屏直拍：《晴天》前奏一响全场起立，手机竖录版。",
            reposts: 890, comments: 1_200, likes: 9_800,
            pics: ["weilan-portrait"])
        if var obj = portraitPicPost.object,
           var picsArr = obj["pics"]?.array, !picsArr.isEmpty,
           var first = picsArr[0].object {
            // picsum 竖版图（360×640 = 9:16）
            let geo: JSONValue = .object(["width": .int(360), "height": .int(640)])
            first["url"] = .string("https://picsum.photos/seed/weilan-portrait/360/640")
            first["geo"] = geo
            first["large"] = .object(["url": .string("https://picsum.photos/seed/weilan-portrait/360/640"), "geo": geo])
            picsArr[0] = .object(first)
            obj["pics"] = .array(picsArr)
            portraitPicPost = .object(obj)
        }
        return [
            portraitPicPost,
            videoPost,
            verticalVideoPost,
            postJSON(
                "5172001001", "PxSch01", 1_800, user: jayFans,
                text: "【官宣】周杰伦「嘉年华」世界巡回演唱会上海站加开 12 月 6 日一场，11 月 25 日 12:00 开票。转需。#周杰伦演唱会#",
                reposts: 4_102, comments: 6_883, likes: 52_000,
                pics: ["weilan-jay1"]),
            postJSON(
                "5172001002", "PxSch02", 5_400, user: concertDesk,
                text: "周杰伦上海站座位图出了。内场分区变化不大，看台二层这次视野意外的值，购票前先看这篇避坑指南 https://t.cn/A6Seat",
                reposts: 1_876, comments: 2_340, likes: 18_700),
            postJSON(
                "5172001003", "PxSch03", 9_000, user: tinbox,
                text: "抢到了！！周杰伦我来了！十年老粉泪目[泪] 有没有一起蹲 12.6 场的",
                reposts: 56, comments: 890, likes: 4_500),
            postJSON(
                "5172001004", "PxSch04", 18_000, user: maimai,
                text: "盘点周杰伦历年演唱会名场面，07 年那场《最长的电影》前奏一响全场大合唱，看一次哭一次。",
                reposts: 2_340, comments: 1_205, likes: 23_800,
                pics: ["weilan-jay2", "weilan-jay3", "weilan-jay4"]),
            postJSON(
                "5172001005", "PxSch05", 36_000, user: cityWatcher,
                text: "同事循环了一天《半岛铁盒》，说青春回来了。周杰伦的歌就是这么神奇，前奏三个音就能把人拉回教室后排。",
                reposts: 203, comments: 445, likes: 6_700),
            postJSON(
                "5172001006", "PxSch06", 57_600, user: oldHuang,
                text: "理性讨论：演唱会荧光棒场控这几年进步很大，上次周杰伦现场效果确实震撼。@科技小辛 你们测的灯牌同步就是他家的方案",
                reposts: 89, comments: 176, likes: 2_100),
            postJSON(
                "5172001007", "PxSch07", 72_000, user: radioFM,
                text: "今晚点歌台被周杰伦承包了：《晴天》《七里香》《夜曲》轮着来。你们最想在现场听到哪一首？",
                reposts: 445, comments: 1_822, likes: 9_300),
            postJSON(
                "5172001008", "PxSch08", 86_400, user: traveler,
                text: "为了周杰伦演唱会顺便规划了上海两日游：武康路—外滩—迪士尼。票已到手，攻略已做好，坐等出发。",
                reposts: 34, comments: 98, likes: 1_500,
                pics: ["weilan-sh1", "weilan-sh2"]),
        ].map(post)
    }

    /// 用户段四行（一个认证 + 一个「已关注」角标）。
    static func searchUsers() -> [WeiboUser] {
        [jayFans, concertDesk, maimai, tinbox]
    }

    /// 未搜索态的「搜索历史」三词。
    static let searchHistory = ["周杰伦", "科技", "热搜"]

    /// 输入建议（截图非必查，顺手让建议层也有内容）。
    static func suggestions(for query: String) -> [String] {
        ["\(query)演唱会", "\(query)新歌", "\(query)超话"]
    }

    // MARK: - 屏 11 关注/粉丝列表

    /// 八人：大多数已关注（显「已关注」角标），两个没回关。
    static func relationUsers() -> [WeiboUser] {
        [
            followed(techXin),
            followed(oldHuang),
            followed(cityWatcher),
            followed(mayKitchen),
            followed(radioFM),
            corgi,            // 未回关
            followed(traveler),
            tinbox,           // 未回关
        ]
    }

    // MARK: - 屏 12 转发链

    /// 原微博 JSON（转发条里 retweeted_status 套的就是它）。
    private static var repostOriginalJSON: JSONValue {
        postJSON(
            "5170000001", "PxRepost", 21_600,
            user: radioFM,
            text: "今晚的电台特别安静，只放歌，不说话。歌单在这，需要的人自取。晚安。[月亮]",
            reposts: 86, comments: 42, likes: 950)
    }

    /// 屏 12 顶部「原微博」紧凑卡。
    static func repostOriginal() -> WeiboPost {
        post(repostOriginalJSON)
    }

    /// 八条转发：昵称 + 转发言（含默认「转发微博」）。
    static func reposts() -> [WeiboPost] {
        let inner = repostOriginalJSON
        let rows: [(WeiboUser, String, TimeInterval)] = [
            (techXin, "转发微博", 300),
            (photographer, "睡前来回听这一期，氛围拉满", 1_800),
            (mayKitchen, "转发微博", 3_600),
            (cityWatcher, "第三首找了好久，谢谢电台", 5_400),
            (oldHuang, "转发微博", 7_200),
            (corgi, "被治愈了，今晚必听", 9_000),
            (traveler, "转发微博", 12_600),
            (maimai, "歌单第二首循环了三遍", 14_400),
        ]
        return rows.enumerated().map { index, row in
            post(postJSON(
                "51710000\(index + 1)", "PxRp\(index + 1)", row.2,
                user: row.0, text: row.1,
                reposts: index % 3, comments: (index * 2) % 7, likes: 5 + index * 7,
                retweeted: inner))
        }
    }

    // MARK: - 屏 2 评论区（写侧 §17.3/17.4 复核）

    /// 复核详情页用的微博 id——DetailStore 假数据只认「走 fixtures」不看 id，
    /// 这个 id 是给 WEILAN_SCREEN=detail 深链定位的。
    static let commentPostID = "5170000099"

    /// 屏 2 复核帖：计数三项都有、带一张图，评论区走 comments()。
    /// 正文混了链接命中复核料：裸 @（pattern 染色跳主页）、锚点 @ 与
    /// 「查看图片」（t.cn 短链形态，v1.8c 验展开后分类）、裸 t.cn 短链
    /// （只染色不挂链）、纯文本 #话题#（v1.8c 起跳应用内搜索）。
    static func commentPost() -> WeiboPost {
        post(postJSON(
            commentPostID, "PxDetail", 5_400,
            user: photographer,
            text: "傍晚在胡同口蹲到的光，转角的猫很配合。这条下面评论区是假数据，可以试回复和点赞。@阿may的小厨房 上次说要的机位图来了 <a href=\"/n/科技小辛\">@科技小辛</a> 也来看看 <a href=\"https://t.cn/A6imgtest\">查看图片</a> 或 <a href=\"https://wx1.sinaimg.cn/large/006XxXxXx.jpg\">原图</a> #胡同摄影# https://t.cn/A6test #扫街日记#",
            source: "微博相机",
            reposts: 45, comments: 128, likes: 2_100,
            pics: ["weilan-street1", "weilan-street2", "weilan-street3"]))
    }

    /// 评论 JSON（WeiboComment 只能走 init?(json:)）。
    /// `pic` 传一个 URL 即同时铺 `url` 与 `large.url`（复核用不分档）。
    private static func commentJSON(
        _ id: String, _ secondsAgo: TimeInterval,
        user: WeiboUser, text: String,
        likes: Int = 0, liked: Bool = false,
        replyTotal: Int = 0, replies: [JSONValue] = [], pic: String? = nil
    ) -> JSONValue {
        var o: [String: JSONValue] = [
            "idstr": .string(id),
            "created_at": .string(ago(secondsAgo)),
            "text": .string(text),
            "user": userJSON(user),
            "like_count": .int(likes),
            "liked": .bool(liked),
            "total_number": .int(replyTotal),
        ]
        if !replies.isEmpty {
            o["comments"] = .array(replies)
        }
        if let pic {
            o["pic"] = .object([
                "url": .string(pic),
                "large": .object(["url": .string(pic)]),
            ])
        }
        return .object(o)
    }

    /// 5 条顶层评论：一条带 3 条楼中楼、一条 12 赞未赞、一条已赞；末条是
    /// 链接命中复核专用——锚点三种形状（/n/ 提及、t.cn 短链跳转「查看图片」、
    /// t.cn 短链）+ pic 附图同出，验证 link 点击 vs 回复态手势的优先级。
    /// 表情码 [允悲]/[doge] 撒在评论里（v1.8c 表情行内图复核）。
    static func comments() -> [WeiboComment] {
        let fixture = [
            commentJSON(
                "5180001001", 600, user: techXin,
                text: "构图太稳了，猫往转角一蹲整个画面就活了[憧憬]",
                likes: 3, replyTotal: 3, replies: [
                    commentJSON("5180002001", 540, user: photographer,
                                text: "哈哈谢谢，它其实趴了半小时不动[允悲]", likes: 1),
                    commentJSON("5180002002", 480, user: cityWatcher,
                                text: "猫：我是专业模特", likes: 0),
                    commentJSON("5180002003", 300, user: mayKitchen,
                                text: "蹲一个机位，周末也去拍", likes: 0),
                ]),
            commentJSON(
                "5180001002", 1_800, user: cityWatcher,
                text: "胡同口这盏路灯我熟，傍晚六点半的光最好。",
                likes: 12, liked: false),
            commentJSON(
                "5180001003", 3_600, user: oldHuang,
                text: "这组要是出胶片就更有味道了，用的什么机子？",
                likes: 5, liked: true),
            commentJSON(
                "5180001004", 7_200, user: maimai,
                text: "看到第三张直接设成壁纸了，太干净了这个画面。",
                likes: 0),
            // 链接命中复核：锚点 @ 链 / t.cn 短链跳转「查看图片」（v1.8c 验
            // 展开后分类）/ t.cn 短链都应可点，点文本空白处仍进回复态；
            // 附图验 pic 缩略→单图查看器。[doge] 验表情行内图。
            commentJSON(
                "5180001005", 10_800, user: traveler,
                text: "@阿may的小厨房 这张的光比和 <a href=\"/n/科技小辛\">@科技小辛</a> 上周那组好像！原图在这里 <a href=\"https://t.cn/A6imgtest\">查看图片</a>，机位攻略整理在 <a href=\"https://t.cn/A6test\">https://t.cn/A6test</a>，周末打算再去蹲一次[doge]。",
                likes: 2,
                pic: "https://picsum.photos/seed/weilan-cmtimg/480/320"),
        ]
        return fixture.compactMap { WeiboComment(json: $0) }
    }

    /// 写侧复核：发出去的评论/回复用这条假装是新来的（作者=内测账号）。
    /// 每次 id 唯一——楼中楼就地插入靠 id 匹配去重。
    static func sentComment(text: String) -> WeiboComment? {
        WeiboComment(json: commentJSON(
            "5199\(UUID().uuidString.prefix(8))", 0,
            user: user(for: ownUID), text: text))
    }

    // MARK: - 屏 14-16 消息中心 / 私信（spec §18）

    /// WEILAN_SCREEN=chat 直开的单聊对象（阿may的小厨房）。
    static let chatPeerUID = "3298761205"

    /// 系统通知的落款（通知段 user 槽位）。
    private static let weiboAdmin = u(
        "2139076695", "微博小秘书", "weilan-admin",
        verified: true, verifiedReason: "微博官方账号",
        followers: 31_600_000, friends: 1, statuses: 9_999)

    /// 未读角标（§18.1）：总和 107 >99，tray 角标正好复核 `99+` 规则。
    /// 缓存在 `_unreadCounts` 当「假服务端」态：`clearUnread`/`clearDM`
    /// 的清零同步进来，`refreshCounts` 重拉不还原——「进段清零 → 导航
    /// 角标同步减」可复核。
    @MainActor private static var _unreadCounts: UnreadCounts?
    @MainActor static func unreadCounts() -> UnreadCounts {
        if let cached = _unreadCounts { return cached }
        var counts = UnreadCounts()
        counts.comment = 2
        counts.mentionPost = 1
        counts.mentionComment = 1
        counts.like = 97
        counts.notice = 3
        counts.dm = 3
        _unreadCounts = counts
        return counts
    }

    /// 屏 14 进段清零的假服务端回写（`NotificationStore.markRead` 调）。
    @MainActor static func clearUnread(_ segment: NotificationStore.Segment) {
        var counts = unreadCounts()
        switch segment {
        case .comment: counts.comment = 0
        case .mention:
            counts.mentionPost = 0
            counts.mentionComment = 0
        case .like: counts.like = 0
        case .notice: counts.notice = 0
        }
        _unreadCounts = counts
    }

    /// 私信入口清零的假服务端回写（`NotificationStore.markDMRead` 调）。
    @MainActor static func clearDM() {
        var counts = unreadCounts()
        counts.dm = 0
        _unreadCounts = counts
    }

    /// 评论/赞/提到 跳详情用的落点微博（作者=内测账号）。
    private static let notifTargetJSON = postJSON(
        "5175000001", "PxNotif", 3_600, user: user(for: ownUID),
        text: "傍晚在胡同口蹲到的光，转角的猫很配合。#扫街日记#",
        source: "微博相机",
        reposts: 45, comments: 128, likes: 2_100,
        pics: ["weilan-street1", "weilan-street2", "weilan-street3"])

    /// 通知条目 JSON（`status`/`comment`/`reply_comment` 照桌面 /ajax/* 口径）。
    private static func notifJSON(
        _ id: String, _ secondsAgo: TimeInterval, user: WeiboUser,
        text: String? = nil, title: String? = nil,
        status: JSONValue? = nil, comment: JSONValue? = nil,
        reply: JSONValue? = nil
    ) -> JSONValue {
        var o: [String: JSONValue] = [
            "idstr": .string(id),
            "created_at": .string(ago(secondsAgo)),
            "user": userJSON(user),
        ]
        if let text { o["text"] = .string(text) }
        if let title { o["title"] = .string(title) }
        if let status { o["status"] = status }
        if let comment { o["comment"] = comment }
        if let reply { o["reply_comment"] = reply }
        return .object(o)
    }

    /// 赞段「赞了你的评论」：comment 里要嵌落点 status（模型取 comment.status）。
    private static func commentWithStatusJSON(
        _ id: String, _ secondsAgo: TimeInterval, user: WeiboUser,
        text: String, status: JSONValue
    ) -> JSONValue {
        var o = commentJSON(id, secondsAgo, user: user, text: text).object ?? [:]
        o["status"] = status
        return .object(o)
    }

    /// 屏 14 四段假数据；mention 段是 mentionPost + mentionComment 两条流
    /// 合并（store 按 kind 调本函数，与真接口一一对应）。
    static func notifications(for kind: NotificationKind) -> [WeiboNotification] {
        let target = notifTargetJSON
        let rows: [JSONValue]
        switch kind {
        case .comment:
            rows = [
                notifJSON("5175010001", 600, user: techXin,
                          text: "构图太稳了，猫往转角一蹲整个画面就活了[憧憬]",
                          status: target),
                notifJSON("5175010002", 3_600, user: cityWatcher,
                          text: "说得对，这盏路灯傍晚六点半的光最好。",
                          status: target,
                          reply: commentJSON("5175019001", 7_200,
                                             user: user(for: ownUID),
                                             text: "胡同口这盏路灯我熟")),
                notifJSON("5175010003", 18_000, user: maimai,
                          text: "求机位！周末也想蹲一只",
                          status: target),
                notifJSON("5175010004", 86_400, user: oldHuang,
                          text: "这组要是出胶片就更有味道了，用的什么机子？",
                          status: target),
            ]
        case .mentionPost:
            rows = [
                notifJSON("5175020001", 1_200, user: oldHuang,
                          text: "@微澜内测账号 你们测的荧光棒场控方案就是他家的，现场效果确实震撼 https://t.cn/A6Ctl",
                          status: target),
                notifJSON("5175020002", 50_400, user: jayFans,
                          text: "@微澜内测账号 上海站加场开票提醒已开，转需。#周杰伦演唱会#",
                          status: target),
            ]
        case .mentionComment:
            rows = [
                notifJSON("5175030001", 900, user: corgi,
                          text: "@微澜内测账号 蹲到票了说一声！",
                          status: target),
                notifJSON("5175030002", 28_800, user: tinbox,
                          text: "@微澜内测账号 这首我单曲循环一晚上了",
                          status: target),
            ]
        case .like:
            rows = [
                notifJSON("5175040001", 300, user: mayKitchen,
                          comment: commentWithStatusJSON(
                            "5175049001", 1_800, user: user(for: ownUID),
                            text: "葱油面加溏心蛋是灵魂", status: target)),
                notifJSON("5175040002", 2_400, user: traveler, status: target),
                notifJSON("5175040003", 40_000, user: radioFM, status: target),
            ]
        case .notice:
            rows = [
                notifJSON("5175050001", 1_800, user: weiboAdmin,
                          text: "你关注的「演唱会资讯台」即将开播：12 月演出排期盘点",
                          title: "直播提醒", status: target),
                notifJSON("5175050002", 60_000, user: weiboAdmin,
                          text: "你的账号 11-23 在上海完成一次新设备登录，如非本人操作请尽快修改密码。",
                          title: "安全提醒"),
                notifJSON("5175050003", 130_000, user: weiboAdmin,
                          text: "#超话社区# 你主持的「扫街日记」超话本周阅读量破百万，去看看",
                          title: "超话社区"),
            ]
        }
        return rows.compactMap { WeiboNotification(json: $0, kind: kind) }
    }

    // MARK: - 屏 15 会话列表（spec §18.2）

    /// 群聊 gid（藏会话 `scheme` 里，与真接口口径一致）。
    static let groupChatGID = "4466558899"

    /// 群聊的「头像用户」：msglist 群聊条目常内嵌群主，复核直接摆群名。
    private static let groupChatUser = u(
        groupChatGID, "嘉年华上海站换票群", "weilan-groupchat",
        followers: 0, friends: 0, statuses: 0)

    private static func convJSON(
        _ id: String, _ secondsAgo: TimeInterval, user: WeiboUser,
        text: String, unread: Int = 0, scheme: String? = nil
    ) -> JSONValue {
        var o: [String: JSONValue] = [
            "idstr": .string(id),
            "id": .string(id),
            "created_at": .string(ago(secondsAgo)),
            "text": .string(text),
            "unread": .int(unread),
            "user": userJSON(user),
        ]
        if let scheme { o["scheme"] = .string(scheme) }
        return .object(o)
    }

    /// 3 单聊 + 1 群聊：未读两条（阿may 2 条、群聊 1 条）对上 dm=3 角标。
    static func conversations() -> [DMConversation] {
        [
            convJSON(mayKitchen.id, 900, user: mayKitchen,
                     text: "那就这么说定了，周六下午两点器材城门口见！", unread: 2),
            convJSON(groupChatGID, 3_600, user: groupChatUser,
                     text: "[图片]", unread: 1,
                     scheme: "sinaweibo://messagelist?gid=\(groupChatGID)"),
            convJSON(techXin.id, 50_400, user: techXin,
                     text: "评测样机下周还我，拍完记得格式化"),
            convJSON(radioFM.id, 200_000, user: radioFM,
                     text: "点歌收到了，今晚就安排"),
        ].compactMap(DMConversation.init(json:))
    }

    // MARK: - 屏 16 聊天页（spec §18.3）

    /// DMMessage JSON：`sender_id`/`recipient_id` 定气泡左右，`dm_type=9`
    /// 居中灰条，`media_type=1` 图消息（一期降级链接行）。
    private static func dmJSON(
        _ id: String, _ secondsAgo: TimeInterval,
        sender: String? = nil, recipient: String? = nil,
        text: String, dmType: Int = 0, mediaType: Int = 0,
        imageURL: String? = nil
    ) -> JSONValue {
        var o: [String: JSONValue] = [
            "idstr": .string(id),
            "created_at": .string(ago(secondsAgo)),
            "text": .string(text),
            "media_type": .int(mediaType),
            "dm_type": .int(dmType),
        ]
        if let sender { o["sender_id"] = .string(sender) }
        if let recipient { o["recipient_id"] = .string(recipient) }
        if let imageURL {
            o["attachment"] = .object([
                "original_image": .object(["url": .string(imageURL)]),
            ])
        }
        return .object(o)
    }

    /// 聊天页首屏（api 口径最新在前，store apply 时反转）。11 条覆盖：
    /// 左右气泡 / 对方连续段首泡带头像 / >5min 居中 `HH:mm` 分隔 /
    /// dm_type=9 灰条 / 图消息降级链接行。
    static func chatPage(uid: String? = nil, gid: String? = nil) -> WeiboApi.DMChatPage {
        if gid != nil { return groupChatPage() }
        let peer = user(for: uid ?? chatPeerUID)
        let me = ownUID, you = peer.id
        let msgs = [
            dmJSON("5188001011", 120, sender: me, recipient: you,
                   text: "到时候我先到，占个好位置等你"),
            dmJSON("5188001010", 240, sender: you, recipient: me,
                   text: "好，我两点到"),
            dmJSON("5188001009", 1_200, sender: me, recipient: you,
                   text: "行，我把机身带过去你先玩玩"),
            // ↑ 与下一条隔 >5min → 居中 HH:mm 分隔行
            dmJSON("5188001008", 86_300, sender: me, recipient: you,
                   text: "就是这台！成色看着不错"),
            dmJSON("5188001007", 86_400, sender: you, recipient: me,
                   text: "", mediaType: 1,
                   imageURL: "https://picsum.photos/seed/weilan-dm-pic1/800/600"),
            dmJSON("5188001006", 86_460, sender: me, recipient: you,
                   text: "留！预算两千内"),
            // ↑ 对方连续两条：只有第一条挂 28 头像
            dmJSON("5188001005", 86_520, sender: you, recipient: me,
                   text: "新到一批胶片机，帮你留一台？"),
            dmJSON("5188001004", 86_580, sender: you, recipient: me,
                   text: "有的，想去器材城看看"),
            dmJSON("5188001003", 86_640, sender: me, recipient: you,
                   text: "may 姐，周六有空吗"),
            // dm_type=9：居中灰条，不画气泡
            dmJSON("5188001001", 86_700,
                   text: "为保护隐私，请勿轻信陌生人发的链接和二维码。",
                   dmType: 9),
        ].compactMap(DMMessage.init(json:))
        return WeiboApi.DMChatPage(
            messages: msgs,
            users: [you: peer, me: user(for: ownUID)],
            lastReadMID: nil, title: nil, total: msgs.count)
    }

    /// 「加载更早」翻页（四天前的闲聊）。fixtures 翻一次就到底。
    /// 群聊回群聊自己的旧消息（uid/gid 分口径，否则单聊假数据会
    /// 串进群聊顶部）。
    static func earlierChatPage(uid: String? = nil, gid: String? = nil) -> WeiboApi.DMChatPage {
        if gid != nil { return earlierGroupChatPage() }
        let peer = user(for: uid ?? chatPeerUID)
        let me = ownUID, you = peer.id
        let msgs = [
            dmJSON("5188000004", 349_200, sender: you, recipient: me,
                   text: "配方发你，黄油记得提前软化"),
            dmJSON("5188000003", 349_260, sender: you, recipient: me,
                   text: "回头再烤一盘给你"),
            dmJSON("5188000002", 349_500, sender: me, recipient: you,
                   text: "上次你烤的曲奇太好吃了"),
            dmJSON("5188000001", 432_000, sender: you, recipient: me,
                   text: "周末烤了一盘曲奇，卖相还行"),
        ].compactMap(DMMessage.init(json:))
        return WeiboApi.DMChatPage(
            messages: msgs, users: [you: peer],
            lastReadMID: nil, title: nil, total: msgs.count)
    }

    /// 群聊更早页：两条旧消息，users 表照群聊口径。
    private static func earlierGroupChatPage() -> WeiboApi.DMChatPage {
        let msgs = [
            dmJSON("5189000002", 349_200, sender: tinbox.id,
                   recipient: groupChatGID,
                   text: "先说好，黄牛价一律不走"),
            dmJSON("5189000001", 349_300, sender: maimai.id,
                   recipient: groupChatGID,
                   text: "换票的群公告看一下，先登记"),
        ].compactMap(DMMessage.init(json:))
        return WeiboApi.DMChatPage(
            messages: msgs,
            users: [maimai.id: maimai, tinbox.id: tinbox],
            lastReadMID: nil, title: "嘉年华上海站换票群", total: msgs.count)
    }

    /// 群聊页（gid != nil）：多 sender、data.title 群名。
    private static func groupChatPage() -> WeiboApi.DMChatPage {
        let me = ownUID
        var users: [String: WeiboUser] = [:]
        for member in [maimai, tinbox, corgi] { users[member.id] = member }
        let msgs = [
            dmJSON("5189001006", 300, sender: maimai.id, recipient: groupChatGID,
                   text: "就这么定了，12.6 见！"),
            dmJSON("5189001005", 900, sender: me, recipient: groupChatGID,
                   text: "我抢看台三层的，到时候对一下区"),
            dmJSON("5189001004", 7_200, sender: tinbox.id, recipient: groupChatGID,
                   text: "出一张 780 看台，原价转，走咸鱼"),
            dmJSON("5189001003", 7_260, sender: corgi.id, recipient: groupChatGID,
                   text: "内场还有吗，求两张连座"),
            dmJSON("5189001002", 86_400, sender: maimai.id, recipient: groupChatGID,
                   text: "换票贴：本条下回复，群主整理"),
            dmJSON("5189001001", 86_460,
                   text: "「阿may的小厨房」邀请你加入了群聊", dmType: 9),
        ].compactMap(DMMessage.init(json:))
        return WeiboApi.DMChatPage(
            messages: msgs, users: users,
            lastReadMID: nil, title: "嘉年华上海站换票群", total: msgs.count)
    }

    /// 发送复核：本地回执（fixtures 下 api.dmSend 不打网，拿它假装发出去）。
    /// `recipient` 单聊=对方 uid、群聊=gid。
    static func sentDM(text: String, recipient: String?) -> DMMessage? {
        DMMessage(json: dmJSON(
            "5199\(UUID().uuidString.prefix(8))", 0,
            sender: ownUID, recipient: recipient, text: text))
    }
}

// MARK: - 首页自定义频道假数据（同城 / 垂直分类 / 自定义话题）

extension DebugFixtures {

    static func channelPosts(for channel: HomeChannel) -> [WeiboPost] {
        switch channel.id {
        case HomeChannel.local.id:
            let liveShow = postJSON(
                "5182002001", "PxLocIn1", 4_200,
                user: concertDesk,
                text: "本周末同城 Livehouse 演出合集：三支独立乐队连演两晚，现场票余量不多，想听现场的别错过。#同城演出#",
                reposts: 214, comments: 96, likes: 1_840,
                pics: ["weilan-local-live1"])
            return [
                postJSON(
                    "5182001001", "PxLoc01", 420,
                    user: cityWatcher,
                    text: "下午四点的滨江市集太舒服了，江风配手冲咖啡，顺手在旧书摊淘到一本绝版建筑画册。周末不知道去哪逛的朋友可以直接冲。#同城生活# #周末去哪儿#",
                    source: "iPhone 客户端",
                    reposts: 68, comments: 142, likes: 1_920,
                    pics: ["weilan-local-market1", "weilan-local-market2"]),
                postJSON(
                    "5182001002", "PxLoc02", 1_680,
                    user: mayKitchen,
                    text: "老城区巷子里藏了二十年的现炒浇头面，大排酥脆、汤底清亮，饭点基本座无虚席。建议十一点半前到，不然要排二十分钟[馋嘴]#同城探店#",
                    source: "微博轻享版",
                    reposts: 154, comments: 289, likes: 4_310,
                    pics: ["weilan-local-food1", "weilan-local-food2", "weilan-local-food3"]),
                postJSON(
                    "5182001003", "PxLoc03", 3_900,
                    user: photographer,
                    text: "今晚日落后的蓝调时刻只有十五分钟，沿着河岸骑行五公里，桥洞下的光影比想象中还出片。#城市漫步#",
                    source: "微博相机",
                    reposts: 92, comments: 173, likes: 3_150,
                    pics: ["weilan-local-river1"]),
                postJSON(
                    "5182001004", "PxLoc04", 6_600,
                    user: maimai,
                    text: "家门口的场子终于排到周末了！有没有同城小伙伴周六晚一起拼单去听",
                    reposts: 19, comments: 47, likes: 320,
                    retweeted: liveShow),
                postJSON(
                    "5182001005", "PxLoc05", 10_200,
                    user: corgi,
                    text: "公园草坪今天全是毛孩子聚会，多多一口气认识了三只柴犬和两只边牧，回家路上直接睡成一滩[笑cry]#周末遛狗#",
                    reposts: 84, comments: 165, likes: 2_680,
                    pics: ["weilan-local-park1", "weilan-local-park2"]),
                postJSON(
                    "5182001006", "PxLoc06", 15_600,
                    user: radioFM,
                    text: "刚刚下了一场很轻的阵雨，晚高峰地铁口人潮涌动，但空气里全是湿润的桂花香。今晚回家的路，祝你一路绿灯。",
                    reposts: 312, comments: 528, likes: 6_490),
            ].map(post)

        case HomeChannel.tech.id, HomeChannel.digital.id:
            let idPrefix = channel.id == HomeChannel.digital.id ? "518211" : "518210"
            return [
                postJSON(
                    "\(idPrefix)1001", "PxTech01", 600,
                    user: techXin,
                    text: "实测完这轮新一代端侧模型推理速度，本地离线总结长文几乎零延迟。手机端 NPU 功耗墙今年真的被推高了一截。#科技前沿# #\(channel.title)#",
                    reposts: 412, comments: 628, likes: 8_940,
                    pics: ["weilan-tech-1", "weilan-tech-2"]),
                postJSON(
                    "\(idPrefix)1002", "PxTech02", 2_700,
                    user: oldHuang,
                    text: "拆解完三款主力影像旗舰的散热堆料，同样跑半小时 4K60 录制，机身温差能拉开 3.5℃。完整图表整理好了，买前建议先看。#数码评测#",
                    reposts: 289, comments: 514, likes: 6_120,
                    pics: ["weilan-tech-3"]),
                postJSON(
                    "\(idPrefix)1003", "PxTech03", 7_200,
                    user: cityWatcher,
                    text: "最近换回轻薄直屏机用了一周，单手打字和放进外套口袋的幸福感，真的比参数表上的那点提升实在得多。",
                    reposts: 76, comments: 341, likes: 2_890),
            ].map(post)

        case HomeChannel.food.id:
            return [
                postJSON(
                    "5182201001", "PxFood01", 900,
                    user: mayKitchen,
                    text: "周末在家复刻砂锅啫啫煲：热锅爆香红葱头和蒜粒，鸡块下锅盖盖沿锅边淋一圈黄酒，开盖那一秒满屋都是焦香。#美食分享#",
                    reposts: 530, comments: 412, likes: 9_600,
                    pics: ["weilan-food-1", "weilan-food-2", "weilan-food-3"]),
                postJSON(
                    "5182201002", "PxFood02", 4_800,
                    user: traveler,
                    text: "为了这一碗现拉牛肉面专门绕路坐了三站地铁，牛骨清汤配手切蒜苗，冬天早上来一碗直接满血复活。",
                    reposts: 118, comments: 205, likes: 3_420,
                    pics: ["weilan-food-4"]),
            ].map(post)

        case HomeChannel.photography.id, HomeChannel.travel.id:
            let idPrefix = channel.id == HomeChannel.travel.id ? "518231" : "518230"
            return [
                postJSON(
                    "\(idPrefix)1001", "PxTrav01", 1_200,
                    user: photographer,
                    text: "清晨六点半的古镇石板路还没开灯笼，薄雾刚好漫过屋檐。带一支 35mm 定焦轻装出门，比背全套镜头更容易拍到松弛的画面。#\(channel.title)#",
                    reposts: 245, comments: 318, likes: 7_210,
                    pics: ["weilan-trav-1", "weilan-trav-2"]),
                postJSON(
                    "\(idPrefix)1002", "PxTrav02", 5_400,
                    user: traveler,
                    text: "整理了一份三天两晚错峰海岛路线：避开网红打卡点，沿着环岛公路慢慢骑车看灯塔和渔船，人均预算不到两千。",
                    reposts: 612, comments: 489, likes: 11_400,
                    pics: ["weilan-trav-3"]),
            ].map(post)

        default:
            let topic = channel.effectiveQuery
            let rawHash = channel.id.unicodeScalars.reduce(UInt64(17)) { ($0 &* 31) &+ UInt64($1.value) }
            let hashSuffix = Int(rawHash % 899_999) + 100_000
            let prefix = "5183\(hashSuffix)"
            return [
                postJSON(
                    "\(prefix)01", "PxCh01", 720,
                    user: cityWatcher,
                    text: "今天刷到不少关于 #\(topic)# 的优质长文，把几个最有启发的观点摘出来留个档，欢迎评论区一起聊聊你们的看法。",
                    reposts: 94, comments: 186, likes: 2_340,
                    pics: ["weilan-ch-\(hashSuffix)-1", "weilan-ch-\(hashSuffix)-2"]),
                postJSON(
                    "\(prefix)02", "PxCh02", 3_100,
                    user: techXin,
                    text: "蹲了一周 #\(topic)# 相关动态，这个方向的最新进展比预期快不少，晚点整理一份图文清单发出来。",
                    reposts: 162, comments: 274, likes: 4_180),
                postJSON(
                    "\(prefix)03", "PxCh03", 8_400,
                    user: photographer,
                    text: "随手拍的一组和 #\(topic)# 很搭的氛围图，光线刚好落在窗台边，分享给今晚同样在线的朋友。",
                    reposts: 53, comments: 91, likes: 1_560,
                    pics: ["weilan-ch-\(hashSuffix)-3"]),
            ].map(post)
        }
    }
}
#endif
