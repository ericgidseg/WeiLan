import CoreGraphics
import Foundation

/// Reference box so value-type models can recurse (`retweetedPost`,
/// comment replies). Immutable → Sendable when the payload is.
final class ModelBox<Value: Sendable>: Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

// MARK: - WeiboUser

struct WeiboUser: Identifiable, Hashable, Sendable {
    let id: String
    let screenName: String
    /// Largest avatar the payload offered (`avatar_hd` → `profile_image_url`).
    let avatar: String?
    let verified: Bool
    let followersCount: Int
    /// 关注数（`friends_count`；搜索/关系卡常缺省为 0）。
    let friendsCount: Int
    /// 微博数（`statuses_count`；主页统计行用）。
    let statusesCount: Int
    /// 认证说明（`verified_reason`，悬停/详情备用）。
    let verifiedReason: String?
    /// 我是否已关注此人（`following`）。
    let following: Bool
    /// 此人是否关注我（`follow_me`）。
    let followMe: Bool
    /// Bio line; named per spec. (Type does not conform to
    /// CustomStringConvertible — the stored property is safe.)
    let description: String?

    /// 显式 memberwise —— `init?(json:)` 会屏蔽自动合成的那版。
    init(id: String, screenName: String, avatar: String?, verified: Bool,
         followersCount: Int, friendsCount: Int, statusesCount: Int,
         verifiedReason: String?, following: Bool, followMe: Bool,
         description: String?) {
        self.id = id
        self.screenName = screenName
        self.avatar = avatar
        self.verified = verified
        self.followersCount = followersCount
        self.friendsCount = friendsCount
        self.statusesCount = statusesCount
        self.verifiedReason = verifiedReason
        self.following = following
        self.followMe = followMe
        self.description = description
    }

    /// `user` object or `mblog.user`; missing → nil (deleted accounts ship
    /// an empty user or none at all).
    init?(json v: JSONValue?) {
        guard let v, let obj = v.object else { return nil }
        let id = obj["idstr"]?.stringValue ?? obj["id"]?.stringValue
        let name = obj["screen_name"]?.stringValue
        guard let id, !id.isEmpty, let name, !name.isEmpty else { return nil }
        self.id = id
        self.screenName = name
        self.avatar = obj["avatar_hd"]?.stringValue ?? obj["profile_image_url"]?.stringValue
        self.verified = obj["verified"]?.boolValue ?? false
        self.followersCount = obj["followers_count"]?.intValue ?? 0
        self.friendsCount = obj["friends_count"]?.intValue ?? 0
        self.statusesCount = obj["statuses_count"]?.intValue ?? 0
        self.verifiedReason = obj["verified_reason"]?.stringValue
        self.following = obj["following"]?.boolValue ?? false
        self.followMe = obj["follow_me"]?.boolValue ?? false
        self.description = obj["description"]?.stringValue
    }

    /// 简介行覆盖版（关系列表的 `desc1` 是那段简介，`description` 常缺）。
    func withDescription(_ desc: String) -> WeiboUser {
        WeiboUser(id: id, screenName: screenName, avatar: avatar, verified: verified,
                  followersCount: followersCount, friendsCount: friendsCount,
                  statusesCount: statusesCount, verifiedReason: verifiedReason,
                  following: following, followMe: followMe, description: desc)
    }
}

// MARK: - WeiboMedia

/// One picture or one video attachment. `small` is the feed-grade thumbnail
/// (mw690 after the v1.8f upgrade pass — bmiddle/orj360 raw server grades get
/// lifted at parse time, data-saver downgrade still reaches orj360/thumbnail),
/// `large` the full-size URL; `videoURL` is set on video media.
struct WeiboMedia: Hashable, Sendable {
    let small: String?
    let large: String?
    let videoURL: String?
    /// 服务端下发的像素宽/高（`geo.width`/`geo.height` 或 `pic_infos.*.width/height`）；缺省为 nil。
    let width: Int?
    let height: Int?

    init(
        small: String?,
        large: String?,
        videoURL: String?,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.small = small
        self.large = large
        self.videoURL = videoURL
        self.width = (width ?? 0) > 0 ? width : nil
        self.height = (height ?? 0) > 0 ? height : nil
    }

    /// 服务端已知宽高比（宽 / 高）；无有效尺寸时为 nil。
    var aspectRatio: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }
}

// MARK: - WeiboPost

struct WeiboPost: Identifiable, Hashable, Sendable {
    /// Numeric id string (from `id`/`idstr`/`mid`).
    let id: String
    /// Base62 id used in permalink URLs.
    let bid: String?
    let mid: String?
    let createdAt: Date?
    /// Original `text` HTML fragment.
    let textHTML: String
    /// Set after `WeiboApi.longText` resolves `isLongText` posts.
    var longTextHTML: String? {
        didSet {
            _plainText = HTMLStripper.strip(longTextHTML ?? textHTML)
        }
    }
    /// Precomputed plain text — avoids stripping HTML 3–5× per SwiftUI render.
    private var _plainText: String
    let source: String?
    var repostsCount: Int
    var commentsCount: Int
    var attitudesCount: Int
    /// `attitudes_status`/`liked`：我赞过这条。
    var liked: Bool
    /// `favorited`：我收藏过这条。
    var favorited: Bool
    let pics: [WeiboMedia]
    /// Best-effort playable URL from `page_info.media_info`.
    let videoURL: String?
    /// Video poster (`page_info.page_pic`), falls back to small.
    let videoPoster: String?
    /// 视频时长秒（`media_info.duration`，spec §6 右下 m:ss 胶囊）；无该字段为 nil。
    let videoDuration: Int?
    /// 服务端下发的视频原始宽高比（宽/高），来自 `media_info`/`page_pic`/`video_orientation`；缺省 nil。
    let videoAspectRatio: CGFloat?
    private let retweetedBox: ModelBox<WeiboPost>?
    let user: WeiboUser?
    let isLongText: Bool

    var retweetedPost: WeiboPost? { retweetedBox?.value }

    /// Plain text for display — prefers expanded long text when present.
    /// Preserves `\n`, link text and `[emoji]` alt text.
    var plainText: String { _plainText }

    init?(json v: JSONValue?) {
        guard let v, let obj = v.object else { return nil }
        guard let id = obj["idstr"]?.stringValue
                ?? obj["id"]?.stringValue
                ?? obj["mid"]?.stringValue,
              !id.isEmpty else { return nil }

        self.id = id
        self.bid = obj["bid"]?.stringValue
        self.mid = obj["mid"]?.stringValue
        self.createdAt = obj["created_at"]?.stringValue.flatMap(WeiboDateParser.parse)
        let textHTML = obj["text"]?.stringValue ?? ""
        let longTextHTML = obj["longText"]?["longTextContent"]?.stringValue
        self.textHTML = textHTML
        self.longTextHTML = longTextHTML
        self._plainText = HTMLStripper.strip(longTextHTML ?? textHTML)

        let sourceText = obj["source"]?.stringValue.map(HTMLStripper.strip) ?? ""
        self.source = sourceText.isEmpty ? nil : sourceText

        self.repostsCount = obj["reposts_count"]?.intValue ?? 0
        self.commentsCount = obj["comments_count"]?.intValue ?? 0
        self.attitudesCount = obj["attitudes_count"]?.intValue
            ?? obj["attitude_count"]?.intValue ?? 0
        self.liked = obj["attitudes_status"]?.boolValue
            ?? obj["liked"]?.boolValue ?? false
        self.favorited = obj["favorited"]?.boolValue ?? false

        self.pics = Self.parsePics(obj)

        let (video, poster, duration, videoRatio) = Self.parseVideo(obj)
        self.videoURL = video
        self.videoPoster = poster
        self.videoDuration = duration
        self.videoAspectRatio = videoRatio

        self.retweetedBox = WeiboPost(json: obj["retweeted_status"]).map(ModelBox.init)
        self.user = WeiboUser(json: obj["user"])
        self.isLongText = obj["isLongText"]?.boolValue ?? false
    }

    // MARK: - Media parsing

    /// `pics: [{url, large:{url}}]` is the modern shape (occasionally a
    /// numeric-keyed object `{"0": {...}, "1": {...}}` on `/feed/friends`);
    /// `pic_infos` is the keyed-by-pid map kept as a fallback.
    private static func parsePics(_ obj: [String: JSONValue]) -> [WeiboMedia] {
        var media: [WeiboMedia] = []
        let picItems: [JSONValue]
        if let array = obj["pics"]?.array {
            picItems = array
        } else if let dict = obj["pics"]?.object {
            picItems = dict.keys
                .sorted { lhs, rhs in
                    switch (Int(lhs), Int(rhs)) {
                    case let (a?, b?): return a < b
                    default: return lhs < rhs
                    }
                }
                .compactMap { dict[$0] }
        } else {
            picItems = []
        }
        for pic in picItems {
            let small = pic["url"]?.stringValue.map(Self.upgradeThumbTier)
            let large = (pic["large"])?["url"]?.stringValue ?? small
            if small != nil || large != nil {
                let (w, h) = Self.extractDimensions(
                    from: [pic["large"]?["geo"], pic["geo"], pic["large"], pic]
                )
                media.append(WeiboMedia(small: small, large: large, videoURL: nil, width: w, height: h))
            }
        }
        if media.isEmpty, let infos = obj["pic_infos"]?.object {
            let orderedKeys: [String]
            if let ids = obj["pic_ids"]?.array?.compactMap(\.stringValue), !ids.isEmpty {
                let remaining = infos.keys.filter { !ids.contains($0) }.sorted()
                orderedKeys = ids.filter { infos[$0] != nil } + remaining
            } else {
                orderedKeys = infos.keys.sorted()
            }
            for key in orderedKeys {
                let entry = infos[key]
                let small = (entry?["mw690"]?["url"]?.stringValue
                    ?? entry?["bmiddle"]?["url"]?.stringValue
                    ?? entry?["thumbnail"]?["url"]?.stringValue)
                    .map(Self.upgradeThumbTier)
                let large = entry?["largest"]?["url"]?.stringValue
                    ?? entry?["original"]?["url"]?.stringValue
                    ?? entry?["large"]?["url"]?.stringValue
                    ?? entry?["mw2000"]?["url"]?.stringValue
                    ?? small
                if small != nil || large != nil {
                    let (w, h) = Self.extractDimensions(
                        from: [entry?["largest"], entry?["original"], entry?["large"], entry?["mw690"], entry?["bmiddle"], entry]
                    )
                    media.append(WeiboMedia(small: small, large: large, videoURL: nil, width: w, height: h))
                }
            }
        }
        // `/api/statuses/show` 变体既不回 pics 也不回 pic_infos——只有 pic_ids
        // 编号数组（真机「列表有图、进详情丢图」病灶，5368909521750337 实测：
        // 该端 pics 整段缺席）。最后防线：编号合成 sinaimg 直链。尺寸档
        // orj360/mw2000 是非 /api 详情端实证下发的档位；扩展名单图帖优先抄
        // 顶层 original_pic/bmiddle_pic（带真实后缀与 host），gif_ids 命中用
        // .gif，其余默认 .jpg——weibo 图床绝大多数是 jpg，个别错了也只是
        // 这一格裂图，胜过整帖无图。http 一律升级 https（ATS）。
        if media.isEmpty {
            let ids = (obj["pic_ids"]?.array ?? [])
                .compactMap(\.stringValue).filter { !$0.isEmpty }
            if !ids.isEmpty {
                let gifIDs = Set((obj["gif_ids"]?.stringValue ?? "")
                    .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                let single = ids.count == 1
                for pid in ids {
                    let ext = gifIDs.contains(pid) ? "gif" : "jpg"
                    var small = "https://wx1.sinaimg.cn/orj360/\(pid).\(ext)"
                    var large = "https://wx1.sinaimg.cn/mw2000/\(pid).\(ext)"
                    if single {
                        if let original = Self.httpsURL(obj["original_pic"]?.stringValue, matchingPID: pid) {
                            large = original
                        }
                        if let thumb = Self.httpsURL(obj["bmiddle_pic"]?.stringValue, matchingPID: pid)
                            ?? Self.httpsURL(obj["thumbnail_pic"]?.stringValue, matchingPID: pid) {
                            small = thumb
                        }
                    }
                    media.append(WeiboMedia(small: small, large: large, videoURL: nil))
                }
            }
        }
        return media
    }

    /// 信息流缩略档升档：bmiddle（约 440px，3× 高分屏喂不饱，真机「信息流
    /// 图糊、点开大图清晰」病灶，2026-11-27 案）→ mw690（约 690px 实测下发，
    /// 108KB 级、体积可控）。thumbnail/orj360 保持原样——它们是省流量降档的
    /// 目标档，升回去降档就失效了。只动 sinaimg 路径段，host/文件名/参数不动，
    /// 不认识的图床地址原样返回。
    static func upgradeThumbTier(_ raw: String) -> String {
        guard raw.contains("sinaimg.cn/bmiddle/") else { return raw }
        return raw.replacingOccurrences(of: "/bmiddle/", with: "/mw690/", options: [],
                                        range: raw.range(of: "/bmiddle/"))
    }

    /// sinaimg 直链收编：http→https，且确认指向同一 pid 才采纳（防错位引用）。
    private static func httpsURL(_ raw: String?, matchingPID pid: String) -> String? {
        guard let raw, !raw.isEmpty, raw.contains(pid) else { return nil }
        if raw.hasPrefix("http://") { return "https://" + raw.dropFirst("http://".count) }
        return raw
    }

    /// `page_info.media_info` holds the actual stream when `type == "video"`.
    /// mp4_hd → mp4_ld → stream_url, best quality first. Also extracts video
    /// pixel dimensions / orientation so VideoCard renders at its natural aspect.
    private static func parseVideo(_ obj: [String: JSONValue]) -> (String?, String?, Int?, CGFloat?) {
        guard let info = obj["page_info"], info["type"]?.stringValue == "video" else {
            return (nil, nil, nil, nil)
        }
        let mi = info["media_info"]
        let url = mi?["mp4_hd_url"]?.stringValue
            ?? mi?["mp4_ld_url"]?.stringValue
            ?? mi?["stream_url_hd"]?.stringValue
            ?? mi?["stream_url"]?.stringValue
            ?? mi?["h5_url"]?.stringValue
        let poster = (info["page_pic"])?["url"]?.stringValue
            ?? info["page_pic"]?.stringValue
        // duration 有 number 也有 string 两种写法（media_info 宽松解析）。
        let duration = mi?["duration"]?.intValue
            ?? mi?["duration"]?.stringValue.flatMap(Int.init)

        // 依次从 media_info / playback_list.meta / big_pic_info / page_pic 读取原始宽高，
        // 均缺省时兜底读取 video_orientation（vertical → 9:16, horizontal → 16:9）。
        let firstPlaybackMeta = mi?["playback_list"]?.array?.first?["meta"]
        let bigPic = mi?["big_pic_info"]?["pic_big"]
        let (vw, vh) = Self.extractDimensions(
            from: [firstPlaybackMeta, mi, bigPic, info["page_pic"]]
        )
        let ratio: CGFloat?
        if let vw, let vh, vw > 0, vh > 0 {
            ratio = CGFloat(vw) / CGFloat(vh)
        } else if let orient = mi?["video_orientation"]?.stringValue?.lowercased() {
            if orient == "vertical" || orient == "portrait" {
                ratio = 9.0 / 16.0
            } else if orient == "horizontal" || orient == "landscape" {
                ratio = 16.0 / 9.0
            } else {
                ratio = nil
            }
        } else {
            ratio = nil
        }

        return (url, poster, duration, ratio)
    }

    /// 从一组候选 JSON 节点中依次提取有效的正整数 `(width, height)`。
    fileprivate static func extractDimensions(from candidates: [JSONValue?]) -> (Int?, Int?) {
        for node in candidates {
            guard let node else { continue }
            let w = node["width"]?.intValue ?? node["width"]?.stringValue.flatMap(Int.init)
            let h = node["height"]?.intValue ?? node["height"]?.stringValue.flatMap(Int.init)
            if let w, let h, w > 0, h > 0 {
                return (w, h)
            }
        }
        return (nil, nil)
    }

    static func == (lhs: WeiboPost, rhs: WeiboPost) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - WeiboFanBadge & WeiboComment

/// 评论区粉丝亲密度徽章（铁粉 / 金粉 / 钻粉等；缺失时为 nil，视图层整块省略）。
struct WeiboFanBadge: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case iron
        case gold
        case diamond
        case other
    }

    let label: String
    let kind: Kind
}

struct WeiboComment: Identifiable, Sendable {
    let id: String
    let createdAt: Date?
    /// 服务端下发的 `created_at` 原文。时序流（/api/comments/show）实测
    /// 多为预格式化短串（"10-07"、"2023-05-01"、"刚刚"、"昨天 12:30"），
    /// 解析器吃不进——`createdAt` 为 nil 时展示层直接显示这段原文，
    /// 不伪造 00:00 假时间。
    let createdAtRaw: String?
    /// 评论 IP 属地（已剥离「来自」「发布于」等前缀，如「上海」「广东」；缺省为 nil）。
    let ipRegion: String?
    /// 评论者粉丝牌（铁粉/金粉/钻粉；缺省为 nil）。
    let fanBadge: WeiboFanBadge?
    let textHTML: String
    let user: WeiboUser?
    var likeCount: Int
    /// `liked`（comments/show 带）或 `like_status`。
    var liked: Bool
    /// 这条评论的回复计数（`total_number` on hotflow rows）。
    let replyCount: Int
    /// Nested replies (`comments` array on hotflow rows), usually shallow.
    var replies: [ModelBox<WeiboComment>]
    /// 评论附图（`pic` 对象，与帖子 pics 同形状：{url, large:{url}}，偶尔
    /// 只有 `url` 一层或 large 独存）。与「查看图片」文字锚点是两种并存
    /// 形状——服务端发哪种看场景，渲染侧都得出图。
    let pic: WeiboMedia?
    let plainText: String

    var replyList: [WeiboComment] { replies.map(\.value) }

    /// 写侧就地插入一条新回复（DetailStore.replyComment）。
    mutating func insertReply(_ comment: WeiboComment) {
        replies.insert(ModelBox(comment), at: 0)
    }

    init?(json v: JSONValue?) {
        guard let v, let obj = v.object else { return nil }
        guard let id = obj["idstr"]?.stringValue ?? obj["id"]?.stringValue,
              !id.isEmpty else { return nil }
        self.id = id
        let rawCreatedAt = obj["created_at"]?.stringValue
        self.createdAtRaw = rawCreatedAt
        self.createdAt = rawCreatedAt.flatMap(WeiboDateParser.parse)
        self.ipRegion = Self.parseIPRegion(obj)
        self.fanBadge = Self.parseFanBadge(obj)
        let textHTML = obj["text"]?.stringValue ?? ""
        self.textHTML = textHTML
        self.plainText = HTMLStripper.strip(textHTML)
        self.user = WeiboUser(json: obj["user"])
        self.likeCount = obj["like_count"]?.intValue
            ?? obj["like_counts"]?.intValue ?? 0
        self.liked = obj["liked"]?.boolValue
            ?? obj["like_status"]?.boolValue ?? false
        self.replyCount = obj["total_number"]?.intValue ?? 0
        self.replies = (obj["comments"]?.array ?? []).compactMap {
            WeiboComment(json: $0).map(ModelBox.init)
        }
        self.pic = Self.parsePic(obj)
    }

    /// 评论附图：`pic: {url, large:{url}}` 与帖子 pics 单格同形状；宽松
    /// 解析——`url` 缺席但 large 在也收，两者皆空当作无图。
    private static func parsePic(_ obj: [String: JSONValue]) -> WeiboMedia? {
        guard let picNode = obj["pic"], let pic = picNode.object else { return nil }
        let small = pic["url"]?.stringValue
        let large = pic["large"]?["url"]?.stringValue ?? small
        guard small != nil || large != nil else { return nil }
        let (w, h) = WeiboPost.extractDimensions(
            from: [pic["large"]?["geo"], pic["geo"], pic["large"], picNode]
        )
        return WeiboMedia(small: small, large: large, videoURL: nil, width: w, height: h)
    }

    /// 评论 IP 属地解析：
    /// - m.weibo.cn hotflow / 桌面 buildComments 的 `source` 形如「来自上海」「来自广东」；
    ///   若 `source` 是带 `<a ...>` 的旧设备来源串则忽略，不当属地误标。
    /// - 兼容 `region_name`（「发布于 广东」/「来自广东」）与 `ip_location`。
    private static func parseIPRegion(_ obj: [String: JSONValue]) -> String? {
        if let rawSource = obj["source"]?.stringValue {
            let trimmed = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("<"), trimmed.hasPrefix("来自") {
                let region = trimmed.dropFirst("来自".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !region.isEmpty { return region }
            }
        }
        for key in ["region_name", "ip_location"] {
            if let raw = obj[key]?.stringValue {
                let cleaned = normalizeRegion(raw)
                if let cleaned { return cleaned }
            }
        }
        return nil
    }

    private static func normalizeRegion(_ raw: String) -> String? {
        var text = HTMLStripper.strip(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["发布于", "来自", "IP属地：", "IP属地:"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.isEmpty ? nil : text
    }

    /// 粉丝亲密度牌解析（`user.fansIcon` / `fansIcon` / `comment_badge` / `fans_badge`）。
    /// 只采纳可读的粉丝牌文案（铁粉/金粉/钻粉等），跳过内部 ASCII 标识符（如 `loyal_fans`）。
    private static func parseFanBadge(_ obj: [String: JSONValue]) -> WeiboFanBadge? {
        if let badge = parseFanBadgeNode(obj["user"]?["fansIcon"])
            ?? parseFanBadgeNode(obj["fansIcon"])
            ?? parseFanBadgeNode(obj["fans_badge"])
            ?? parseFanBadgeNode(obj["user"]?["fans_badge"]) {
            return badge
        }
        if let badges = obj["comment_badge"]?.array {
            for item in badges {
                if let badge = parseFanBadgeNode(item) {
                    return badge
                }
            }
        }
        return nil
    }

    private static func parseFanBadgeNode(_ node: JSONValue?) -> WeiboFanBadge? {
        guard let node else { return nil }
        if let raw = node.stringValue {
            return makeFanBadge(rawName: raw, level: nil)
        }
        guard let dict = node.object else { return nil }
        let level = dict["fans_level"]?.intValue
            ?? dict["level"]?.intValue
            ?? dict["num"]?.intValue
        for key in ["text", "title", "fans_name", "desc", "name"] {
            if let candidate = dict[key]?.stringValue,
               let badge = makeFanBadge(rawName: candidate, level: level) {
                return badge
            }
        }
        return nil
    }

    private static func makeFanBadge(rawName: String, level: Int?) -> WeiboFanBadge? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let kind: WeiboFanBadge.Kind
        if trimmed.contains("金粉") {
            kind = .gold
        } else if trimmed.contains("钻粉") {
            kind = .diamond
        } else if trimmed.contains("铁粉") {
            kind = .iron
        } else if trimmed.contains("粉") {
            kind = .other
        } else {
            return nil
        }
        var label = trimmed
        if let level, level > 0, !label.contains(where: \.isNumber) {
            label += "\(level)"
        }
        return WeiboFanBadge(label: label, kind: kind)
    }
}

// MARK: - WeiboAttitude（赞列表）

/// 单条微博的点赞记录（`GET /api/attitudes/show` `data.data[]`）。
struct WeiboAttitude: Identifiable, Sendable, Hashable {
    let id: String
    let user: WeiboUser?
    let createdAt: Date?
    let createdAtRaw: String?

    init(id: String, user: WeiboUser?, createdAt: Date? = nil, createdAtRaw: String? = nil) {
        self.id = id
        self.user = user
        self.createdAt = createdAt
        self.createdAtRaw = createdAtRaw
    }

    init?(json v: JSONValue?) {
        guard let obj = v?.object else { return nil }
        let user = WeiboUser(json: obj["user"])
        let id = obj["idstr"]?.stringValue
            ?? obj["id"]?.stringValue
            ?? user?.id
        guard let id, !id.isEmpty else { return nil }
        self.id = id
        self.user = user
        let raw = obj["created_at"]?.stringValue
        self.createdAtRaw = raw
        self.createdAt = raw.flatMap(WeiboDateParser.parse)
    }
}

// MARK: - WeiboHotItem（热搜榜，§16.2 屏 9）

/// 一行热搜。容器 `106003type=25&filter_type={board}` 的 card_group 项：
/// 词在 `desc`（空则 `title_sub`），徽标在 `card_type_name`（沸/热/新/爆），
/// 热度在 `desc_extr`，跳转链接是 `scheme`（多为 `/search?containerid=…`）。
struct WeiboHotItem: Identifiable, Sendable, Hashable {
    let rank: Int
    let title: String
    let scheme: String?
    /// 平台徽标原文（`card_type_name`），没徽标就 nil。
    let label: String?
    /// 热度展示串（`desc_extr`，可能数字也可能 "45.2万"）。
    let heat: String?
    /// 置顶标识。
    let isTop: Bool

    var id: Int { rank }

    init?(json v: JSONValue, rank: Int) {
        guard let obj = v.object else { return nil }
        let title = obj["desc"]?.stringValue
            ?? obj["title_sub"]?.stringValue
        // 空白串（空格/零宽字符/换行）不算有词——服务端偶尔回这种条目，
        // 渲染出来就是隐形的空行（真机热搜前两行空白案）。
        guard let title else { return nil }
        let visible = title.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0)
                && $0.value != 0x200B && $0.value != 0xFEFF
        }
        guard !visible.isEmpty else { return nil }
        self.rank = rank
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scheme = obj["scheme"]?.stringValue
        // 角标（2026-11-27 交叉取证）：`card_type_name` 常常为空，真正的
        // 热/新/沸/荐标藏在 `icon` 图片 URL 的文件名里。文字标优先接
        // card_type_name，空再按 icon 文件名映射——文件名规则是
        // img_search_<类型>@3x.png 或 icon_<类型>.png 一类。
        self.label = obj["card_type_name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            ?? obj["icon"]?.stringValue.flatMap(WeiboHotItem.labelFromIconFilename)
        // 热度规范化（yahaha 真机案）：`desc_extr` 有时是纯数字串
        // （"1216612"）有时是万制串（"45.2万"）。原版微博榜上显示万制
        // 缩写——统一在这里转成万制，视图层拿到什么显什么。
        self.heat = obj["desc_extr"]?.stringValue.flatMap(WeiboHotItem.normalizeHeat)
        // 置顶识别（2026-11-27 真实回包取证 + 多源交叉，yahaha 真机案）：
        // pic 文件名藏置顶证据——置顶条是 img_search_stick@3x.png，普通
        // 条目是 img_search_数字.png。is_top/card_style 字段回包里根本不
        // 下发，只能当兜底的未来兼容路径。
        self.isTop = (obj["pic"]?.stringValue?.contains("stick") ?? false)
            || (obj["is_top"]?.boolValue
                ?? obj["card_style"]?.intValue.map { $0 == 2 }
                ?? false)
    }

    /// icon 图片 URL 文件名 → 角标文字（2026-11-27 多源交叉取证 + 真实回包
    /// 图像验证）。角标是图片不是文字，文件名三种形状：
    ///   1. `moter/flags/N_0.png`——N 是徽标码，web 端同码同义：1=新 2=热
    ///      4=爆 16=沸（图像亲验：粉新/橙热/红爆/橙沸）。
    ///   2. 日期前缀拉丁词——`20200925_recom_yellow.png`=荐；上新类推广标
    ///      （`20220424_search_ads_上新.png`）是广告位标，单字「荐」不接。
    ///   3. 文件名里嵌中文——解百分号编码取汉字段原样出（上新/中榜这类）。
    /// 匹配不上返回 nil。
    static func labelFromIconFilename(_ url: String) -> String? {
        let raw = (url as NSString).lastPathComponent.lowercased()
        // 形状 1：flags/N_0.png——文件名是 N_0.png 且路径带 flags/。
        if url.lowercased().contains("flags/"),
           let stem = raw.split(separator: "_").first, let num = Int(stem) {
            switch num {
            case 1: return "新"
            case 2: return "热"
            case 4: return "爆"
            case 16: return "沸"
            default: return nil
            }
        }
        // 形状 2：拉丁关键词
        if raw.contains("recom") { return "荐" }
        if raw.contains("_hot") || raw.hasPrefix("hot") { return "热" }
        if raw.contains("_new") || raw.hasPrefix("new") { return "新" }
        if raw.contains("boil") || raw.contains("_fei") { return "沸" }
        if raw.contains("_bao") || raw.contains("explod") { return "爆" }
        // 形状 3：百分号编码里的汉字（上新/中榜等推广标）——解码后取汉字段。
        if let decoded = url.removingPercentEncoding {
            let cjk = decoded.unicodeScalars
                .filter { (0x4E00...0x9FFF).contains($0.value) }
                .map(String.init).joined()
            if !cjk.isEmpty { return cjk }
        }
        return nil
    }

    /// 热度串规范化：已是万制串（含"万"/"亿"）原样；纯数字转万制缩写
    /// （≥1亿 → "x.x亿"，≥10000 → "x.x万"，<10000 原样）；小数位是 0 就
    /// 去掉（1210000 → "121万"，1216612 → "121.7万"），和原版微博榜一致。
    static func normalizeHeat(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("万") || trimmed.contains("亿") { return trimmed }
        guard let value = Double(trimmed) else { return trimmed }
        if value >= 100_000_000 {
            return formatCompact(value / 100_000_000) + "亿"
        }
        if value >= 10_000 {
            return formatCompact(value / 10_000) + "万"
        }
        return trimmed
    }

    private static func formatCompact(_ v: Double) -> String {
        let s = String(format: "%.1f", v)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }
}

// MARK: - 私信（§18 屏 15/16）

/// 会话列表一行（`GET /message/msglist` `data[]`）。
struct DMConversation: Identifiable, Sendable, Hashable {
    /// 会话 id（对单人即对方 uid；群聊另有 `gid`）。
    let id: String
    /// 最后一条摘要（HTML fragment）。
    let textHTML: String
    let createdAt: Date?
    /// 服务端给的未读数；没有「标记已读」接口，App 层本地记已读。
    var unread: Int
    /// `scheme`（H5 跳转用；群聊 `gid` 也藏在这里）。
    let scheme: String?
    let user: WeiboUser?
    /// 群聊 id（`scheme` 里的 `gid=` 参数），nil 表示单聊。
    let gid: String?
    let previewText: String

    var isGroup: Bool { gid != nil }

    /// `msglist` 一行：id/text/created_at/unread/scheme 在条目顶层，`user`
    /// 是对话对象（群聊则是群主或系统号）。群聊没有单独字段——`gid` 从
    /// `scheme` 拆（`/message/chat?gid=…`）；`userType=2`/`members`
    /// 兜底时 `user.id` 就是群号（COBO 实测）。
    init?(json v: JSONValue?) {
        guard let v, let obj = v.object else { return nil }
        self.user = WeiboUser(json: obj["user"])
        self.id = obj["id"]?.stringValue
            ?? obj["uid"]?.stringValue ?? user?.id ?? ""
        guard !id.isEmpty else { return nil }
        let textHTML = obj["text"]?.stringValue ?? obj["dm"]?["text"]?.stringValue ?? ""
        self.textHTML = textHTML
        self.previewText = HTMLStripper.strip(textHTML)
        self.createdAt = (obj["created_at"]?.stringValue
            ?? obj["dm"]?["created_at"]?.stringValue).flatMap(WeiboDateParser.parse)
        self.unread = obj["unread"]?.intValue ?? obj["unread_count"]?.intValue ?? 0
        let scheme = obj["scheme"]?.stringValue
        self.scheme = scheme
        let userTypeGroup = obj["user"]?.object.map {
            ($0["userType"]?.intValue ?? $0["user_type"]?.intValue) == 2
                || $0["members"] != nil
                || ($0["max_member_count"]?.intValue ?? 0) > 0
        } ?? false
        self.gid = scheme.flatMap(Self.extractGID(from:))
            ?? (userTypeGroup ? user?.id : nil)
    }

    /// `sinaweibo://messagelist?gid=…` / `…&toid=` 里抠 gid。
    private static func extractGID(from scheme: String) -> String? {
        for part in scheme.components(separatedBy: CharacterSet(charactersIn: "?&")) where part.hasPrefix("gid=") {
            let gid = String(part.dropFirst(4))
            return gid.isEmpty ? nil : gid
        }
        return nil
    }
}

/// 聊天页一条消息（`GET /api/chat/list` `data.msgs[]`，**最新在前**）。
struct DMMessage: Identifiable, Sendable, Hashable {
    /// 分页锚点。
    let id: String
    let textHTML: String
    let senderID: String?
    let recipientID: String?
    let createdAt: Date?
    /// `media_type`：0 文本，1 图片。
    let mediaType: Int
    /// `dm_type`：9 = 系统提示（居中灰条，不画气泡）。
    let dmType: Int
    /// 图片消息原图（`attachment.original_image.url`，域名
    /// `attachment.api.weibo.com`，**必须带登录 cookie**）。
    let imageURL: String?
    let imageThumbURL: String?
    let plainText: String

    var isSystemNotice: Bool { dmType == 9 }
    var isImage: Bool { mediaType == 1 }

    /// `uid` = 当前登录用户；用来定气泡左右。
    func isOutgoing(ownUID: String?) -> Bool {
        senderID != nil && senderID == ownUID
    }

    init?(json v: JSONValue?) {
        guard let v, let obj = v.object else { return nil }
        guard let id = obj["idstr"]?.stringValue ?? obj["id"]?.stringValue,
              !id.isEmpty else { return nil }
        self.id = id
        let textHTML = obj["text"]?.stringValue ?? ""
        self.textHTML = textHTML
        self.plainText = HTMLStripper.strip(textHTML)
        self.senderID = obj["sender_id"]?.stringValue
        self.recipientID = obj["recipient_id"]?.stringValue
        self.createdAt = obj["created_at"]?.stringValue.flatMap(WeiboDateParser.parse)
        self.mediaType = obj["media_type"]?.intValue ?? 0
        self.dmType = obj["dm_type"]?.intValue ?? 0
        let att = obj["attachment"]
        self.imageURL = att?["original_image"]?["url"]?.stringValue
            ?? att?["original_pic"]?.stringValue
        // `attachment.thumbnail` 是对象 {url,w,h}，不是字符串。
        self.imageThumbURL = att?["thumbnail"]?["url"]?.stringValue
    }
}

// MARK: - 通知（§18.1 屏 14 四段）

/// 消息中心一行。前三段对应桌面端 `/ajax/*`；提到我的 = 微博与评论两个
/// 接口的合并流。
enum NotificationKind: String, Sendable, CaseIterable, Hashable {
    /// 收到的评论（`/ajax/message/cmt`）。
    case comment
    /// @我的微博（`/ajax/statuses/mentions`）。
    case mentionPost
    /// @我的评论（`/ajax/comments/mentions`）。
    case mentionComment
    /// 赞（`/ajax/message/attitudes`）。
    case like
    /// 系统通知（`/ajax/message/messagebox`，REVIEW：端点未经真机核验）。
    case notice

    /// 屏 14 的「提到我的」段=合并 mentionPost + mentionComment。
    var isMention: Bool { self == .mentionPost || self == .mentionComment }
}

struct WeiboNotification: Identifiable, Sendable, Hashable {
    let id: String
    let kind: NotificationKind
    let user: WeiboUser?
    let createdAt: Date?
    /// 摘要文本（HTML；评论正文 / 通知文本）。
    let textHTML: String
    /// 行为标签：赞段区分「赞了你的微博 / 赞了你的评论」。
    let actionLabel: String
    /// 回复目标原句（`reply_comment`）。
    let replyTextHTML: String
    /// 落点微博（可点进详情）；通知段常 nil。
    let targetPost: WeiboPost?
    /// 落点评论 id（`comments/reply` 用）。
    let commentID: String?
    /// 条目自身的赞数/已赞态（评论、赞段用）。
    let likeCount: Int
    let liked: Bool
    let summary: String

    /// 一个桌面 `/ajax/*` 通知条目（COBO 解析口径）：
    /// - `mentionPost`：条目本身就是 status（statuses 数组）。
    /// - 评论系：`status` 是落点微博，`reply_comment` 是被回复的原评论。
    /// - 赞：`comment` 存在 = 赞的评论（其 `status` 是落点微博），否则赞的微博。
    init?(json v: JSONValue?, kind: NotificationKind) {
        guard let obj = v?.object else { return nil }
        self.kind = kind
        self.user = WeiboUser(json: obj["user"])
        self.createdAt = obj["created_at"]?.stringValue.flatMap(WeiboDateParser.parse)

        let id = obj["idstr"]?.stringValue ?? obj["id"]?.stringValue
        let comment = obj["comment"]
        let reply = obj["reply_comment"] ?? obj["reply"]
        let statusObj = comment?["status"] ?? obj["status"]

        let resolvedActionLabel: String
        let resolvedTextHTML: String
        switch kind {
        case .like:
            resolvedActionLabel = comment != nil ? "赞了你的评论" : "赞了你的微博"
            resolvedTextHTML = ""
            self.replyTextHTML = comment?["text"]?.stringValue
                ?? comment?["text_raw"]?.stringValue ?? ""
            self.targetPost = WeiboPost(json: statusObj)
            self.commentID = comment?["idstr"]?.stringValue ?? comment?["id"]?.stringValue
        case .mentionPost:
            resolvedActionLabel = "提到了你"
            resolvedTextHTML = obj["text"]?.stringValue ?? obj["text_raw"]?.stringValue ?? ""
            self.replyTextHTML = ""
            self.targetPost = WeiboPost(json: .object(obj)) // 条目本身就是微博
            self.commentID = nil
        case .comment, .mentionComment, .notice:
            if kind == .mentionComment {
                resolvedActionLabel = "在评论中提到了你"
            } else if kind == .notice {
                resolvedActionLabel = obj["title"]?.stringValue ?? "通知"
            } else {
                resolvedActionLabel = reply != nil ? "回复了你的评论" : "评论了你的微博"
            }
            resolvedTextHTML = obj["text"]?.stringValue ?? obj["text_raw"]?.stringValue ?? ""
            self.replyTextHTML = reply?["text"]?.stringValue
                ?? reply?["text_raw"]?.stringValue ?? ""
            self.targetPost = WeiboPost(json: statusObj)
            self.commentID = obj["idstr"]?.stringValue ?? obj["id"]?.stringValue
        }
        self.actionLabel = resolvedActionLabel
        self.textHTML = resolvedTextHTML
        let stripped = HTMLStripper.strip(resolvedTextHTML)
        self.summary = stripped.isEmpty ? resolvedActionLabel : stripped

        if let id, !id.isEmpty {
            self.id = "\(kind.rawValue)-\(id)"
        } else {
            self.id = "\(kind.rawValue)-\(createdAt?.timeIntervalSince1970 ?? 0)-\(stripped.hashValue)"
        }
        self.likeCount = obj["like_counts"]?.intValue ?? obj["like_count"]?.intValue ?? 0
        self.liked = obj["attitudes_status"]?.boolValue
            ?? obj["like_status"]?.boolValue ?? obj["liked"]?.boolValue ?? false

        // 全空行直接丢（deleted/私密内容的占位）。
        if user == nil && targetPost == nil && textHTML.isEmpty && replyTextHTML.isEmpty {
            return nil
        }
    }
}

/// 消息中心的未读数（`remind` 系；键即接口字段名）。
struct UnreadCounts: Sendable, Hashable {
    var comment = 0
    var mentionPost = 0
    var mentionComment = 0
    var like = 0
    var notice = 0
    var dm = 0
    var follower = 0

    /// 屏 14 四段之外还要算私信入口未读——nav 角标是总和。
    var navBadge: Int { comment + mentionPost + mentionComment + like + notice + dm }

    init() {}

    /// 宽容解析：`{status,follower,cmt,dm,mention_status,mention_cmt,
    /// notice,…}` 任一子集都能进来，键缺失即 0。
    init(json v: JSONValue?) {
        guard let obj = v?.object else { return }
        comment = obj["cmt"]?.intValue ?? obj["comments"]?.intValue ?? 0
        mentionPost = obj["mention_status"]?.intValue ?? obj["at"]?.intValue ?? 0
        mentionComment = obj["mention_cmt"]?.intValue ?? 0
        like = obj["attitude"]?.intValue ?? obj["like"]?.intValue ?? 0
        notice = obj["notice"]?.intValue ?? obj["msgbox"]?.intValue ?? 0
        dm = obj["dm"]?.intValue ?? 0
        follower = obj["follower"]?.intValue ?? 0
    }
}
