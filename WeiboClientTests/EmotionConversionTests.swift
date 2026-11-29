import UIKit
import Foundation
import Testing
@testable import WeiboClient

/// v1.8c 表情行内小图转换测试（WLRichTextConversion.replaceEmotions）。
/// 覆盖三态：有词有图 → NSTextAttachment 行内图（无 .link、bounds 合规）；
/// 有词无图 → 原文灰字保留（不留白洞）；无此词 → 原文原样。另测链接
/// range 内的 `[x]` 不替换（链接优先防御）。
///
/// EmotionStore.shared 是全局可变单例——整串测试挂 .serialized 并逐个
/// _testReset 复原，防测试互染。
@Suite(.serialized)
struct EmotionConversionTests {

    private static func onePixelImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    /// 找转换结果里的第一个 NSTextAttachment，返回（附件, NSRange）。
    private static func firstAttachment(
        in ns: NSAttributedString
    ) -> (NSTextAttachment, NSRange)? {
        var found: (NSTextAttachment, NSRange)?
        ns.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: ns.length), options: []
        ) { value, range, stop in
            if let attachment = value as? NSTextAttachment {
                found = (attachment, range)
                stop.pointee = true
            }
        }
        return found
    }

    /// 有词有图：`[允悲]` 换成行内小图 attachment——原文本消失、附件在位、
    /// bounds = 字号×1.2 且 y=-2（下偏 2pt），附件 range 不带 .link（表情
    /// 不参与点击，点上去算点在正文上）。
    @Test
    func emotionWithImageBecomesAttachment() throws {
        EmotionStore.shared._testReset()
        defer { EmotionStore.shared._testReset() }
        EmotionStore.shared._testInject(phrase: "允悲", image: Self.onePixelImage())

        let source = WLText.attributed(from: "笑死[允悲]真的绝了")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)

        #expect(!converted.string.contains("[允悲]"))
        let (attachment, range) = try #require(Self.firstAttachment(in: converted))
        #expect(attachment.image != nil)
        #expect(attachment.bounds.width == 15 * 1.2)
        #expect(attachment.bounds.height == 15 * 1.2)
        #expect(attachment.bounds.origin.y == -2)
        // 附件字形不得带 .link——命中按非链接字符走 onTextTap
        #expect(converted.attribute(.link, at: range.location, effectiveRange: nil) == nil)
    }

    /// 有词无图（表里有 phrase 但图未加载）：原文 `[doge]` 原样保留——
    /// 加载中也不留白洞，图到后由通知触发重转换。
    @Test
    func emotionPhraseWithoutImageStaysText() {
        EmotionStore.shared._testReset()
        defer { EmotionStore.shared._testReset() }
        EmotionStore.shared._testInject(phrase: "doge", image: nil)

        let source = WLText.attributed(from: "围观[doge]吃瓜")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)

        #expect(converted.string.contains("[doge]"))
        #expect(Self.firstAttachment(in: converted) == nil)
    }

    /// 词表外的码（spec §32.2）：剥括号只留词、染 t2 灰——方括号是语法残渣。
    /// 空词 `[]` 原样不吃；链接 range 内的未知码同样不剥（链接优先）。
    @Test
    func unknownPhraseStrippedToGrayWord() {
        EmotionStore.shared._testReset()
        defer { EmotionStore.shared._testReset() }

        let source = WLText.attributed(from: "这个[不存在]词")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)

        // 括号消失、词留下，前后文不断
        #expect(!converted.string.contains("[不存在]"))
        #expect(converted.string.contains("这个不存在词"))
        #expect(Self.firstAttachment(in: converted) == nil)
        // 词染灰（非 nil foregroundColor，且与正文默认色不同源——直接验色值在位即可）
        let ns = converted.string as NSString
        let wordRange = ns.range(of: "不存在")
        #expect(wordRange.location != NSNotFound)
        let color = converted.attribute(.foregroundColor, at: wordRange.location, effectiveRange: nil) as? UIColor
        #expect(color != nil)
        // 该 range 不带 .link（剥括号产物不参与点击）
        #expect(converted.attribute(.link, at: wordRange.location, effectiveRange: nil) == nil)
    }

    /// 空词 [] 原样保留（spec §32.2 边界——不吃掉）。
    @Test
    func emptyBracketsUntouched() {
        EmotionStore.shared._testReset()
        defer { EmotionStore.shared._testReset() }

        let source = WLText.attributed(from: "空括号[]还在")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        #expect(converted.string.contains("[]"))
    }

    /// 用户手打的非表情括号 [123]：词表没有同样剥括号显示灰色（spec §32.2
    /// 接受的边界——官方客户端对未知码同一处理）。
    @Test
    func userTypedNumericBracketsStripped() {
        EmotionStore.shared._testReset()
        defer { EmotionStore.shared._testReset() }

        let source = WLText.attributed(from: "参考[123]文献")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)
        #expect(!converted.string.contains("[123]"))
        #expect(converted.string.contains("参考123文献"))
    }

    /// 链接优先防御：`[x]` 落在 .link 覆盖 range 内不替换。
    @Test
    func emotionInsideLinkRangeNotReplaced() {
        EmotionStore.shared._testReset()
        defer { EmotionStore.shared._testReset() }
        EmotionStore.shared._testInject(phrase: "允悲", image: Self.onePixelImage())

        // 手工构造：整串挂 .link（模拟锚点段里的表情码）
        var linked = AttributedString("看图[允悲]链接")
        linked.link = URL(string: "https://t.cn/A6xyz")
        var plain = AttributedString("尾巴")
        plain.foregroundColor = .red
        linked.append(plain)

        let converted = WLRichTextConversion.convert(linked, fontSize: 15, lineSpacing: 2)
        #expect(converted.string.contains("[允悲]"))
        #expect(Self.firstAttachment(in: converted) == nil)

        // 对照：同一串不挂 .link 时正常替换（注入仍在，无需重置）
        var unlinked = AttributedString("看图[允悲]链接")
        unlinked.foregroundColor = .red
        let convertedPlain = WLRichTextConversion.convert(unlinked, fontSize: 15, lineSpacing: 2)
        #expect(!convertedPlain.string.contains("[允悲]"))
        #expect(Self.firstAttachment(in: convertedPlain) != nil)
    }

    /// 多个表情 + 普通文本混排：两个都换图，range 互不串位（从后往前替换）。
    @Test
    func multipleEmotionsInOneString() throws {
        EmotionStore.shared._testReset()
        defer { EmotionStore.shared._testReset() }
        EmotionStore.shared._testInject(phrase: "允悲", image: Self.onePixelImage())
        EmotionStore.shared._testInject(phrase: "doge", image: Self.onePixelImage())

        let source = WLText.attributed(from: "前[允悲]中[doge]后")
        let converted = WLRichTextConversion.convert(source, fontSize: 15, lineSpacing: 2)

        #expect(!converted.string.contains("[允悲]"))
        #expect(!converted.string.contains("[doge]"))
        #expect(converted.string.contains("前"))
        #expect(converted.string.contains("中"))
        #expect(converted.string.contains("后"))
        var count = 0
        converted.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: converted.length), options: []
        ) { value, _, _ in
            if value is NSTextAttachment { count += 1 }
        }
        #expect(count == 2)
    }
}
