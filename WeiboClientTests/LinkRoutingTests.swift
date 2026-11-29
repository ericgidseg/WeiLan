import Foundation
import Testing
@testable import WeiboClient

/// 锚点 href → `.link` 的接线测试（WLText.attributed + linkURL 分类表）。
/// 覆盖：/n/ /u/ 深链、sinaimg 直链、t.cn 外站链、无 href 兜底、裸文本
/// @ 回归、「全文」尾巴剥离回归，以及评论 pic 附图解析。
struct LinkRoutingTests {

    // MARK: - Helpers

    /// 一个属性均匀的 run 切片：文本 + 链接 + 是否 accent 标记。
    /// accent 染色按 WLAccentRunAttribute 断——聊天气泡重刷 accent 靠的
    /// 就是这面旗，它跟着染色同生同灭，比按色值猜（Color 不便比较）可靠。
    private struct Span {
        var text: String
        var url: URL?
        var accent: Bool
    }

    private static func spans(in attributed: AttributedString) -> [Span] {
        attributed.runs.map { run in
            Span(
                text: String(attributed[run.range].characters),
                url: run.link,
                accent: run[WLAccentRunAttribute.self] == true
            )
        }
    }

    /// 找文本恰好等于 probe 的 run；断言辅助，找不到返回 nil。
    private static func span(_ probe: String, in attributed: AttributedString) -> Span? {
        spans(in: attributed).first { $0.text == probe }
    }

    private static func decode(_ string: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(string.utf8))
    }

    // MARK: - 锚点 href 分类

    /// `/n/名字` 裸相对路径 → weilan://user/<名字>，accent 染色保留。
    @Test
    func anchorMentionRelativePath() throws {
        let attributed = WLText.attributed(from: "看看 <a href=\"/n/科技小辛\">@科技小辛</a> 在不在")
        let span = try #require(Self.span("@科技小辛", in: attributed))
        #expect(span.url == WLDeepLink.mentionURL("科技小辛"))
        #expect(span.accent)
    }

    /// 同一条 /n/ 链的其余拼法（http/https、weibo.com/www/m.weibo.cn）同一深链。
    @Test
    func anchorMentionHostSpellings() throws {
        for href in [
            "http://weibo.com/n/科技小辛",
            "https://weibo.com/n/科技小辛",
            "https://www.weibo.com/n/科技小辛",
            "https://m.weibo.cn/n/科技小辛",
        ] {
            let attributed = WLText.attributed(from: "<a href=\"\(href)\">@科技小辛</a>")
            let span = try #require(Self.span("@科技小辛", in: attributed))
            #expect(span.url == WLDeepLink.mentionURL("科技小辛"), "\(href) 应解出同一深链")
        }
    }

    /// href 里 nick 带百分号编码时先解回原文再拼深链（防双重编码）。
    @Test
    func anchorMentionPercentEncodedNick() throws {
        let attributed = WLText.attributed(
            from: "<a href=\"/n/%E7%A7%91%E6%8A%80%E5%B0%8F%E8%BE%9B\">@科技小辛</a>")
        let span = try #require(Self.span("@科技小辛", in: attributed))
        #expect(span.url == WLDeepLink.mentionURL("科技小辛"))
    }

    /// `weibo.com/u/12345` → weilan://uid/12345。
    @Test
    func anchorUIDLink() throws {
        let attributed = WLText.attributed(from: "<a href=\"https://weibo.com/u/12345\">@某人</a>")
        let span = try #require(Self.span("@某人", in: attributed))
        #expect(span.url == WLDeepLink.uidURL("12345"))
        // 无 host 的裸相对 /u/ 同样成立
        let relative = WLText.attributed(from: "<a href=\"/u/12345\">@某人</a>")
        #expect(Self.span("@某人", in: relative)?.url == WLDeepLink.uidURL("12345"))
    }

    /// sinaimg 直链（「查看图片」锚点）原样保留绝对 https URL。
    @Test
    func anchorSinaimgImageLink() throws {
        let attributed = WLText.attributed(
            from: "原图 <a href=\"https://wx1.sinaimg.cn/large/abc.jpg\">查看图片</a> 在这里")
        let span = try #require(Self.span("查看图片", in: attributed))
        #expect(span.url?.absoluteString == "https://wx1.sinaimg.cn/large/abc.jpg")
        #expect(span.accent)
    }

    /// 协议相对 `//wx2.sinaimg.cn/…` 补 https: 成绝对链。
    @Test
    func anchorProtocolRelativeSinaimg() throws {
        let attributed = WLText.attributed(
            from: "<a href=\"//wx2.sinaimg.cn/large/x.jpg\">查看图片</a>")
        let span = try #require(Self.span("查看图片", in: attributed))
        #expect(span.url?.absoluteString == "https://wx2.sinaimg.cn/large/x.jpg")
    }

    /// t.cn 等其余绝对 http(s) 链原样保留。
    @Test
    func anchorExternalLink() throws {
        let attributed = WLText.attributed(
            from: "攻略 <a href=\"https://t.cn/A6xyz\">https://t.cn/A6xyz</a> 自取")
        let span = try #require(Self.span("https://t.cn/A6xyz", in: attributed))
        #expect(span.url?.absoluteString == "https://t.cn/A6xyz")
    }

    /// 域名不匹配的微博式路径（example.com/n/x）不走深链，按普通外站链处理。
    @Test
    func anchorNonWeiboHostNotDeepLinked() throws {
        let attributed = WLText.attributed(from: "<a href=\"https://example.com/n/x\">链</a>")
        let span = try #require(Self.span("链", in: attributed))
        #expect(span.url?.absoluteString == "https://example.com/n/x")
    }

    /// 非用户链的相对路径对 https://m.weibo.cn 解析成绝对链。
    @Test
    func anchorRelativeResolution() throws {
        let attributed = WLText.attributed(from: "<a href=\"/p/100808abc\">超话</a>")
        let span = try #require(Self.span("超话", in: attributed))
        #expect(span.url?.absoluteString == "https://m.weibo.cn/p/100808abc")
    }

    /// 无 href / 空 href 的锚点：保持染色但不挂链（旧行为兜底）。
    @Test
    func anchorWithoutHrefStaysUnlinked() throws {
        let noHref = WLText.attributed(from: "前 <a>@某人</a> 后")
        let spanA = try #require(Self.span("@某人", in: noHref))
        #expect(spanA.url == nil)
        #expect(spanA.accent)

        let emptyHref = WLText.attributed(from: "前 <a href=\"   \">@某人</a> 后")
        let spanB = try #require(Self.span("@某人", in: emptyHref))
        #expect(spanB.url == nil)
        #expect(spanB.accent)
    }

    // MARK: - 回归守卫

    /// 裸文本 @某人 仍走 pattern 染色 + weilan://user 深链（未被动过）。
    @Test
    func bareMentionStillLinked() throws {
        let attributed = WLText.attributed(from: "你好 @某人 在吗")
        let span = try #require(Self.span("@某人", in: attributed))
        #expect(span.url == WLDeepLink.mentionURL("某人"))
        #expect(span.accent)
    }

    /// 截断微博尾部的「全文」锚点仍被整条剥掉，不留文本也不留链。
    @Test
    func expansionAnchorStillStripped() throws {
        let attributed = WLText.attributed(
            from: "正文内容<a href=\"/statuses/5369216655951667\">全文</a>")
        #expect(String(attributed.characters) == "正文内容")
        #expect(Self.spans(in: attributed).allSatisfy { $0.url == nil })
    }

    /// extractAttribute 回归：`<img alt>` 必须解出（此前引号错位把 alt
    /// 抠丢，emoji alt 整段消失）；href 首字符不再被吃掉。
    @Test
    func extractAttributeRegression() throws {
        #expect(WLText.extractAttribute("href", from: "a href=\"/n/昵称\"") == "/n/昵称")
        #expect(WLText.extractAttribute("href", from: "a href=\"https://t.cn/A6test\"") == "https://t.cn/A6test")
        #expect(WLText.extractAttribute("href", from: "a href='https://t.cn/A6test'") == "https://t.cn/A6test")
        #expect(WLText.extractAttribute("alt", from: "img src=\"x\" alt=\"[doge]\"") == "[doge]")
        // data-href 前缀误中不得盖住后面的真 href
        #expect(WLText.extractAttribute("href", from: "a data-href=\"skip\" href=\"/n/abc\"") == "/n/abc")

        let attributed = WLText.attributed(from: "看图<img src=\"x\" alt=\"[doge]\" />收尾")
        #expect(String(attributed.characters).contains("[doge]"))
    }

    // MARK: - #话题# 深链路由（v1.8c）

    /// 裸文本 #胡同摄影# → weilan://topic/胡同摄影，accent 染色保留。
    @Test
    func bareTopicLinkedToSearch() throws {
        let attributed = WLText.attributed(from: "周末 #胡同摄影# 出片率最高")
        let span = try #require(Self.span("#胡同摄影#", in: attributed))
        #expect(span.url == WLDeepLink.topicURL("胡同摄影"))
        #expect(span.accent)
    }

    /// 锚点可见文本整体是 #话题# 时无视 href 形状强挂 topic 深链：
    /// s.weibo.com 跳转链不许落进 Safari（产品规格：话题永远进应用内搜索）。
    @Test
    func anchorTopicForcesDeepLinkRegardlessOfHref() throws {
        let web = WLText.attributed(
            from: "<a href=\"https://s.weibo.com/weibo?q=%23欣哲驾驭%23\">#欣哲驾驭#</a>")
        let span = try #require(Self.span("#欣哲驾驭#", in: web))
        #expect(span.url == WLDeepLink.topicURL("欣哲驾驭"))

        // 超话相对路径 href 同样无关——话题形态就是话题。
        let supertopic = WLText.attributed(from: "<a href=\"/p/100808abc\">#某超话#</a>")
        let super2 = try #require(Self.span("#某超话#", in: supertopic))
        #expect(super2.url == WLDeepLink.topicURL("某超话"))
    }

    /// 锚点文本不是纯话题形态（带前缀/后缀）时仍按 href 分类，不误中。
    @Test
    func anchorMixedTextNotTopicForced() throws {
        let attributed = WLText.attributed(
            from: "<a href=\"https://t.cn/A6xyz\">看#胡同摄影#合集</a>")
        let span = try #require(Self.span("看#胡同摄影#合集", in: attributed))
        #expect(span.url?.absoluteString == "https://t.cn/A6xyz")
    }

    /// WLDeepLink.target 解析：topic/uid/user 三形态 + 非 weilan 回 nil。
    @Test
    func deepLinkTargetParsing() {
        if case .topic(let term)? = WLDeepLink.target(of: WLDeepLink.topicURL("扫街日记")) {
            #expect(term == "扫街日记")
        } else {
            Issue.record("topicURL 应解出 .topic")
        }
        #expect(WLDeepLink.target(of: URL(string: "https://t.cn/x")!) == nil)
    }

    // MARK: - LinkResolver 展开判定（v1.8c）

    /// 不需要展开、原样返回的判定：非 http(s)、sinaimg 直链、weibo 域图片路径。
    @Test
    func linkResolverNeedsResolutionClassification() throws {
        func needs(_ raw: String) -> Bool {
            LinkResolver.needsResolution(URL(string: raw)!)
        }
        // t.cn 短链 / 站内跳转链 / 其余外站：必须展开
        #expect(needs("https://t.cn/A6imgtest"))
        #expect(needs("https://m.weibo.cn/p/100808abc"))
        #expect(needs("https://s.weibo.com/weibo?q=%23x%23"))
        #expect(needs("https://example.com/page"))
        // sinaimg 任意子域：本来就是直链，不展开
        #expect(!needs("https://wx1.sinaimg.cn/large/abc.jpg"))
        #expect(!needs("https://wx4.sinaimg.cn/bmiddle/x.webp"))
        #expect(!needs("http://wx2.sinaimg.cn/orj360/y.png"))
        // weibo 域以图片扩展名收尾的防御分支
        #expect(!needs("https://weibo.com/abc.jpg"))
        #expect(!needs("https://www.weibo.com/abc.png"))
        #expect(!needs("https://m.weibo.cn/x.jpeg"))
        // 同域但非图片路径 → 仍要展开
        #expect(needs("https://m.weibo.cn/status/abc"))
        // 非 http(s) scheme 不展开
        #expect(!needs("weilan://uid/123"))
        #expect(!needs("sinaweibo://user?uid=1"))
    }

    // MARK: - 评论 pic 附图解析

    /// 评论 `pic` 对象（{url, large:{url}}）解析成 WeiboMedia，大小图齐全。
    @Test
    func commentPicParsing() throws {
        let full = try #require(WeiboComment(json: Self.decode("""
        {
            "idstr": "6100000001",
            "text": "带图评论",
            "user": { "idstr": "1", "screen_name": "u" },
            "pic": {
                "url": "https://wx1.sinaimg.cn/bmiddle/cmt.jpg",
                "large": { "url": "https://wx1.sinaimg.cn/large/cmt.jpg" }
            }
        }
        """)))
        let pic = try #require(full.pic)
        #expect(pic.small == "https://wx1.sinaimg.cn/bmiddle/cmt.jpg")
        #expect(pic.large == "https://wx1.sinaimg.cn/large/cmt.jpg")
        #expect(pic.videoURL == nil)

        // url 缺席、只有 large 也收：small 留空、large 在位
        let largeOnly = try #require(WeiboComment(json: Self.decode("""
        {
            "idstr": "6100000002",
            "text": "只有大图",
            "pic": { "large": { "url": "https://wx1.sinaimg.cn/large/only.jpg" } }
        }
        """)))
        #expect(largeOnly.pic?.small == nil)
        #expect(largeOnly.pic?.large == "https://wx1.sinaimg.cn/large/only.jpg")

        // 无 pic 字段 / pic 里两头都空 → nil
        let plain = try #require(WeiboComment(json: Self.decode("""
        { "idstr": "6100000003", "text": "纯文字" }
        """)))
        #expect(plain.pic == nil)

        let emptyPic = try #require(WeiboComment(json: Self.decode("""
        { "idstr": "6100000004", "text": "空 pic", "pic": {} }
        """)))
        #expect(emptyPic.pic == nil)
    }
}
