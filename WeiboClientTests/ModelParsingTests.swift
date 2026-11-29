import Foundation
import Testing
@testable import WeiboClient

/// Fixture-based parser tests over the mblog/card_group shapes documented
/// in docs/api-notes.md. Fixtures are intentionally small but keep the real
/// field names — snake_case, `ok` envelope, `card_group`, `cardlistInfo`.
struct ModelParsingTests {

    // MARK: - Fixtures

    /// One standard card (card_type 9) with a retweeted mblog inside,
    /// a video card, a nested card_group and a non-post banner card.
    private static let feedJSON = """
    {
        "ok": 1,
        "data": {
            "cardlistInfo": { "since_id": "0", "total": 999 },
            "cards": [
                {
                    "card_type": 9,
                    "mblog": {
                        "id": "5120000000000001",
                        "bid": "QzAbCdEf",
                        "mid": "5120000000000001",
                        "created_at": "Tue Oct 15 15:02:18 +0800 2024",
                        "text": "今晚的月亮 <a href='https://m.weibo.cn/n/test'>@某人</a><br />真圆啊",
                        "source": "<a href=\\"https://app.weibo.cn\\">微博网页版</a>",
                        "reposts_count": 12,
                        "comments_count": "34",
                        "attitudes_count": 56,
                        "pics": [
                            { "url": "https://wx1.sinaimg.cn/orj360/a.jpg",
                              "large": { "url": "https://wx1.sinaimg.cn/large/a.jpg" } },
                            { "url": "https://wx1.sinaimg.cn/orj360/b.jpg",
                              "large": { "url": "https://wx1.sinaimg.cn/large/b.jpg" } }
                        ],
                        "user": {
                            "id": 1234567890,
                            "screen_name": "测试用户",
                            "avatar_hd": "https://tvax1.sinaimg.cn/avatar.jpg",
                            "verified": true,
                            "followers_count": "1.2万",
                            "description": "测试简介"
                        },
                        "retweeted_status": {
                            "id": 5120000000000002,
                            "bid": "QzInner",
                            "created_at": "Tue Oct 15 14:00:00 +0800 2024",
                            "text": "原微博文字 <img src=\\"x\\" alt=\\"[doge]\\" /> &amp; 引用",
                            "reposts_count": 100,
                            "comments_count": 200,
                            "attitudes_count": 300,
                            "user": { "id": "987654321", "screen_name": "原作者" }
                        }
                    }
                },
                {
                    "card_type": 9,
                    "mblog": {
                        "id": 5120000000000003,
                        "created_at": "Tue Oct 15 12:00:00 +0800 2024",
                        "text": "视频微博",
                        "user": { "id": "111", "screen_name": "视频主" },
                        "page_info": {
                            "type": "video",
                            "page_pic": { "url": "https://wx1.sinaimg.cn/orj360/v.jpg" },
                            "media_info": {
                                "mp4_hd_url": "https://f.video.weibocdn.com/hd.mp4",
                                "stream_url": "https://f.video.weibocdn.com/sd.mp4"
                            }
                        }
                    }
                },
                {
                    "card_type": 11,
                    "card_group": [
                        { "card_type": 42, "desc": "广告卡片" },
                        {
                            "card_type": 9,
                            "mblog": {
                                "id": "5120000000000004",
                                "created_at": "Tue Oct 15 10:00:00 +0800 2024",
                                "text": "嵌套在 card_group 里的微博",
                                "isLongText": true,
                                "user": { "id": "222", "screen_name": "长文作者" }
                            }
                        }
                    ]
                },
                {
                    "card_type": 58,
                    "scheme": "https://m.weibo.cn/search?q=foo",
                    "desc": "热搜横幅卡片"
                }
            ],
            "next_cursor": "4399000000000000"
        }
    }
    """.data(using: .utf8)!

    /// The array-shaped response some feed endpoints return directly.
    private static let arrayFeedJSON = """
    [
        {
            "itemtype": "mblog",
            "mblog": {
                "id": "7770000000000001",
                "created_at": "Tue Oct 15 09:00:00 +0800 2024",
                "text": "数组形态的微博",
                "user": { "id": "333", "screen_name": "数组用户" }
            }
        }
    ]
    """.data(using: .utf8)!

    // MARK: - Helpers

    private static func decode(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Inline JSON literal convenience.
    private static func decode(_ string: String) throws -> JSONValue {
        try decode(Data(string.utf8))
    }

    private static func payload(_ root: JSONValue) -> JSONValue {
        root["data"] ?? root
    }

    // MARK: - Tests

    /// mblog extraction: real posts collected from cards + nested card_group,
    /// banner cards skipped, retweeted_status not double-counted.
    @Test
    func mblogCollectionFromCardTree() throws {
        let data = try Self.payload(Self.decode(Self.feedJSON))
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:))
        #expect(posts.map(\.id) == [
            "5120000000000001",
            "5120000000000003",
            "5120000000000004",
        ])
    }

    /// Retweet nesting, user parsing, counts-as-string, 万-suffix followers.
    @Test
    func postAndRetweetParsing() throws {
        let data = try Self.payload(Self.decode(Self.feedJSON))
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:))
        let post = try #require(posts.first { $0.id == "5120000000000001" })

        #expect(post.bid == "QzAbCdEf")
        #expect(post.user?.screenName == "测试用户")
        #expect(post.user?.id == "1234567890") // int id → string
        #expect(post.user?.verified == true)
        #expect(post.user?.followersCount == 12_000) // "1.2万"
        #expect(post.commentsCount == 34)            // "34" string → int
        #expect(post.pics.count == 2)
        #expect(post.pics[0].large == "https://wx1.sinaimg.cn/large/a.jpg")

        let rt = try #require(post.retweetedPost)
        #expect(rt.id == "5120000000000002")
        #expect(rt.user?.screenName == "原作者")
        #expect(rt.retweetedPost == nil)

        // created_at: 2024-10-15 15:02:18 +0800
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        comps.year = 2024; comps.month = 10; comps.day = 15
        comps.hour = 15; comps.minute = 2; comps.second = 18
        #expect(post.createdAt == comps.date)
    }

    /// HTML → plain text: tags stripped, link text kept, <br> → newline,
    /// img alt kept as [emoji], entities decoded.
    @Test
    func plainTextStripping() throws {
        let data = try Self.payload(Self.decode(Self.feedJSON))
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:))
        let post = try #require(posts.first { $0.id == "5120000000000001" })

        #expect(post.plainText == "今晚的月亮 @某人\n真圆啊")

        let rt = try #require(post.retweetedPost)
        #expect(rt.plainText == "原微博文字 [doge] & 引用")
        #expect(post.source == "微博网页版")
    }

    /// next_cursor depth search; "0"/empty cursor means end-of-feed.
    @Test
    func nextCursorExtraction() throws {
        let data = try Self.payload(Self.decode(Self.feedJSON))
        #expect(data.firstNextCursor() == "4399000000000000")

        let ended = try Self.decode("""
        {"ok":1,"data":{"next_cursor":"0","cards":[]}}
        """)
        #expect(ended["data"]?.firstNextCursor() == nil)

        let empty = try Self.decode("""
        {"ok":1,"data":{"next_cursor":"","cards":[]}}
        """)
        #expect(empty["data"]?.firstNextCursor() == nil)
    }

    /// Alternate shape: feed arriving as a bare array of itemtype cards.
    @Test
    func arrayShapedFeed() throws {
        let data = try Self.decode(Self.arrayFeedJSON)
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:))
        #expect(posts.count == 1)
        #expect(posts.first?.user?.screenName == "数组用户")
        #expect(data.firstNextCursor() == nil)
    }

    /// Video post: media_info stream + page_pic poster from page_info.
    @Test
    func videoMediaParsing() throws {
        let data = try Self.payload(Self.decode(Self.feedJSON))
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:))
        let post = try #require(posts.first { $0.id == "5120000000000003" })

        #expect(post.videoURL == "https://f.video.weibocdn.com/hd.mp4")
        #expect(post.videoPoster == "https://wx1.sinaimg.cn/orj360/v.jpg")
    }

    /// Missing user / sparse fields still parse (deleted accounts, ad posts).
    @Test
    func defensiveParsing() throws {
        let post = try #require(WeiboPost(json: Self.decode("""
        {"id": 42}
        """)))
        #expect(post.id == "42")
        #expect(post.user == nil)
        #expect(post.plainText == "")
        #expect(post.createdAt == nil)
        #expect(post.pics.isEmpty)

        let noID = try Self.decode("""
        {"text":"no id"}
        """)
        #expect(WeiboPost(json: noID) == nil)
        #expect(WeiboPost(json: .string("junk")) == nil)
        #expect(WeiboPost(json: nil) == nil)
    }

    /// `/feed/friends` returns `statuses` directly (no `mblog` wrapper),
    /// along with `next_cursor_str` / `next_cursor`. Retweets stay nested.
    @Test
    func friendsTimelineStatusesParsing() throws {
        let root = try Self.decode("""
        {
            "ok": 1,
            "data": {
                "total_number": 203,
                "next_cursor": 5368785277029246,
                "next_cursor_str": "5368785277029246",
                "ad": [],
                "advertises": [],
                "statuses": [
                    {
                        "idstr": "5369216655951667",
                        "mid": "5369216655951667",
                        "created_at": "Thu Nov 26 18:10:00 +0800 2026",
                        "text": "关注流第一条",
                        "user": { "idstr": "6124359987", "screen_name": "关注博主" },
                        "pics": {
                            "10": { "url": "https://wx1.sinaimg.cn/orj360/p10.jpg",
                                    "large": { "url": "https://wx1.sinaimg.cn/large/p10.jpg" } },
                            "2": { "url": "https://wx1.sinaimg.cn/orj360/p2.jpg",
                                   "large": { "url": "https://wx1.sinaimg.cn/large/p2.jpg" } },
                            "0": { "url": "https://wx1.sinaimg.cn/orj360/p0.jpg",
                                   "large": { "url": "https://wx1.sinaimg.cn/large/p0.jpg" } }
                        },
                        "retweeted_status": {
                            "idstr": "5369210000000001",
                            "text": "被转发原博",
                            "user": { "idstr": "999", "screen_name": "原博作者" }
                        }
                    },
                    {
                        "idstr": "5368785277029246",
                        "text": "关注流第二条（pic_infos 顺序）",
                        "pic_ids": ["pid_b", "pid_a"],
                        "pic_infos": {
                            "pid_a": {
                                "bmiddle": { "url": "https://wx1.sinaimg.cn/bmiddle/a.jpg" },
                                "largest": { "url": "https://wx1.sinaimg.cn/largest/a.jpg" }
                            },
                            "pid_b": {
                                "thumbnail": { "url": "https://wx1.sinaimg.cn/thumbnail/b.jpg" },
                                "original": { "url": "https://wx1.sinaimg.cn/original/b.jpg" }
                            }
                        },
                        "user": { "idstr": "10086", "screen_name": "第二位博主" }
                    }
                ]
            }
        }
        """)
        let data = Self.payload(root)
        let posts = data.mblogObjects.compactMap(WeiboPost.init(json:))
        #expect(posts.map(\.id) == ["5369216655951667", "5368785277029246"])
        #expect(posts[0].retweetedPost?.id == "5369210000000001")
        #expect(posts[0].pics.map(\.large) == [
            "https://wx1.sinaimg.cn/large/p0.jpg",
            "https://wx1.sinaimg.cn/large/p2.jpg",
            "https://wx1.sinaimg.cn/large/p10.jpg",
        ])
        #expect(posts[1].pics.map(\.small) == [
            "https://wx1.sinaimg.cn/thumbnail/b.jpg",
            "https://wx1.sinaimg.cn/mw690/a.jpg",
        ])
        #expect(posts[1].pics.map(\.large) == [
            "https://wx1.sinaimg.cn/original/b.jpg",
            "https://wx1.sinaimg.cn/largest/a.jpg",
        ])
        #expect(data.firstNextCursor() == "5368785277029246")
    }

    /// `/api/statuses/show` 变体的 pics 兜底：pics/pic_infos 整段缺席、只有
    /// pic_ids 编号数组时合成 sinaimg 直链（真机「列表有图、进详情丢图」
    /// 病灶帖 5368909521750337 的真实字段形状，2026-11-26 实测）。
    @Test
    func picIDsSynthesisFallback() throws {
        // 多图帖：pics 缺失、pic_ids 两枚、gif_ids 为空 → orj360/mw2000 双档 .jpg
        let multi = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "5368909521750337",
            "mid": "5368909521750337",
            "created_at": "Tue Nov 24 22:40:42 +0800 2026",
            "text": "广深高速扩建！！",
            "pic_ids": ["693810ffgy1ijdnujdcqgj20zk0np117", "693810ffgy1ijdnul66s1j20xc1i1qcv"],
            "pic_types": "0,0",
            "gif_ids": "",
            "pic_num": 2,
            "user": { "id": 1765282047, "screen_name": "深圳政杰" }
        }
        """)))
        #expect(multi.pics.count == 2)
        #expect(multi.pics[0].small == "https://wx1.sinaimg.cn/orj360/693810ffgy1ijdnujdcqgj20zk0np117.jpg")
        #expect(multi.pics[0].large == "https://wx1.sinaimg.cn/mw2000/693810ffgy1ijdnujdcqgj20zk0np117.jpg")
        #expect(multi.pics[1].small == "https://wx1.sinaimg.cn/orj360/693810ffgy1ijdnul66s1j20xc1i1qcv.jpg")

        // 单图帖：顶层 original_pic/bmiddle_pic 带真实后缀与 host（含 http→https 升级），
        // 直接抄用，不合成
        let single = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "4000000000000001",
            "text": "单图",
            "pic_ids": ["abc123pid"],
            "original_pic": "http://wx3.sinaimg.cn/large/abc123pid.png",
            "bmiddle_pic": "http://wx3.sinaimg.cn/bmiddle/abc123pid.png",
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(single.pics.count == 1)
        #expect(single.pics[0].large == "https://wx3.sinaimg.cn/large/abc123pid.png")
        #expect(single.pics[0].small == "https://wx3.sinaimg.cn/bmiddle/abc123pid.png")

        // gif：gif_ids 命中 → .gif 后缀
        let gif = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "4000000000000002",
            "text": "动图",
            "pic_ids": ["gifpid001"],
            "gif_ids": "gifpid001",
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(gif.pics.count == 1)
        #expect(gif.pics[0].large == "https://wx1.sinaimg.cn/mw2000/gifpid001.gif")
        #expect(gif.pics[0].small == "https://wx1.sinaimg.cn/orj360/gifpid001.gif")

        // 嵌套 retweeted_status 同样只有 pic_ids → 递归走同一条兜底
        let nested = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "4000000000000003",
            "text": "转发",
            "user": { "id": "1", "screen_name": "u" },
            "retweeted_status": {
                "id": "4000000000000004",
                "text": "原博",
                "pic_ids": ["nestpid01"],
                "user": { "id": "2", "screen_name": "原作者" }
            }
        }
        """)))
        #expect(nested.pics.isEmpty)
        let rt = try #require(nested.retweetedPost)
        #expect(rt.pics.count == 1)
        #expect(rt.pics[0].large == "https://wx1.sinaimg.cn/mw2000/nestpid01.jpg")

        // pics 数组在位时兜底不掺和（现代形态优先）
        let modern = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "4000000000000005",
            "text": "正常",
            "pic_ids": ["p1"],
            "pics": [{ "url": "https://wx2.sinaimg.cn/orj360/p1.jpg",
                       "large": { "url": "https://wx2.sinaimg.cn/mw2000/p1.jpg" } }],
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(modern.pics.count == 1)
        #expect(modern.pics[0].small == "https://wx2.sinaimg.cn/orj360/p1.jpg")

        // pic_ids 为空数组 / 无图帖：不产出任何媒体
        let empty = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "4000000000000006",
            "text": "纯文字",
            "pic_ids": [],
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(empty.pics.isEmpty)
    }

    /// v1.8f 信息流缩略升档（真机「信息流图糊、点开大图清晰」案，2026-11-27）：
    /// sinaimg 缩略档 bmiddle/orj360 → mw690 在解析时统一抬升；非 sinaimg、
    /// thumbnail、无 bmiddle 段的地址原样不动；大图档（large/mw2000/original）
    /// 不受影响。
    @Test
    func thumbTierUpgrade() throws {
        // pics 现代形态：url 档是 bmiddle → 升 mw690；large 不动
        let modern = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "5000000000000001",
            "text": "升档现代形",
            "pics": [{ "url": "https://wx1.sinaimg.cn/bmiddle/abc.jpg",
                       "large": { "url": "https://wx1.sinaimg.cn/mw2000/abc.jpg" } }],
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(modern.pics[0].small == "https://wx1.sinaimg.cn/mw690/abc.jpg")
        #expect(modern.pics[0].large == "https://wx1.sinaimg.cn/mw2000/abc.jpg")

        // pic_infos 形态：bmiddle → mw690（bmiddle 键仍按 name 取到、值里换档）
        let infos = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "5000000000000002",
            "text": "升档 infos 形",
            "pic_ids": ["pa"],
            "pic_infos": {
                "pa": {
                    "bmiddle": { "url": "https://wx2.sinaimg.cn/bmiddle/pa.jpg" },
                    "largest": { "url": "https://wx2.sinaimg.cn/largest/pa.jpg" }
                }
            },
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(infos.pics[0].small == "https://wx2.sinaimg.cn/mw690/pa.jpg")
        #expect(infos.pics[0].large == "https://wx2.sinaimg.cn/largest/pa.jpg")

        // pic_infos 直接带 mw690 键：原样吃到，不二次改写
        let native = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "5000000000000003",
            "text": "原生 mw690",
            "pic_ids": ["pb"],
            "pic_infos": {
                "pb": {
                    "mw690": { "url": "https://wx2.sinaimg.cn/mw690/pb.jpg" },
                    "original": { "url": "https://wx2.sinaimg.cn/original/pb.jpg" }
                }
            },
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(native.pics[0].small == "https://wx2.sinaimg.cn/mw690/pb.jpg")

        // thumbnail 档不升（降档目标档，升回去降档失效）；非 sinaimg 不动
        let misc = try #require(WeiboPost(json: Self.decode("""
        {
            "id": "5000000000000004",
            "text": "不升反例",
            "pics": [
                { "url": "https://wx1.sinaimg.cn/orj360/t1.jpg",
                  "large": { "url": "https://wx1.sinaimg.cn/large/t1.jpg" } },
                { "url": "https://othercdn.example.com/bmiddle/t2.jpg",
                  "large": { "url": "https://othercdn.example.com/large/t2.jpg" } }
            ],
            "user": { "id": "1", "screen_name": "u" }
        }
        """)))
        #expect(misc.pics[0].small == "https://wx1.sinaimg.cn/orj360/t1.jpg")
        #expect(misc.pics[1].small == "https://othercdn.example.com/bmiddle/t2.jpg")

        // 纯函数级：查询串/文件名不动、只换路径档
        #expect(WeiboPost.upgradeThumbTier("https://wx3.sinaimg.cn/bmiddle/x.webp?foo=1")
            == "https://wx3.sinaimg.cn/mw690/x.webp?foo=1")
        #expect(WeiboPost.upgradeThumbTier("https://wx3.sinaimg.cn/orj960/x.jpg")
            == "https://wx3.sinaimg.cn/orj960/x.jpg")
    }

    /// 省流量降档 v1.8f：mw690/bmiddle/large → orj360（不再降到 thumbnail——
    /// thumbnail 只有 150px 级，真机九宫格上花掉，与信息流图糊同一个病根）。
    @Test
    func dataSaverDowngradeTargetsOrj360() throws {
        func url(_ s: String) -> URL { URL(string: s)! }
        #expect(SinaimgDowngrade.thumbnailURL(for: url("https://wx1.sinaimg.cn/mw690/a.jpg"))
            == url("https://wx1.sinaimg.cn/orj360/a.jpg"))
        #expect(SinaimgDowngrade.thumbnailURL(for: url("https://wx2.sinaimg.cn/bmiddle/b.jpg"))
            == url("https://wx2.sinaimg.cn/orj360/b.jpg"))
        #expect(SinaimgDowngrade.thumbnailURL(for: url("https://wx3.sinaimg.cn/large/c.jpg"))
            == url("https://wx3.sinaimg.cn/orj360/c.jpg"))
        // 非 sinaimg / 已是低档（orj360/thumbnail）：原样不动
        #expect(SinaimgDowngrade.thumbnailURL(for: url("https://other.example.com/large/d.jpg"))
            == url("https://other.example.com/large/d.jpg"))
        #expect(SinaimgDowngrade.thumbnailURL(for: url("https://wx1.sinaimg.cn/orj360/e.jpg"))
            == url("https://wx1.sinaimg.cn/orj360/e.jpg"))
    }
}

/// v1.8 首页「推荐」流数据层单测：接口查询参数、解析与游标兜底、
/// HotFeedStore 刷新失败保游标 / 切换账号重置 / 详情回写与点赞回滚。
@Suite("HotFeed & Recommend Data Layer")
struct HotFeedDataLayerTests {

    private static func decode(_ raw: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
    }

    private static func makePost(
        id: String,
        liked: Bool = false,
        likes: Int = 10,
        reposts: Int = 2
    ) throws -> WeiboPost {
        let json = try decode("""
        {
            "idstr": "\(id)",
            "mid": "\(id)",
            "text": "推荐内容 \(id)",
            "liked": \(liked ? "true" : "false"),
            "attitudes_count": \(likes),
            "reposts_count": \(reposts),
            "user": { "idstr": "1001", "screen_name": "测试博主" }
        }
        """)
        return try #require(WeiboPost(json: json))
    }

    @Test
    func hotTimelineQueryOmitsPageParam() {
        let firstPage = WeiboApi.hotTimelineQuery(sinceId: nil)
        #expect(firstPage["containerid"] == "102803")
        #expect(firstPage["openApp"] == "0")
        #expect(firstPage["since_id"] == nil)
        #expect(firstPage["page"] == nil)

        let emptyCursor = WeiboApi.hotTimelineQuery(sinceId: "")
        #expect(emptyCursor["since_id"] == nil)
        #expect(emptyCursor["page"] == nil)

        let nextPage = WeiboApi.hotTimelineQuery(sinceId: "cursor_42")
        #expect(nextPage["containerid"] == "102803")
        #expect(nextPage["openApp"] == "0")
        #expect(nextPage["since_id"] == "cursor_42")
        #expect(nextPage["page"] == nil)
    }

    @Test
    func parseHotTimelineDedupAndCursorFallbacks() throws {
        // 1. 去重 + 优先取 cardlistInfo.since_id
        let cardListData = try Self.decode("""
        {
            "cardlistInfo": { "since_id": "card_cursor_1" },
            "since_id": "top_cursor_ignored",
            "cards": [
                { "card_type": 9, "mblog": { "idstr": "101", "text": "第一条" } },
                { "card_type": 9, "mblog": { "idstr": "101", "text": "重复条" } },
                { "card_type": 9, "mblog": { "idstr": "102", "text": "第二条" } }
            ]
        }
        """)
        let p1 = try WeiboApi.parseHotTimeline(data: cardListData, isFirstPage: true)
        #expect(p1.payload.map(\.id) == ["101", "102"])
        #expect(p1.nextCursor == "card_cursor_1")

        // 2. cardlistInfo.since_id 为 "0" 时回退顶层 data.since_id（数字型兼容）
        let topSinceData = try Self.decode("""
        {
            "cardlistInfo": { "since_id": "0" },
            "since_id": 987654321,
            "statuses": [
                { "idstr": "201", "text": "顶层 statuses 形态" }
            ]
        }
        """)
        let p2 = try WeiboApi.parseHotTimeline(data: topSinceData, isFirstPage: true)
        #expect(p2.payload.map(\.id) == ["201"])
        #expect(p2.nextCursor == "987654321")

        // 3. since_id 都为空/"0" 时回退 next_cursor
        let nextCursorData = try Self.decode("""
        {
            "cardlistInfo": { "since_id": "" },
            "next_cursor": "nc_77",
            "cards": [
                { "card_type": 9, "mblog": { "idstr": "301", "text": "兜底游标" } }
            ]
        }
        """)
        let p3 = try WeiboApi.parseHotTimeline(data: nextCursorData, isFirstPage: false)
        #expect(p3.nextCursor == "nc_77")
    }

    @Test
    func parseHotTimelineEmptyFirstPageVsNextPage() throws {
        let emptyCards = try Self.decode("""
        { "cardlistInfo": { "since_id": "0" }, "cards": [] }
        """)
        #expect(throws: WeiboError.self) {
            _ = try WeiboApi.parseHotTimeline(data: emptyCards, isFirstPage: true)
        }
        let nextEmpty = try WeiboApi.parseHotTimeline(data: emptyCards, isFirstPage: false)
        #expect(nextEmpty.payload.isEmpty)
        #expect(nextEmpty.nextCursor == nil)

        let emptyStatuses = try Self.decode("""
        { "statuses": [] }
        """)
        #expect(throws: WeiboError.self) {
            _ = try WeiboApi.parseHotTimeline(data: emptyStatuses, isFirstPage: true)
        }

        let unknownShape = try Self.decode("""
        { "unexpected": 1 }
        """)
        #expect(throws: WeiboError.self) {
            _ = try WeiboApi.parseHotTimeline(data: unknownShape, isFirstPage: false)
        }
    }

    @Test
    @MainActor
    func hotFeedStorePreservesCursorOnRefreshFailure() async throws {
        let p1 = try Self.makePost(id: "p1")
        let p2 = try Self.makePost(id: "p2")
        let p3 = try Self.makePost(id: "p3")

        actor MockServer {
            var refreshCalls = 0
            var receivedCursors: [String?] = []

            func fetch(_ cursor: String?, p1: WeiboPost, p2: WeiboPost, p3: WeiboPost) throws -> WeiboApi.Page<[WeiboPost]> {
                receivedCursors.append(cursor)
                if cursor == nil {
                    refreshCalls += 1
                    if refreshCalls == 1 {
                        return WeiboApi.Page(payload: [p1, p2], nextCursor: "cursor_1")
                    }
                    throw WeiboError.transport("offline")
                }
                if cursor == "cursor_1" {
                    // 跨页重复 p2 应被去重，新帖 p3 追加
                    return WeiboApi.Page(payload: [p2, p3], nextCursor: "cursor_2")
                }
                return WeiboApi.Page(payload: [], nextCursor: nil)
            }
        }

        let server = MockServer()
        let store = HotFeedStore(fetchPage: { cursor in
            try await server.fetch(cursor, p1: p1, p2: p2, p3: p3)
        })

        // 首刷成功
        await store.refresh()
        #expect(store.posts.map(\.id) == ["p1", "p2"])
        #expect(store.loaded == true)
        #expect(store.hasNextCursor == true)
        #expect(store.error == nil)

        // 下拉刷新失败：保留已有帖子与分页游标
        await store.refresh()
        #expect(store.posts.map(\.id) == ["p1", "p2"])
        #expect(store.hasNextCursor == true)
        #expect(store.error != nil)

        // 继续上拉翻页仍然带上原游标 cursor_1 并去重追加
        await store.loadMore()
        #expect(store.posts.map(\.id) == ["p1", "p2", "p3"])
        #expect(store.hasNextCursor == true)
        #expect(store.error == nil)
        let cursors = await server.receivedCursors
        #expect(cursors == [nil, nil, "cursor_1"])
    }

    @Test
    @MainActor
    func hotFeedStoreResetClearsState() async throws {
        let p1 = try Self.makePost(id: "r1")
        let store = HotFeedStore(fetchPage: { _ in
            WeiboApi.Page(payload: [p1], nextCursor: "c_next")
        })

        await store.refresh()
        #expect(store.posts.count == 1)
        #expect(store.loaded == true)
        #expect(store.hasNextCursor == true)

        store.reset()
        #expect(store.posts.isEmpty)
        #expect(store.loaded == false)
        #expect(store.reachedEnd == false)
        #expect(store.hasNextCursor == false)
        #expect(store.error == nil)
    }

    @Test
    @MainActor
    func hotFeedStoreWriteBackAndOptimisticLikeRollback() async throws {
        let p1 = try Self.makePost(id: "w1", liked: false, likes: 10, reposts: 2)
        var needsLoginTriggered = false

        let store = HotFeedStore(
            fetchPage: { _ in WeiboApi.Page(payload: [p1], nextCursor: nil) },
            likeAction: { _, _ in throw WeiboError.needsLogin },
            onNeedsLogin: { needsLoginTriggered = true }
        )

        await store.refresh()

        // 详情页回写赞态与转发计数（命中改，未命中 no-op）
        store.applyLike(id: "w1", liked: true, attitudes: 11)
        store.applyLike(id: "missing", liked: true, attitudes: 99)
        store.applyRepost(id: "w1")
        store.applyRepost(id: "missing")
        #expect(store.posts[0].liked == true)
        #expect(store.posts[0].attitudesCount == 11)
        #expect(store.posts[0].repostsCount == 3)

        // 卡片取消赞失败应回滚并透传 needsLogin
        let ok = await store.toggleLike(store.posts[0])
        #expect(ok == false)
        #expect(store.posts[0].liked == true)
        #expect(store.posts[0].attitudesCount == 11)
        #expect(needsLoginTriggered == true)
    }

    /// 冷启动空态修复（2026-11-27）的核心不变量：并发 refresh 不再
    /// 「看到在跑就放弃」，而是加入同一个在飞任务——补位调用必然等到
    /// 首发的真实结果。首测：两个 refresh 几乎同时起跑，服务端只收一发。
    @Test
    @MainActor
    func hotFeedStoreConcurrentRefreshJoinsSingleFlight() async throws {
        let p1 = try Self.makePost(id: "j1")

        actor SlowServer {
            var calls = 0
            func fetch(_ cursor: String?, post: WeiboPost) async throws -> WeiboApi.Page<[WeiboPost]> {
                calls += 1
                // 拖住第一发：若补位调用是「放弃」语义，测试里的第二发
                // 返回时 posts 仍为空——joiner 语义下两发同享同一个结果。
                try? await Task.sleep(for: .milliseconds(200))
                return WeiboApi.Page(payload: [post], nextCursor: nil)
            }
        }

        let server = SlowServer()
        let store = HotFeedStore(fetchPage: { cursor in
            try await server.fetch(cursor, post: p1)
        })

        async let first: Void = store.refresh()
        try await Task.sleep(for: .milliseconds(30))
        async let second: Void = store.refresh()
        _ = await (first, second)

        #expect(store.posts.map(\.id) == ["j1"])
        #expect(store.loaded == true)
        let calls = await server.calls
        #expect(calls == 1)
    }

    /// joiner 的另一半不变量：调用方任务被掐（`.task(id:)` 翻脸的复现）
    /// 不阻止在飞刷新跑完并落数据——这是冷启动空态的直接病灶。
    @Test
    @MainActor
    func hotFeedStoreCancelledCallerDoesNotKillRefresh() async throws {
        let p1 = try Self.makePost(id: "k1")

        actor SlowServer {
            var calls = 0
            func fetch(_ cursor: String?, post: WeiboPost) async throws -> WeiboApi.Page<[WeiboPost]> {
                calls += 1
                try? await Task.sleep(for: .milliseconds(200))
                return WeiboApi.Page(payload: [post], nextCursor: nil)
            }
        }

        let server = SlowServer()
        let store = HotFeedStore(fetchPage: { cursor in
            try await server.fetch(cursor, post: p1)
        })

        // 模拟 `.task(id: session.state)`：起一发，马上掐掉（登录态翻转）。
        let doomed = Task { @MainActor in await store.refresh() }
        try await Task.sleep(for: .milliseconds(30))
        doomed.cancel()

        // 补位调用（第二发）加入同一个在飞任务，拿到首发跑完的结果。
        await store.refresh()

        #expect(store.posts.map(\.id) == ["k1"])
        #expect(store.loaded == true)
        let calls = await server.calls
        #expect(calls == 1)
    }

    #if DEBUG
    @Test
    func debugFixturesRecommendedPostsDistinctFromTimeline() {
        let timelineIDs = Set(DebugFixtures.timelinePosts().map(\.id))
        let recommend = DebugFixtures.recommendedPosts()
        #expect(!recommend.isEmpty)
        #expect(Set(recommend.map(\.id)).isDisjoint(with: timelineIDs))
    }
    #endif
}

/// 评论数据层单测（v1.8「最新」排障）：`/api/comments/show` 与
/// `/api/comments/hotflow` 两种实测回包形状的解析、游标与总页数收尾、
/// 「暂无数据」空页判定、评论行字段兼容（like_counts、短日期串、楼中楼）。
@Suite("Comments Data Layer")
struct CommentsDataLayerTests {

    private static func decode(_ raw: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
    }

    /// `/api/comments/show`（时序流）实测形状：`data` 为对象，评论数组在
    /// `data.data`，总页数在 `data.max`；`created_at` 是预格式化短串，
    /// 赞数键是 `like_counts`（hotflow 用 `like_count`）。
    private static let showEnvelope = """
    {
        "ok": 1,
        "msg": "数据获取成功",
        "data": {
            "total_number": 36,
            "max": 4,
            "data": [
                {
                    "id": 5380526388301001,
                    "created_at": "10-07",
                    "text": "最新评论第一页第一条",
                    "like_counts": 2,
                    "liked": false,
                    "total_number": 1,
                    "user": { "id": 1785156841, "screen_name": "时序用户甲" },
                    "comments": [
                        {
                            "id": 5380526390000002,
                            "created_at": "10-08",
                            "text": "楼中楼回复",
                            "like_counts": 0,
                            "user": { "id": 222, "screen_name": "回复用户" }
                        }
                    ]
                },
                {
                    "id": 5380526388301002,
                    "created_at": "2023-05-01",
                    "text": "去年的一条",
                    "like_counts": "3",
                    "liked": true,
                    "user": { "id": 333, "screen_name": "时序用户乙" }
                }
            ]
        }
    }
    """

    /// `/api/comments/hotflow`（热门流）实测形状：`data` 直接是评论数组，
    /// 游标 `max_id` 在**信封顶层**（走 get() 脱壳后丢失——v1.8 前热门
    /// 翻页失灵的病根）；`created_at` 多为全格式串。
    private static let hotflowEnvelope = """
    {
        "ok": 1,
        "data": [
            {
                "id": 5380526388302001,
                "created_at": "Sat Nov 21 14:20:00 +0800 2026",
                "text": "热门第一条",
                "like_count": 128,
                "liked": true,
                "total_number": 5,
                "user": { "id": 444, "screen_name": "热门用户" },
                "comments": [
                    {
                        "id": 5380526388302002,
                        "created_at": "Sat Nov 21 15:01:00 +0800 2026",
                        "text": "热门楼中楼",
                        "like_count": 7,
                        "user": { "id": 555, "screen_name": "热回用户" }
                    }
                ]
            }
        ],
        "total_number": 36,
        "max": 4,
        "max_id": 138895174421177
    }
    """

    @Test
    func parseCommentsTimeSortedShape() throws {
        let envelope = try Self.decode(Self.showEnvelope)
        let page = WeiboApi.parseComments(envelope: envelope, page: 1, hot: false)

        #expect(page.payload.count == 2)
        #expect(page.nextCursor == "2") // 1 < max(4) → 下一页页码

        let first = try #require(page.payload.first)
        #expect(first.id == "5380526388301001")
        #expect(first.likeCount == 2)              // like_counts 键
        #expect(first.user?.screenName == "时序用户甲")
        #expect(first.replyList.count == 1)        // 楼中楼挂在 comments 数组
        #expect(first.replyList.first?.textHTML == "楼中楼回复")
        // 短日期串解析不出 Date——但原文必须留住给展示层兜底
        #expect(first.createdAt == nil)
        #expect(first.createdAtRaw == "10-07")

        let second = try #require(page.payload.dropFirst().first)
        #expect(second.likeCount == 3)             // 字符串数字容错
        #expect(second.liked == true)
        #expect(second.createdAtRaw == "2023-05-01")
    }

    @Test
    func parseCommentsTimeSortedPagingEnd() throws {
        let envelope = try Self.decode(Self.showEnvelope)
        // max=4：第 3 页还有下一页，第 4 页到底，越界不发
        #expect(WeiboApi.parseComments(envelope: envelope, page: 3, hot: false).nextCursor == "4")
        #expect(WeiboApi.parseComments(envelope: envelope, page: 4, hot: false).nextCursor == nil)
        #expect(WeiboApi.parseComments(envelope: envelope, page: 5, hot: false).nextCursor == nil)
    }

    @Test
    func parseCommentsHotflowCursorAtEnvelopeTop() throws {
        let envelope = try Self.decode(Self.hotflowEnvelope)
        let page = WeiboApi.parseComments(envelope: envelope, page: 1, hot: true)

        #expect(page.payload.count == 1)
        #expect(page.nextCursor == "138895174421177") // 顶层 max_id 必须取到

        let first = try #require(page.payload.first)
        #expect(first.likeCount == 128)             // like_count 键
        #expect(first.liked == true)
        #expect(first.replyCount == 5)              // total_number
        #expect(first.replyList.count == 1)
        // 全格式日期照常解析
        #expect(first.createdAt != nil)
        #expect(first.createdAtRaw == "Sat Nov 21 14:20:00 +0800 2026")
    }

    /// 无 /api 前缀旧链路形状（data 为对象、max_id 在 data 内）也兼容——
    /// 服务端若在两种形状间漂移，解析器不再跟丢游标。
    @Test
    func parseCommentsHotflowLegacyObjectShape() throws {
        let envelope = try Self.decode("""
        {
            "ok": 1,
            "data": {
                "data": [ { "id": 1, "text": "旧形状评论", "user": { "id": 1, "screen_name": "u" } } ],
                "max_id": 777001,
                "max_id_type": 0
            }
        }
        """)
        let page = WeiboApi.parseComments(envelope: envelope, page: 1, hot: true)
        #expect(page.payload.count == 1)
        #expect(page.nextCursor == "777001")
    }

    @Test
    func parseCommentsCursorEndSentinels() throws {
        // max_id "0" / 空串 / 缺失 = 没有下一页
        for maxId in ["\"0\"", "\"\"", "0", "null"] {
            let envelope = try Self.decode("""
            { "ok": 1, "data": [ { "id": 9, "text": "x", "user": {"id":1,"screen_name":"u"} } ], "max_id": \(maxId) }
            """)
            #expect(WeiboApi.parseComments(envelope: envelope, page: 1, hot: true).nextCursor == nil)
        }
        let missing = try Self.decode("""
        { "ok": 1, "data": [ { "id": 9, "text": "x", "user": {"id":1,"screen_name":"u"} } ] }
        """)
        #expect(WeiboApi.parseComments(envelope: missing, page: 1, hot: true).nextCursor == nil)
    }

    /// 「暂无数据」是零评论终态不是失败：hotflow errno 100011、
    /// 时序流裸 ok:0 都要被识别，别的错误不误判。
    @Test
    func emptyCommentsErrorDetection() {
        #expect(WeiboApi.isEmptyCommentsError(.api(errno: 100011, message: "暂无数据")))
        #expect(WeiboApi.isEmptyCommentsError(.api(errno: 0, message: "暂无数据")))
        #expect(WeiboApi.isEmptyCommentsError(.api(errno: 1, message: "前置条件失败: 暂无数据")))

        #expect(!WeiboApi.isEmptyCommentsError(.api(errno: 404, message: "链接无效")))
        #expect(!WeiboApi.isEmptyCommentsError(.needsLogin))
        #expect(!WeiboApi.isEmptyCommentsError(.transport("offline")))
        #expect(!WeiboApi.isEmptyCommentsError(.http(status: 500)))
    }

    /// 空信封不炸：形状漂移时给空列表而不是崩溃。
    @Test
    func parseCommentsDefensiveShapes() throws {
        let emptyData = try Self.decode("{\"ok\":1,\"data\":[]}")
        #expect(WeiboApi.parseComments(envelope: emptyData, page: 1, hot: true).payload.isEmpty)

        let noData = try Self.decode("{\"ok\":1}")
        #expect(WeiboApi.parseComments(envelope: noData, page: 1, hot: false).payload.isEmpty)

        let garbage = try Self.decode("{\"ok\":1,\"data\":{\"unexpected\":true}}")
        #expect(WeiboApi.parseComments(envelope: garbage, page: 1, hot: true).payload.isEmpty)
    }

    // MARK: - 热搜榜（2026-11-27 真机案：置顶第一条无阅读量/置顶标，热度万制化）

    /// 热度万制化：纯数字串转万/亿制缩写，原版微博口径——整数万不带小数
    /// 点（"121万"），非整保一位（"121.7万"），万制串原样透传。
    @Test
    func normalizeHeatFormats() {
        #expect(WeiboHotItem.normalizeHeat("1210000") == "121万")
        #expect(WeiboHotItem.normalizeHeat("1216612") == "121.7万")
        #expect(WeiboHotItem.normalizeHeat("4569000") == "456.9万")
        #expect(WeiboHotItem.normalizeHeat("1004122") == "100.4万")
        #expect(WeiboHotItem.normalizeHeat("10000") == "1万")
        #expect(WeiboHotItem.normalizeHeat("9999") == "9999")
        #expect(WeiboHotItem.normalizeHeat("100000000") == "1亿")
        #expect(WeiboHotItem.normalizeHeat("120000000") == "1.2亿")
        // 已是万制串原样
        #expect(WeiboHotItem.normalizeHeat("45.2万") == "45.2万")
        #expect(WeiboHotItem.normalizeHeat("1.2亿") == "1.2亿")
        // 空白出 nil，非数字原样
        #expect(WeiboHotItem.normalizeHeat("") == nil)
        #expect(WeiboHotItem.normalizeHeat("  ") == nil)
        #expect(WeiboHotItem.normalizeHeat("热度飙升") == "热度飙升")
    }

    /// 置顶条目形状：真实回包里置顶公告没有 desc_extr——heat 必为 nil
    /// （原版微博置顶本来就不带热度，「第一条没阅读量」是接口本色）。
    /// is_top 旧字段路径不失效：服务端哪天还回来照样认。
    @Test
    func hotItemPinnedShapeAndLegacy() throws {
        let pinned = WeiboHotItem(
            json: .object([
                "desc": .string("置顶公告词"),
                "scheme": .string("https://m.weibo.cn/search?x"),
                "itemid": .string("seqid:x|c_type:51"),
                "card_type": .int(4),
                "pic": .string("https://simg.s.weibo.com/20180205110043_img_search_stick%403x.png"),
            ]),
            rank: 1)
        #expect(pinned?.isTop == true)
        #expect(pinned?.heat == nil) // 置顶无热度=原版行为

        // 普通热搜条：带数字 desc_extr
        let normal = WeiboHotItem(
            json: .object([
                "desc": .string("普通热搜词"),
                "desc_extr": .int(1216612),
                "card_type": .int(4),
            ]),
            rank: 2)
        #expect(normal?.isTop == false)
        #expect(normal?.heat == "121.7万")

        // 旧字段路径不失效：服务端哪天把 is_top 还回来照样认
        let legacy = WeiboHotItem(
            json: .object([
                "desc": .string("老字段置顶"),
                "is_top": .bool(true),
            ]),
            rank: 1)
        #expect(legacy?.isTop == true)
    }

    /// 置顶识别以 pic 文件名 stick 为正证据（真实回包：置顶条 pic 是
    /// img_search_stick@3x.png，普通条是 img_search_数字.png）。
    @Test
    func hotItemPinnedByStickPic() {
        let stick = WeiboHotItem(
            json: .object([
                "desc": .string("置顶公告词"),
                "pic": .string("https://simg.s.weibo.com/20180205110043_img_search_stick%403x.png"),
            ]),
            rank: 1)
        #expect(stick?.isTop == true)

        let normal = WeiboHotItem(
            json: .object([
                "desc": .string("普通词"),
                "pic": .string("https://simg.s.weibo.com/wb_search_img_search_1.png"),
            ]),
            rank: 2)
        #expect(normal?.isTop == false)
    }

    /// 角标映射：flags/N_0.png 数字码（1=新 2=热 4=爆 16=沸，web 端同码
    /// 同义多源交叉取证）；拉丁 recom=荐；汉字原样；card_type_name 优先；
    /// 未知文件名出 nil 不乱贴。
    @Test
    func hotItemBadgeFromIconFilename() {
        func itemWithIcon(_ url: String, cardTypeName: String? = nil) -> WeiboHotItem? {
            var o: [String: JSONValue] = [
                "desc": .string("词"),
                "icon": .string(url),
            ]
            if let n = cardTypeName { o["card_type_name"] = .string(n) }
            return WeiboHotItem(json: .object(o), rank: 1)
        }
        #expect(itemWithIcon("https://simg.s.weibo.com/moter/flags/1_0.png")?.label == "新")
        #expect(itemWithIcon("https://simg.s.weibo.com/moter/flags/2_0.png")?.label == "热")
        #expect(itemWithIcon("https://simg.s.weibo.com/moter/flags/4_0.png")?.label == "爆")
        #expect(itemWithIcon("https://simg.s.weibo.com/moter/flags/16_0.png")?.label == "沸")
        #expect(itemWithIcon("https://simg.s.weibo.com/20200925_recom_yellow.png")?.label == "荐")
        #expect(itemWithIcon("https://simg.s.weibo.com/20220424_search_ads_%E4%B8%8A%E6%96%B0.png")?.label == "上新")
        #expect(itemWithIcon("https://simg.s.weibo.com/moter/flags/99_0.png")?.label == nil)
        #expect(itemWithIcon("https://simg.s.weibo.com/moter/20241104_zhongbang_icon.png")?.label == nil)
        // 文字字段优先于文件名映射
        #expect(itemWithIcon("https://simg.s.weibo.com/moter/flags/2_0.png", cardTypeName: "沸")?.label == "沸")
    }

    /// desc_extr 数字形/字符串形都要进热度解析（真机回包 desc_extr 是
    /// JSON 数字不是字符串，stringValue 两种都兜）。
    @Test
    func hotItemHeatNumericAndString() {
        let numeric = WeiboHotItem(
            json: .object(["desc": .string("词"), "desc_extr": .int(940455)]),
            rank: 3)
        #expect(numeric?.heat == "94万")
        let stringy = WeiboHotItem(
            json: .object(["desc": .string("词"), "desc_extr": .string("940455")]),
            rank: 3)
        #expect(stringy?.heat == "94万")
    }
}

@Suite("Performance & Caching Optimizations")
struct PerformanceOptimizationTests {

    /// Fast JSONValue.decode(from:) must match JSONDecoder semantics,
    /// especially distinguishing NSNumber booleans from integer 0/1.
    @Test
    func fastJSONValueDecodeFidelity() throws {
        let raw = Data("""
        {
            "flagTrue": true,
            "flagFalse": false,
            "zero": 0,
            "one": 1,
            "bigId": 5369216655951667,
            "ratio": 1.75,
            "text": "微澜",
            "empty": null,
            "nested": [true, 1, 0, false, 2.5, null, {"k": "v"}]
        }
        """.utf8)
        let fast = try JSONValue.decode(from: raw)
        let codable = try JSONDecoder().decode(JSONValue.self, from: raw)

        #expect(fast == codable)
        #expect(fast["flagTrue"] == .bool(true))
        #expect(fast["flagFalse"] == .bool(false))
        #expect(fast["zero"] == .int(0))
        #expect(fast["one"] == .int(1))
        #expect(fast["bigId"] == .int(5369216655951667))
        #expect(fast["ratio"] == .double(1.75))
        #expect(fast["empty"] == .null)

        // Round-trip jsonString preserves semantic equality
        let serialized = try #require(fast.jsonString)
        let roundTrip = try JSONValue.decode(from: Data(serialized.utf8))
        #expect(roundTrip == fast)
    }

    /// Precomputed WeiboPost.plainText updates when longTextHTML is populated or cleared.
    @Test
    func postPlainTextUpdatesWithLongTextHTML() throws {
        let json = try JSONValue.decode(from: Data("""
        {
            "id": "9001",
            "text": "简短预览…<a href='x'>全文</a>",
            "isLongText": true,
            "user": { "id": "1", "screen_name": "测试者" }
        }
        """.utf8))
        var post = try #require(WeiboPost(json: json))
        #expect(post.plainText == "简短预览…全文")

        post.longTextHTML = "第一段<br/>第二段 &amp; 结尾"
        #expect(post.plainText == "第一段\n第二段 & 结尾")

        post.longTextHTML = nil
        #expect(post.plainText == "简短预览…全文")
    }

    /// HTMLStripper fast path handles plain strings without tags/entities identically.
    @Test
    func htmlStripperFastPath() {
        #expect(HTMLStripper.strip("  纯文本内容  ") == "  纯文本内容  ")
        #expect(HTMLStripper.strip("") == "")
        #expect(HTMLStripper.strip("纯文本无标签") == "纯文本无标签")
        #expect(HTMLStripper.strip("甲 &amp; 乙<br>丙") == "甲 & 乙\n丙")
    }

    /// SearchStore.removeHistory(_:) removes only the targeted entry cleanly.
    @Test
    @MainActor
    func searchStoreRemoveSingleHistory() {
        let defaultsKey = "weibo.searchHistory.v1"
        let backup = UserDefaults.standard.stringArray(forKey: defaultsKey)
        defer {
            if let backup {
                UserDefaults.standard.set(backup, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }
        UserDefaults.standard.set(["微澜", "SwiftUI", "热搜"], forKey: defaultsKey)
        let store = SearchStore()
        #expect(store.history == ["微澜", "SwiftUI", "热搜"])

        store.removeHistory("SwiftUI")
        #expect(store.history == ["微澜", "热搜"])
        #expect(UserDefaults.standard.stringArray(forKey: defaultsKey) == ["微澜", "热搜"])
    }
}

@Suite("Following Feed Refresh Position")
struct RefreshPositionTests {

    private static func makePost(id: String, text: String = "正文") throws -> WeiboPost {
        let json = try JSONValue.decode(from: Data("""
        {
            "idstr": "\(id)",
            "mid": "\(id)",
            "text": "\(text)",
            "user": { "idstr": "1001", "screen_name": "测试博主" }
        }
        """.utf8))
        return try #require(WeiboPost(json: json))
    }

    @Test
    @MainActor
    func keepReadingPrependsNewPostsAndPreservesAnchorAndTail() throws {
        let existing = try [
            Self.makePost(id: "p3", text: "旧版3"),
            Self.makePost(id: "p2", text: "旧版2"),
            Self.makePost(id: "p1", text: "旧版1"),
        ]
        let fresh = try [
            Self.makePost(id: "p5", text: "新帖5"),
            Self.makePost(id: "p4", text: "新帖4"),
            Self.makePost(id: "p3", text: "更新3"),
        ]

        let result = FeedStore.mergeRefreshedPosts(
            fresh: fresh,
            existing: existing,
            anchorID: "p2",
            strategy: .keepReading
        )

        #expect(result.posts.map(\.id) == ["p5", "p4", "p3", "p2", "p1"])
        // 重叠帖采用服务端最新数据
        #expect(result.posts[2].plainText == "更新3")
        #expect(result.targetAnchorID == "p2")
        // 原来 p2 在 index 1，合并后在 index 3 → 上方新增 2 条
        #expect(result.insertedAboveCount == 2)
        #expect(result.keptExistingTail == true)
    }

    @Test
    @MainActor
    func keepReadingWithTopAnchorReportsExactNewCount() throws {
        let existing = try [Self.makePost(id: "p2"), Self.makePost(id: "p1")]
        let fresh = try [Self.makePost(id: "p4"), Self.makePost(id: "p3"), Self.makePost(id: "p2")]

        let result = FeedStore.mergeRefreshedPosts(
            fresh: fresh,
            existing: existing,
            anchorID: "p2",
            strategy: .keepReading
        )

        #expect(result.posts.map(\.id) == ["p4", "p3", "p2", "p1"])
        #expect(result.targetAnchorID == "p2")
        #expect(result.insertedAboveCount == 2)
    }

    @Test
    @MainActor
    func keepReadingWithNoNewPostsReportsZeroInserted() throws {
        let existing = try [Self.makePost(id: "p2"), Self.makePost(id: "p1")]
        let fresh = try [Self.makePost(id: "p2"), Self.makePost(id: "p1")]

        let result = FeedStore.mergeRefreshedPosts(
            fresh: fresh,
            existing: existing,
            anchorID: "p2",
            strategy: .keepReading
        )

        #expect(result.posts.map(\.id) == ["p2", "p1"])
        #expect(result.targetAnchorID == "p2")
        #expect(result.insertedAboveCount == 0)
        #expect(result.keptExistingTail == false)
    }

    @Test
    @MainActor
    func keepReadingWithGapStillPreservesReadingAnchor() throws {
        let existing = try [Self.makePost(id: "old2"), Self.makePost(id: "old1")]
        let fresh = try [Self.makePost(id: "new2"), Self.makePost(id: "new1")]

        let result = FeedStore.mergeRefreshedPosts(
            fresh: fresh,
            existing: existing,
            anchorID: "old1",
            strategy: .keepReading
        )

        #expect(result.posts.map(\.id) == ["new2", "new1", "old2", "old1"])
        #expect(result.targetAnchorID == "old1")
        #expect(result.insertedAboveCount == 2)
        #expect(result.keptExistingTail == true)
    }

    @Test
    @MainActor
    func jumpToTopReplacesPostsAndTargetsLatest() throws {
        let existing = try [Self.makePost(id: "p2"), Self.makePost(id: "p1")]
        let fresh = try [Self.makePost(id: "p5"), Self.makePost(id: "p4")]

        let result = FeedStore.mergeRefreshedPosts(
            fresh: fresh,
            existing: existing,
            anchorID: "p1",
            strategy: .jumpToTop
        )

        #expect(result.posts.map(\.id) == ["p5", "p4"])
        #expect(result.targetAnchorID == "p5")
        #expect(result.insertedAboveCount == 0)
        #expect(result.keptExistingTail == false)
    }

    @Test
    func settingsPersistenceAndDefault() {
        let key = WLRefreshPosition.storageKey
        let backup = UserDefaults.standard.string(forKey: key)
        defer {
            if let backup {
                UserDefaults.standard.set(backup, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.removeObject(forKey: key)
        #expect(WLSettings.refreshPosition == .keepReading)

        UserDefaults.standard.set(WLRefreshPosition.jumpToTop.rawValue, forKey: key)
        #expect(WLSettings.refreshPosition == .jumpToTop)

        UserDefaults.standard.set("invalid_value", forKey: key)
        #expect(WLSettings.refreshPosition == .keepReading)
    }
}

@Suite("Detail & Comment Metadata Parsing")
struct DetailMetadataParsingTests {

    private static func decode(_ raw: String) throws -> JSONValue {
        try JSONValue.decode(from: Data(raw.utf8))
    }

    @Test
    func postFavoritedParsing() throws {
        let favTrue = try #require(WeiboPost(json: Self.decode("""
        {"idstr":"100","text":"hi","favorited":true}
        """)))
        #expect(favTrue.favorited == true)

        let favInt = try #require(WeiboPost(json: Self.decode("""
        {"idstr":"101","text":"hi","favorited":1}
        """)))
        #expect(favInt.favorited == true)

        let favMissing = try #require(WeiboPost(json: Self.decode("""
        {"idstr":"102","text":"hi"}
        """)))
        #expect(favMissing.favorited == false)
    }

    @Test
    func commentIPRegionParsing() throws {
        let shanghai = try #require(WeiboComment(json: Self.decode("""
        {"idstr":"c1","text":"售价预计?","source":"来自上海","user":{"id":"1","screen_name":"u1"}}
        """)))
        #expect(shanghai.ipRegion == "上海")

        let guangdong = try #require(WeiboComment(json: Self.decode("""
        {"idstr":"c2","text":"赞","source":"来自 广东","user":{"id":"2","screen_name":"u2"}}
        """)))
        #expect(guangdong.ipRegion == "广东")

        let regionField = try #require(WeiboComment(json: Self.decode("""
        {"idstr":"c3","text":"好","region_name":"发布于 北京","user":{"id":"3","screen_name":"u3"}}
        """)))
        #expect(regionField.ipRegion == "北京")

        // HTML 设备来源不是 IP 属地，应忽略
        let deviceAnchor = try #require(WeiboComment(json: Self.decode("""
        {"idstr":"c4","text":"好","source":"<a href=\\"https://weibo.com\\">iPhone客户端</a>","user":{"id":"4","screen_name":"u4"}}
        """)))
        #expect(deviceAnchor.ipRegion == nil)

        let absent = try #require(WeiboComment(json: Self.decode("""
        {"idstr":"c5","text":"无属地","user":{"id":"5","screen_name":"u5"}}
        """)))
        #expect(absent.ipRegion == nil)
    }

    @Test
    func commentFanBadgeParsing() throws {
        let iron = try #require(WeiboComment(json: Self.decode("""
        {
            "idstr":"b1",
            "text":"铁粉评论",
            "user":{
                "id":"1",
                "screen_name":"月光",
                "fansIcon":{"name":"铁粉","fans_level":2}
            }
        }
        """)))
        #expect(iron.fanBadge == WeiboFanBadge(label: "铁粉2", kind: .iron))

        let gold = try #require(WeiboComment(json: Self.decode("""
        {
            "idstr":"b2",
            "text":"金粉评论",
            "comment_badge":[{"text":"金粉1"}],
            "user":{"id":"2","screen_name":"慕斯"}
        }
        """)))
        #expect(gold.fanBadge == WeiboFanBadge(label: "金粉1", kind: .gold))

        let diamond = try #require(WeiboComment(json: Self.decode("""
        {
            "idstr":"b3",
            "text":"钻粉评论",
            "fansIcon":{"name":"钻粉3"},
            "user":{"id":"3","screen_name":"钻粉"}
        }
        """)))
        #expect(diamond.fanBadge == WeiboFanBadge(label: "钻粉3", kind: .diamond))

        // 仅含内部英文代号时不强行展示乱码牌
        let opaque = try #require(WeiboComment(json: Self.decode("""
        {
            "idstr":"b4",
            "text":"内部标识",
            "comment_badge":[{"name":"loyal_fans"}],
            "user":{"id":"4","screen_name":"路人"}
        }
        """)))
        #expect(opaque.fanBadge == nil)
    }

    @Test
    func parseAttitudesEnvelopeAndPaging() throws {
        let envelope = try Self.decode("""
        {
            "ok": 1,
            "data": {
                "max": 2,
                "data": [
                    {
                        "idstr": "a1",
                        "created_at": "11-25",
                        "user": {"idstr": "10", "screen_name": "点赞甲", "verified": true}
                    },
                    {
                        "idstr": "a2",
                        "created_at": "11-24",
                        "user": {"idstr": "11", "screen_name": "点赞乙"}
                    }
                ]
            }
        }
        """)
        let p1 = WeiboApi.parseAttitudes(envelope: envelope, page: 1)
        #expect(p1.payload.count == 2)
        #expect(p1.payload[0].user?.screenName == "点赞甲")
        #expect(p1.payload[0].user?.verified == true)
        #expect(p1.nextCursor == "2")

        let p2 = WeiboApi.parseAttitudes(envelope: envelope, page: 2)
        #expect(p2.nextCursor == nil)
    }
}
