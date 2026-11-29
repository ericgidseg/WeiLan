import UIKit
import Foundation
import Testing
@testable import WeiboClient

/// WLRichTextConversion 的保真测试（逻辑层；字形命中属 UIKit 行为不进单测）。
/// 覆盖：链接属性/URL 保真且位置正确（UTF-16 对齐，emoji/CJK 混合串）、
/// 非链接字符不带 .link、foregroundColor 桥接存活、字体补缺不覆盖预设
/// UIFont、paragraphStyle 行距/折行注入。
struct WLRichTextTests {

    // MARK: - Helpers

    /// 在转换结果里找等于 probe 的连续段，返回其 NSRange；找不到返回 nil。
    private static func range(of probe: String, in ns: NSAttributedString) -> NSRange? {
        let found = (ns.string as NSString).range(of: probe)
        return found.location == NSNotFound ? nil : found
    }

    /// 整串逐字枚举某属性，返回「每个字符都有该属性」。
    private static func everyCharacterHas(
        _ key: NSAttributedString.Key, in ns: NSAttributedString
    ) -> Bool {
        var all = true
        ns.enumerateAttribute(key, in: NSRange(location: 0, length: ns.length), options: []) { value, range, stop in
            if value == nil {
                all = false
                stop.pointee = true
            }
        }
        return all
    }

    // MARK: - 链接保真

    /// 锚点 .link 转成 NSAttributedString.Key.link，URL 与原 AttributedString 一致。
    @Test
    func linkAttributePreserved() throws {
        let source = WLText.attributed(from: "攻略 <a href=\"https://t.cn/A6xyz\">点这里</a> 自取")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        let range = try #require(Self.range(of: "点这里", in: converted))
        let value = converted.attribute(.link, at: range.location, effectiveRange: nil)
        #expect((value as? URL)?.absoluteString == "https://t.cn/A6xyz")
    }

    /// 非链接字符（正文普通段）不带 .link。
    @Test
    func plainTextHasNoLink() throws {
        let source = WLText.attributed(from: "前段 <a href=\"https://t.cn/x\">链</a> 后段")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        let tail = try #require(Self.range(of: "后段", in: converted))
        #expect(converted.attribute(.link, at: tail.location, effectiveRange: nil) == nil)
        let head = try #require(Self.range(of: "前段", in: converted))
        #expect(converted.attribute(.link, at: head.location, effectiveRange: nil) == nil)
    }

    /// emoji/CJK 混合串里 .link 贴的 UTF-16 位置必须对齐——链接范围精确覆盖
    /// 锚点文本，不漂移到相邻字符（转换逐 run 手抄时按 utf16.count 计长）。
    @Test
    func linkRangeUTF16AlignedWithEmoji() throws {
        let source = WLText.attributed(from: "👍👍测试 <a href=\"https://t.cn/A6xyz\">链接锚</a>尾")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        let probe = try #require(Self.range(of: "链接锚", in: converted))
        // 属性在探测段起点存在，且 effectiveRange 恰好覆盖整段锚文本
        var effective = NSRange()
        let value = converted.attribute(.link, at: probe.location, effectiveRange: &effective)
        #expect((value as? URL)?.absoluteString == "https://t.cn/A6xyz")
        #expect(effective.location == probe.location)
        #expect(effective.length == probe.length)
        // 紧邻的前一个字符（空格）不得带链——错位检测
        let before = probe.location - 1
        #expect(converted.attribute(.link, at: before, effectiveRange: nil) == nil)
    }

    /// 裸文本 @用户 pattern 深链（weilan://）同样保真。
    @Test
    func bareMentionDeepLinkPreserved() throws {
        let source = WLText.attributed(from: "你好 @某人 在吗")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        let range = try #require(Self.range(of: "@某人", in: converted))
        let value = converted.attribute(.link, at: range.location, effectiveRange: nil)
        #expect((value as? URL) == WLDeepLink.mentionURL("某人"))
    }

    // MARK: - 颜色 / 字体 / 段落样式

    /// foregroundColor 桥接存活：链接段与普通段都必须带色（丢了 UITextView
    /// 会按 label 色渲染，深色模式下颜色错档）。
    @Test
    func foregroundColorPreserved() throws {
        let source = WLText.attributed(from: "正文 <a href=\"https://t.cn/x\">链接</a>")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        #expect(Self.everyCharacterHas(.foregroundColor, in: converted))
    }

    /// 字体补缺：每个字符都有 .font，且字号等于传入 fontSize。
    @Test
    func fontFilledEverywhere() throws {
        let source = WLText.attributed(from: "评论正文 14 号")
        let converted = WLRichTextConversion.convert(source, fontSize: 14, lineSpacing: 2)
        #expect(Self.everyCharacterHas(.font, in: converted))
        let font = converted.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        #expect(font?.pointSize == 14)
    }

    /// 预设 UIFont（转发块 `@原作者：` semibold 前缀）不被补缺覆盖。
    @Test
    func presetFontSurvivesFill() throws {
        var source = AttributedString("@原作者：")
        source.foregroundColor = .red
        var container = AttributeContainer()
        container[AttributeScopes.UIKitAttributes.FontAttribute.self] =
            UIFont.systemFont(ofSize: 15, weight: .semibold)
        source.mergeAttributes(container)
        source.append(WLText.attributed(from: "正文内容"))

        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        let prefixFont = try #require(
            converted.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(prefixFont.pointSize == 15)
        // semibold 活下来：字体描述符 traits 带 bold
        let traits = prefixFont.fontDescriptor.symbolicTraits
        #expect(traits.contains(.traitBold))
        // 正文段（无缺省字体者）被补上 15 regular
        let bodyRange = try #require(Self.range(of: "正文", in: converted))
        let bodyFont = try #require(
            converted.attribute(.font, at: bodyRange.location, effectiveRange: nil) as? UIFont)
        #expect(bodyFont.pointSize == 15)
        #expect(!bodyFont.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    /// paragraphStyle 注入：lineSpacing 与 byWordWrapping 按参数落地。
    @Test
    func paragraphStyleInjected() throws {
        let source = WLText.attributed(from: "任意文本")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 3.5)
        let style = try #require(
            converted.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.lineSpacing == 3.5)
        #expect(style.lineBreakMode == .byWordWrapping)
        #expect(Self.everyCharacterHas(.paragraphStyle, in: converted))
    }

    /// 空串/无属性串不崩，转换结果长度守恒。
    @Test
    func conversionLengthRoundTrip() {
        let empty = WLRichTextConversion.convert(AttributedString(""), fontSize: 15, lineSpacing: 2)
        #expect(empty.length == 0)
        let plain = WLRichTextConversion.convert(AttributedString("无属性👍串"), fontSize: 15, lineSpacing: 2)
        #expect(plain.string == "无属性👍串")
    }
}

