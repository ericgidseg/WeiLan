import Foundation
import SwiftUI

// MARK: - 时间格式（spec §15）

@MainActor
enum WLTime {
    /// 信息流/引用卡头区：`刚刚 / x分钟前 / x小时前 / 昨天 HH:mm / M月d日 / yyyy年M月d日`。
    static func relative(_ date: Date) -> String {
        let now = Date()
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60))分钟前" }
        if seconds < 86400 { return "\(Int(seconds / 3600))小时前" }
        let calendar = Calendar.current
        if calendar.isDateInYesterday(date) {
            return yesterdayFormatter.string(from: date)
        } else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return monthDayFormatter.string(from: date)
        } else {
            return yearMonthDayFormatter.string(from: date)
        }
    }

    /// 紧凑日期：当年 `11月25日`，跨年 `2025年11月25日`（评论与引用卡元信息用）。
    static func monthDay(_ date: Date) -> String {
        Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
            ? monthDayFormatter.string(from: date)
            : yearMonthDayFormatter.string(from: date)
    }

    /// 信息流/引用卡元信息行：`11月25日  微博视频号`（详情页带完整时间）。
    static func feedMeta(date: Date?, source: String?, isDetail: Bool = false) -> String {
        var parts: [String] = []
        if let date {
            parts.append(isDetail ? full(date) : relative(date))
        }
        if let source {
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                parts.append(trimmed)
            }
        }
        return parts.joined(separator: "  ")
    }

    /// 详情页：`2026-11-24 14:32`。
    static func full(_ date: Date) -> String {
        fullFormatter.string(from: date)
    }

    /// 评论元信息行：当年 `11月25日`（当日可由调用方选用 relative/monthDay），跨年 `yyyy年M月d日`。
    static func comment(_ date: Date) -> String {
        monthDay(date)
    }

    /// 聊天页时间分隔行：`HH:mm`（spec §18.3）。
    static func hhmm(_ date: Date) -> String {
        hhmmFormatter.string(from: date)
    }

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = format
        return formatter
    }

    // 独立静态格式化器：避免每次调用改写 dateFormat 触发 ICU 模板重编译。
    private static let yesterdayFormatter = makeFormatter("昨天 HH:mm")
    private static let monthDayFormatter = makeFormatter("M月d日")
    private static let yearMonthDayFormatter = makeFormatter("yyyy年M月d日")
    private static let fullFormatter = makeFormatter("yyyy-MM-dd HH:mm")
    private static let hhmmFormatter = makeFormatter("HH:mm")
}

// MARK: - 微博正文富文本（spec §6 / §15）

/// `textHTML` 解出 `Text`：`<a>` 锚点、`#话题#`、`@用户`、裸链接染 accent；
/// `[表情]` 染 t2（一期不下表情图）；`<br>` 换行、实体解出。
///
/// 锚点规则：`<a href="…">显示文本</a>` 整段 accent（超话/用户主页都是），
/// 并按 href 形状挂 `.link`（分类表见 linkURL(for:)）：/n/ /u/ 翻
/// weilan:// 深链、sinaimg 直链与 t.cn 等外站链原样保留，由
/// WeilanNavStack 的 OpenURLAction 分发（查看器/Safari 页/系统浏览器）。
/// 抽不出可用 href 的锚点保持只染色不可点。

/// 「这段是 accent 链接/话题/@」标记——聊天气泡我侧要把 accent run
/// 重刷成白字下划线（spec §18.3），不能按色值猜（t1/t2 也带色）。
enum WLAccentRunAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "weilan.accentRun"
}

enum WLText {

    private final class CachedAttributed: NSObject {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    /// HTML → AttributedString 内存缓存（值类型副本，线程安全，消除滚动重渲时重复解析 HTML 与 4 趟正则）。
    private nonisolated(unsafe) static let cache: NSCache<NSString, CachedAttributed> = {
        let c = NSCache<NSString, CachedAttributed>()
        c.countLimit = 256
        return c
    }()

    static func attributed(from sourceHTML: String) -> AttributedString {
        if sourceHTML.isEmpty { return AttributedString() }
        let key = sourceHTML as NSString
        if let hit = cache.object(forKey: key) {
            return hit.value
        }
        let built = buildAttributed(from: sourceHTML)
        cache.setObject(CachedAttributed(built), forKey: key)
        return built
    }

    /// 卡片安全截断：按近似全角视觉宽度截断富文本，保留 run/链接/色彩且不劈开 `[表情]`，
    /// 截断或 `forceEllipsis` 时在尾部追加 `...`（次级灰）+ `suffix`（微澜蓝，如「原文」/「全文」）。
    static func truncated(
        _ source: AttributedString,
        maxUnits: Double,
        forceEllipsis: Bool,
        suffix: String
    ) -> (text: AttributedString, wasTruncated: Bool) {
        let chars = source.characters
        guard !chars.isEmpty else { return (source, false) }

        var units: Double = 0
        var cutIndex: AttributedString.Index? = nil
        var insideBracket = false
        var lastSafeIndex = chars.startIndex

        var idx = chars.startIndex
        while idx < chars.endIndex {
            let ch = chars[idx]
            if ch == "[" {
                insideBracket = true
            }
            let step: Double
            if ch == "\n" {
                step = 18
            } else if ch.isASCII {
                step = 0.56
            } else {
                step = 1.0
            }
            if units + step > maxUnits {
                cutIndex = (insideBracket && lastSafeIndex > chars.startIndex) ? lastSafeIndex : idx
                break
            }
            units += step
            idx = chars.index(after: idx)
            if ch == "]" {
                insideBracket = false
            }
            if !insideBracket {
                lastSafeIndex = idx
            }
        }

        guard cutIndex != nil || forceEllipsis else {
            return (source, false)
        }

        var prefix: AttributedString
        if let cut = cutIndex, cut > chars.startIndex {
            prefix = AttributedString(source[..<cut])
        } else {
            prefix = source
        }

        let trimSet: Set<Character> = [" ", "\t", "\n", "\r", ".", "…", "。", "，", ",", "、", "：", ":"]
        while let last = prefix.characters.last, trimSet.contains(last) {
            let prev = prefix.characters.index(before: prefix.characters.endIndex)
            guard prev > prefix.characters.startIndex else { break }
            prefix = AttributedString(prefix[..<prev])
        }

        var dots = AttributedString("...")
        dots.foregroundColor = Color.wl.t2
        var cue = AttributedString(suffix)
        cue.foregroundColor = Color.wl.accent

        prefix.append(dots)
        prefix.append(cue)
        return (prefix, true)
    }

    private static func buildAttributed(from sourceHTML: String) -> AttributedString {
        let html = stripExpansionAnchor(sourceHTML)
        var result = AttributedString()
        var index = html.startIndex

        while index < html.endIndex {
            let ch = html[index]
            if ch == "<", let tagEnd = html[index...].firstIndex(of: ">") {
                let rawTag = String(html[html.index(after: index)..<tagEnd])
                let tagName = rawTag.drop(while: { $0 == "/" || $0 == " " })
                    .prefix(while: { $0.isLetter }).lowercased()

                if tagName == "br" {
                    result.append(AttributedString("\n"))
                } else if tagName == "img", let alt = extractAttribute("alt", from: rawTag) {
                    let start = result.endIndex
                    result.append(AttributedString(alt))
                    styleEmoji(in: &result, from: start)
                } else if tagName == "a" && !rawTag.hasPrefix("/") {
                    let anchorStart = result.endIndex
                    let href = extractAttribute("href", from: rawTag)
                    index = html.index(after: tagEnd)
                    consumeAnchorBody(html, &index, into: &result)
                    applyAnchor(in: &result, from: anchorStart, href: href)
                    continue
                }
                index = html.index(after: tagEnd)
            } else if ch == "&" {
                let (decoded, next) = decodeEntity(in: html, from: index)
                if let decoded {
                    result.append(plainSegment(decoded))
                    index = next
                } else {
                    result.append(plainSegment("&"))
                    index = html.index(after: index)
                }
            } else {
                // 连续普通字符一批吞掉
                var end = index
                while end < html.endIndex, html[end] != "<", html[end] != "&" {
                    end = html.index(after: end)
                }
                result.append(styled(plain: String(html[index..<end])))
                index = end
            }
        }
        return result
    }

    /// 普通文本段：t1 底色 + pattern 染色（URL / #话题# / @用户 / [表情]）。
    /// 剥掉源文本自带的「展开全文」尾巴。m.weibo.cn 给截断微博的 textHTML
    /// 尾部塞 `<a href="/statuses/xxx">全文</a>`（或「展开」/「展开全文」），
    /// 我们的 UI 自己处理全文跳转——留着它就和 appended 的「 全文」撞成
    /// 「全文 全文」（yahaha 真机案）。只剥末尾这一条，不动正文里的链接。
    private static let expansionEndRegex = try! NSRegularExpression(pattern: #"</a>\s*$"#)
    private static let expansionOpenRegex = try! NSRegularExpression(
        pattern: #"<a\s[^>]*>(?:\s*(?:全文|展开|展开全文))\s*$"#
    )
    private static let wholeTopicRegex = try! NSRegularExpression(pattern: #"^#[^#\s]{1,30}#$"#)

    private static func stripExpansionAnchor(_ html: String) -> String {
        guard html.contains("</a>") else { return html }
        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        guard let endMatch = expansionEndRegex.firstMatch(in: html, range: fullRange) else {
            return html
        }
        let headRange = NSRange(location: 0, length: endMatch.range.location)
        guard let openMatch = expansionOpenRegex.firstMatch(in: html, range: headRange),
              let cut = Range(openMatch.range, in: html) else {
            return html
        }
        return String(html[..<cut.lowerBound])
    }

    static func styled(plain: String) -> AttributedString {
        var attributed = AttributedString(plain)
        attributed.foregroundColor = Color.wl.t1
        applyPatterns(to: &attributed)
        return attributed
    }

    /// 不带 pattern 染色的 t1 小段（实体解码、转义字面量用）。
    private static func plainSegment(_ s: String) -> AttributedString {
        var attributed = AttributedString(s)
        attributed.foregroundColor = Color.wl.t1
        return attributed
    }

    /// 吞 `<a>` 的正文直到 `</a>`：纯文本输出到 result（含 br/img/实体）。
    private static func consumeAnchorBody(
        _ html: String, _ index: inout String.Index, into result: inout AttributedString
    ) {
        while index < html.endIndex {
            if html[index] == "<",
               let tagEnd = html[index...].firstIndex(of: ">") {
                let rawTag = html[html.index(after: index)..<tagEnd]
                let tagName = rawTag.drop(while: { $0 == "/" || $0 == " " })
                    .prefix(while: { $0.isLetter }).lowercased()
                if rawTag.hasPrefix("/"), tagName == "a" {
                    index = html.index(after: tagEnd)
                    return
                }
                if tagName == "br" {
                    result.append(AttributedString("\n"))
                }
                index = html.index(after: tagEnd)
            } else if html[index] == "&" {
                let (decoded, next) = decodeEntity(in: html, from: index)
                if let decoded {
                    result.append(plainSegment(decoded))
                    index = next
                } else {
                    result.append(plainSegment("&"))
                    index = html.index(after: index)
                }
            } else {
                var end = index
                while end < html.endIndex, html[end] != "<", html[end] != "&" {
                    end = html.index(after: end)
                }
                result.append(plainSegment(String(html[index..<end])))
                index = end
            }
        }
    }

    /// 锚点整段 accent——微博的 a 标签本来就全是链接（超话/@/网页链接）。
    /// 有 href 再挂 `.link`（分类见 linkURL(for:)）；吞完正文统一补色补链，
    /// 顺序无所谓——同一 span 上两种属性互不覆盖。
    /// v1.8c 例外：锚点可见文本整体是 `#话题#` 形态时**无视 href 形状**
    /// 强制挂 weilan://topic/ 深链（产品规格：话题永远进应用内搜索，
    /// 服务端给的 s.weibo.com 跳转链不许落进 Safari）。
    static func applyAnchor(in result: inout AttributedString, from start: AttributedString.Index,
                            href: String? = nil) {
        result[start...].foregroundColor = Color.wl.accent
        result[start...][WLAccentRunAttribute.self] = true
        if let term = topicTerm(in: result, from: start) {
            result[start...].link = WLDeepLink.topicURL(term)
            return
        }
        if let href, let url = linkURL(for: href) {
            result[start...].link = url
        }
    }

    /// 锚点正文整体匹配 `^#[^#\s]{1,30}#$` 时返回去两端 # 的词条，否则 nil。
    private static func topicTerm(in result: AttributedString,
                                  from start: AttributedString.Index) -> String? {
        let text = String(result[start...].characters)
        guard text.hasPrefix("#"), text.hasSuffix("#"), text.count >= 3 else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard wholeTopicRegex.firstMatch(in: text, range: range) != nil else { return nil }
        return String(text.dropFirst().dropLast())
    }

    /// 锚点 href → 链接目标（分类与可见文本无关，只看 URL 形状）：
    ///
    ///   href 形状                                   → .link
    ///   ─────────────────────────────────────────────┬────────────────────────────
    ///   `/n/名字`（任意 weibo.com/m.weibo.cn 拼法，
    ///   含无 host 裸相对路径）                        → weilan://user/<名字>
    ///   `/u/<数字uid>`（同上）                        → weilan://uid/<uid>
    ///   *.sinaimg.cn（wx1-4 等任意子域，http→https，
    ///   `//wx1…` 协议相对补 https:）                  → https 直链原样（进查看器）
    ///   其余绝对 http(s)（t.cn 短链等）               → 原样（进 Safari 页）
    ///   其他相对路径                                  → 对 https://m.weibo.cn 解析
    ///   非 http(s) scheme / 空串 / 解析不出           → nil（保持只染色不可点）
    static func linkURL(for href: String) -> URL? {
        var raw = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        // `//wx1.sinaimg.cn/…` 协议相对：补 https 再按绝对 URL 分类
        if raw.hasPrefix("//") { raw = "https:" + raw }
        // /n/ 与 /u/ 用户链直译 weilan:// 深链（nick/uid 与深链约定一致）
        if let deepLink = userLinkDeepLink(raw) { return deepLink }

        if let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            if url.host?.lowercased().hasSuffix("sinaimg.cn") == true {
                // sinaimg 直链一律 https（ATS）；查看器按这条 URL 直接取图
                if scheme == "http" {
                    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
                    components?.scheme = "https"
                    return components?.url ?? url
                }
                return url
            }
            return url
        }
        // 非 http(s) 绝对 scheme（sinaweibo://、javascript: 等）不接
        if raw.contains(":") { return nil }
        // 兜底：其余相对路径按 m.weibo.cn 解析（base 带尾斜杠，RFC 3986 合并）
        let base = URL(string: "https://m.weibo.cn/")!
        guard let url = URL(string: raw, relativeTo: base)?.absoluteURL else { return nil }
        return url
    }

    /// `/n/名字` / `/u/数字uid` → weilan:// 深链；host 不限拼法
    /// （weibo.com / www.weibo.com / m.weibo.cn，http/https 皆可），无 host
    /// 的裸相对路径也算。域名不匹配（如 example.com/n/x）返回 nil 交普通链处理。
    /// 手拆字符串不借 URLComponents.path——它是否顺手做百分号解码随系统
    /// 版本漂过，path(percentEncoded:) 明语义更稳，这里索性全程不猜。
    private static func userLinkDeepLink(_ raw: String) -> URL? {
        var rest = Substring(raw)
        if let schemeEnd = raw.range(of: "://") {
            // 绝对 URL：先核 host，不是微博域直接出局
            let afterScheme = raw[schemeEnd.upperBound...]
            let hostEnd = afterScheme.firstIndex(of: "/") ?? afterScheme.endIndex
            let host = afterScheme[..<hostEnd].lowercased()
            guard host == "weibo.com" || host == "www.weibo.com" || host == "m.weibo.cn" else {
                return nil
            }
            rest = afterScheme[hostEnd...]
        } else {
            guard rest.hasPrefix("/") else { return nil }
        }
        // 切掉 query/fragment 后按 / 拆段，只认第一段是 n/u 的两段式
        if let cut = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            rest = rest[..<cut]
        }
        let segments = rest.split(separator: "/", omittingEmptySubsequences: true)
        guard segments.count >= 2 else { return nil }
        // href 里的 nick 常带百分号编码，先解回原文——mentionURL 的
        // appendingPathComponent 会自己重新编码，不先解就成双重编码。
        let value = String(segments[1]).removingPercentEncoding ?? String(segments[1])
        guard !value.isEmpty else { return nil }
        switch segments[0] {
        case "n": return WLDeepLink.mentionURL(value)
        case "u":
            guard value.allSatisfy(\.isNumber) else { return nil }
            return WLDeepLink.uidURL(value)
        default: return nil
        }
    }

    // MARK: - Pattern 染色

    private static func applyPatterns(to attributed: inout AttributedString) {
        let plain = String(attributed.characters)
        let nsRange = NSRange(plain.startIndex..., in: plain)

        for regex in [Self.urlRegex, Self.topicRegex, Self.mentionRegex] {
            for match in regex.matches(in: plain, range: nsRange) {
                guard let range = Range(match.range, in: plain) else { continue }
                let lower = AttributedString.Index(range.lowerBound, within: attributed)
                let upper = AttributedString.Index(range.upperBound, within: attributed)
                guard let lower, let upper else { continue }
                attributed[lower..<upper].foregroundColor = Color.wl.accent
                attributed[lower..<upper][WLAccentRunAttribute.self] = true
                // @用户 挂 weilan://user 深链 → 昵称解主页；#话题# 挂
                // weilan://topic 深链 → 应用内搜索预填直出（v1.8c）。
                // URL 只染色不挂链（保持现状）。
                if regex == Self.mentionRegex {
                    let name = String(plain[range].dropFirst())
                    if !name.isEmpty {
                        attributed[lower..<upper].link = WLDeepLink.mentionURL(name)
                    }
                } else if regex == Self.topicRegex {
                    let term = String(plain[range].dropFirst().dropLast())
                    if !term.isEmpty {
                        attributed[lower..<upper].link = WLDeepLink.topicURL(term)
                    }
                }
            }
        }
        for match in Self.emojiRegex.matches(in: plain, range: nsRange) {
            guard let range = Range(match.range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed)
            else { continue }
            attributed[lower..<upper].foregroundColor = Color.wl.t2
        }
    }

    /// [表情] 染 t2（从 <img alt> 落下来的已经是 [doge] 形式）
    private static func styleEmoji(in result: inout AttributedString, from start: AttributedString.Index) {
        result[start...].foregroundColor = Color.wl.t2
    }

    // URL：微博短链/长链
    private static let urlRegex = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"\u4E00-\u9FFF，。；！？、）】」』]+"#
    )
    // #话题# / #超话#：不含 # 的 1...30 字
    private static let topicRegex = try! NSRegularExpression(
        pattern: #"#[^#\s]{1,30}#"#
    )
    // @用户：微博名字允许中英文/数字/下划线/中横线
    private static let mentionRegex = try! NSRegularExpression(
        pattern: #"@[\w\-\u4E00-\u9FFF]{1,30}"#
    )
    // [表情名]（internal：WLRichTextConversion 表情替换同款复用）
    static let emojiRegex = try! NSRegularExpression(
        pattern: #"\[[^\[\]\s]{1,8}\]"#
    )

    // MARK: - 实体 / 属性

    /// 从 `<a href="…">` / `<img alt="…">` 这类 tag body 里捞属性值。
    ///
    /// `range(of:)` 的上界落在**引号之后**，`rest` 从值本身开始——引号取自
    /// marker 末尾（`"` 或 `'`），收尾找同一只引号。早前版本误把引号也切进
    /// `rest`，`firstIndex` 立刻命中导致永远返回空串；后来又一版错把值的
    /// 首字符当引号、`dropFirst` 丢首字——`/n/昵称` 抠出 `n`、绝对 URL 直接
    /// 抠不出（拿它接 href 时全锚点断链，连 <img alt> 表情也整段消失）。
    /// 属性名前还要求边界字符，避免 `data-alt` 这类前缀误中 `alt`。
    static func extractAttribute(_ name: String, from tagBody: String) -> String? {
        for marker in ["\(name)=\"", "\(name)='"] {
            // 前缀误中（`data-href` 撞 `href`）时跳过后继续往尾巴扫——
            // 微博偶发同一标签里 data-href 在前、真 href 在后，一次命中
            // 就放弃会把真属性也一起丢了。
            var scan = tagBody.startIndex
            while scan < tagBody.endIndex,
                  let start = tagBody.range(of: marker, options: .caseInsensitive,
                                            range: scan..<tagBody.endIndex) {
                var boundaryOK = true
                if start.lowerBound > tagBody.startIndex {
                    let before = tagBody[tagBody.index(before: start.lowerBound)]
                    boundaryOK = !(before.isLetter || before.isNumber
                        || before == "-" || before == "_" || before == ":")
                }
                if boundaryOK {
                    let quote = marker.last!
                    let value = tagBody[start.upperBound...]
                    if let end = value.firstIndex(of: quote) {
                        return String(value[..<end])
                    }
                }
                scan = start.upperBound
            }
        }
        return nil
    }

    /// `&name;` / `&#123;` / `&#x1F600;`。与 HTMLStripper 同一套规则。
    private static func decodeEntity(
        in s: String, from amp: String.Index
    ) -> (String?, String.Index) {
        var cursor = s.index(after: amp)
        var code = ""
        while cursor < s.endIndex, code.count <= 10 {
            let ch = s[cursor]
            if ch == ";" {
                guard !code.isEmpty, let decoded = lookup(code) else {
                    return (nil, s.index(after: amp))
                }
                return (decoded, s.index(after: cursor))
            }
            guard ch.isLetter || ch.isNumber || ch == "#" else {
                return (nil, s.index(after: amp))
            }
            code.append(ch)
            cursor = s.index(after: cursor)
        }
        return (nil, s.index(after: amp))
    }

    private static func lookup(_ code: String) -> String? {
        if code.hasPrefix("#x") || code.hasPrefix("#X"),
           let v = UInt32(code.dropFirst(2), radix: 16) {
            return UnicodeScalar(v).map { String(Character($0)) }
        }
        if code.hasPrefix("#"), let v = UInt32(code.dropFirst()) {
            return UnicodeScalar(v).map { String(Character($0)) }
        }
        return entities[code.lowercased()]
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "hellip": "…", "mdash": "—", "ndash": "–",
        "middot": "·", "laquo": "«", "raquo": "»", "ldquo": "“",
        "rdquo": "”", "lsquo": "‘", "rsquo": "’", "times": "×",
        "divide": "÷", "copy": "©", "reg": "®", "trade": "™",
        "hearts": "♥", "spades": "♠", "clubs": "♣", "diams": "♦",
    ]
}


extension Comparable {
    /// 收进闭区间（分段停靠、分页进度吸附共用）。
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
