import SwiftUI
import UIKit

// MARK: - WLRichText — UIKit 底座的富文本（替代 SwiftUI Text 的链接吞点击方案）

/// 背景（模拟器实证）：SwiftUI `Text` 只要文本里含任何一处 `.link`，整个文本框
/// 都变成命中死区——命中链接走系统路由，命中非链接区什么都不发生且点击不传向
/// 任何祖先/下层手势。评论行「点本体进回复」、转发块「点块进原博」因此全灭。
///
/// 本组件用 `UIViewRepresentable` 包 `UITextView`，按字形精确命中三类点击：
/// 1. 命中链接字符 → `onLinkTap(URL)`（调用方走 openURL 分类路由）。
/// 2. 命中非链接字符（含行内空白字符）→ `onTextTap`（nil 则什么都不做，点击
///    仍被消费——字形区穿透与否由调用方语义决定，见 RetweetQuoteView 头注）。
/// 3. 命中框内文字之外的区域（行尾空白、末行之后的空白）→ `point(inside:)`
///    返回 false，UIKit 命中测试直接跳过本视图，点击自然落到下层容器
///    （评论行回复背景层 / 转发块整容器手势 / ScrollView）。
///
/// 链接交互不走 UITextView 内建路由（isSelectable=false 会一并关掉它），
/// 全部由自加的 UITapGestureRecognizer 按字形属性分发；内建 `shouldInteractWith`
/// 恒返回 false 只是双保险，防止某些系统路径重复触发路由。
struct WLRichText: UIViewRepresentable {
    /// 输入富文本（WLText.attributed 产物：.link/.foregroundColor 已挂在 run 上）。
    var attrString: AttributedString
    /// 正文字号：评论 15、楼中楼 14、转发块随字号档缩放。
    var fontSize: CGFloat = 15
    /// 行距（spec 默认 2；转发块按档位缩放传入）。
    var lineSpacing: CGFloat = 2
    /// 0 = 不限行；>0 截尾（textContainer.maximumNumberOfLines + truncatingTail）。
    var lineLimit: Int = 0
    /// 命中链接字符。nil 时链接命中也不响应（归 textTap 同理 nil 也不响应）。
    var onLinkTap: ((URL) -> Void)? = nil
    /// 命中非链接字符。
    var onTextTap: (() -> Void)? = nil

    func makeUIView(context: Context) -> WLRichTextView {
        let view = WLRichTextView()
        applyContent(to: view)
        return view
    }

    func updateUIView(_ uiView: WLRichTextView, context: Context) {
        applyContent(to: uiView)
    }

    /// 宽度必须跟父容器提案走，不能用 UITextView 的 intrinsicContentSize：
    /// 它的固有宽度是未折行的整行宽，SwiftUI 拿去就会把文本排成一条
    /// 永不折行的长线（首行冲出容器、后面全被截掉——评论实测复现）。
    /// 正确的做法：sizeThatFits 里把 textContainer 宽度钉死在提案宽，
    /// 让 TextKit 按真实宽度排版，再用 usedRect 报高度。
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: WLRichTextView,
        context: Context
    ) -> CGSize? {
        let fallback = uiView.window?.windowScene?.screen.bounds.width ?? 393
        let width = max(proposal.width ?? (fallback - 58), 1)
        return uiView.measuredSize(forWidth: width)
    }

    private func applyContent(to view: WLRichTextView) {
        view.onLinkTap = onLinkTap
        view.onTextTap = onTextTap

        let emotionVersion = EmotionStore.shared.version
        let layoutDirty = view.maximumLines != lineLimit
        let inputsUnchanged =
            view.sourceAttributed == attrString
            && view.sourceFontSize == fontSize
            && view.sourceLineSpacing == lineSpacing
            && view.appliedEmotionVersion == emotionVersion
            && !layoutDirty
        if inputsUnchanged {
            return
        }

        view.sourceAttributed = attrString
        view.sourceFontSize = fontSize
        view.sourceLineSpacing = lineSpacing
        view.appliedEmotionVersion = emotionVersion

        if layoutDirty {
            view.maximumLines = lineLimit
        }
        let result = WLRichTextConversion.convertWithStatus(
            attrString, fontSize: fontSize, lineSpacing: lineSpacing
        )
        view.hasPendingEmotions = result.hasPendingEmotions
        if view.attributedText == nil || !view.attributedText!.isEqual(to: result.text) || layoutDirty {
            view.setRenderedText(result.text)
        }
    }
}

// MARK: - AttributedString → NSAttributedString 转换（逻辑层，可单测）

/// 转换纪律：不赌系统桥接对 SwiftUI 作用域属性（foregroundColor/link）的保真
/// 行为——逐 run 手抄 `.link` 与 `.foregroundColor` 到 NS 属性（重抄无害：
/// 桥接若已带过来，同值覆盖；桥接若丢了，这里补上）。长度按 UTF-16 计
/// （NSAttributedString 的世界），emoji/CJK 混合串的 run 边界必须对齐，
/// 否则链接属性贴错字符——WLRichTextTests 有专测。
enum WLRichTextConversion {

    static func convert(
        _ attributed: AttributedString,
        fontSize: CGFloat,
        lineSpacing: CGFloat
    ) -> NSAttributedString {
        convertWithStatus(attributed, fontSize: fontSize, lineSpacing: lineSpacing).text
    }

    static func convertWithStatus(
        _ attributed: AttributedString,
        fontSize: CGFloat,
        lineSpacing: CGFloat
    ) -> (text: NSAttributedString, hasPendingEmotions: Bool) {
        let ns = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        let fullLength = ns.length
        guard fullLength > 0 else { return (ns, false) }

        // 逐 run 手抄 link / foregroundColor（UTF-16 长度对齐）
        var location = 0
        for run in attributed.runs {
            let length = String(attributed[run.range].characters).utf16.count
            guard length > 0 else { continue }
            let range = NSRange(location: location, length: length)
            if location + length <= fullLength {
                if let url = run.link {
                    ns.addAttribute(.link, value: url, range: range)
                }
                if let color = run.foregroundColor {
                    ns.addAttribute(.foregroundColor, value: UIColor(color), range: range)
                }
            }
            location += length
        }

        // 字体：只补缺，不覆盖——转发块 `@原作者：` 前缀的 semibold
        // （uiKit 作用域直接写的 UIFont）必须活下来。
        let full = NSRange(location: 0, length: fullLength)
        let baseFont = UIFont.systemFont(ofSize: fontSize)
        var missingFontRanges: [NSRange] = []
        ns.enumerateAttribute(.font, in: full, options: []) { value, range, _ in
            if value == nil {
                missingFontRanges.append(range)
            }
        }
        for range in missingFontRanges {
            ns.addAttribute(.font, value: baseFont, range: range)
        }

        // 行距/折行整串一份（spec：lineSpacing 2、byWordWrapping）
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        ns.addAttribute(.paragraphStyle, value: paragraph, range: full)

        // 表情替换最后做（v1.8c）：扫描 `[名字]`，EmotionStore 里有图的
        // 换成行内小图 attachment；无图的留灰字占位（图到后通知触发重转换）。
        let hasPending = replaceEmotions(in: ns, fontSize: fontSize)
        return (ns, hasPending)
    }

    private static func replaceEmotions(in ns: NSMutableAttributedString, fontSize: CGFloat) -> Bool {
        let plain = ns.string
        // 快路径：绝大多数微博/评论不含 `[`，直接跳过正则与属性枚举。
        guard !plain.isEmpty, plain.contains("[") else { return false }
        let fullRange = NSRange(location: 0, length: (plain as NSString).length)

        // 链接覆盖段：表情码落在里面就跳过（几乎不存在但防御）
        var linkRanges: [NSRange] = []
        ns.enumerateAttribute(.link, in: fullRange, options: []) { value, range, _ in
            if value != nil { linkRanges.append(range) }
        }

        let unknownGray = WL.dyn(0x9C9CA3, 0x5B5B60)  // t2
        var replacements: [(range: NSRange, image: UIImage)] = []
        var strips: [NSRange] = []
        var needLoad = Set<String>()
        for match in WLText.emojiRegex.matches(in: plain, range: fullRange) {
            if linkRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            let phrase = (plain as NSString)
                .substring(with: NSRange(location: match.range.location + 1,
                                         length: match.range.length - 2))
            // 空词 []：spec §32.2 原样渲染不吃掉
            if phrase.isEmpty { continue }
            if EmotionStore.shared.hasPhrase(phrase) {
                if let image = EmotionStore.shared.image(for: phrase) {
                    replacements.append((match.range, image))
                } else {
                    needLoad.insert(phrase)
                }
            } else {
                // 未知码：剥括号留词染灰（spec §32.2）。用户手打的 [123]
                // 类非表情括号同样剥——官方客户端对未知码就是这个处理。
                strips.append(match.range)
            }
        }

        if !needLoad.isEmpty {
            EmotionStore.shared.enqueue(phrases: Array(needLoad))
        }

        let side = fontSize * 1.2
        // 两类替换统一从后往前，位移互不影响。
        for range in strips.reversed() {
            let phrase = (plain as NSString)
                .substring(with: NSRange(location: range.location + 1,
                                         length: range.length - 2))
            // 用 range 首字符的属性做底（字号/字体跟随正文），盖 t2 灰色。
            var attrs = range.length > 0
                ? ns.attributes(at: range.location, effectiveRange: nil) : [:]
            attrs[.link] = nil
            attrs[.foregroundColor] = unknownGray
            ns.replaceCharacters(in: range, with: NSAttributedString(string: phrase, attributes: attrs))
        }
        for (range, image) in replacements.reversed() {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -2, width: side, height: side)
            // NSAttributedString(attachment:) 只带 attachment 属性，无 .link——
            // 正好符合「表情不参与点击」。
            ns.replaceCharacters(in: range, with: NSAttributedString(attachment: attachment))
        }
        return !needLoad.isEmpty || !strips.isEmpty
    }
}

// MARK: - 底层 UITextView

final class WLRichTextView: UITextView, UIGestureRecognizerDelegate, UITextViewDelegate {

    var onLinkTap: ((URL) -> Void)?
    var onTextTap: (() -> Void)?

    /// 表情重转换原料：SwiftUI 侧 applyContent 时存入的原始输入。
    /// EmotionStore 图到位通知 → 按这份输入重跑 convert，灰字变图。
    var sourceAttributed: AttributedString?
    var sourceFontSize: CGFloat = 15
    var sourceLineSpacing: CGFloat = 2
    var appliedEmotionVersion: Int = -1
    var hasPendingEmotions: Bool = false
    private var emotionObserver: NSObjectProtocol?

    /// 测量缓存：重复的 sizeThatFits 提案在同宽/同行限/同文本世代下 O(1) 命中。
    private var renderGeneration: Int = 0
    private var cachedMeasure: (width: CGFloat, maxLines: Int, generation: Int, size: CGSize)?

    /// 行数上限（0 不限）。走 textContainer，截尾由 lineBreakMode 配合。
    var maximumLines: Int = 0 {
        didSet {
            textContainer.maximumNumberOfLines = maximumLines
            textContainer.lineBreakMode = maximumLines > 0 ? .byTruncatingTail : .byWordWrapping
            cachedMeasure = nil
        }
    }

    func setRenderedText(_ text: NSAttributedString) {
        attributedText = text
        renderGeneration &+= 1
        cachedMeasure = nil
    }

    /// 独立 TextKit 栈测高 + 单槽缓存（不污染显示用 container，同时避免每次布局重复建栈）。
    func measuredSize(forWidth width: CGFloat) -> CGSize {
        if let cached = cachedMeasure,
           abs(cached.width - width) < 0.5,
           cached.maxLines == maximumLines,
           cached.generation == renderGeneration {
            return cached.size
        }
        guard let text = attributedText, text.length > 0 else {
            return CGSize(width: width, height: 0)
        }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(
            size: CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = maximumLines
        container.lineBreakMode = maximumLines > 0 ? .byTruncatingTail : .byWordWrapping
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let size = CGSize(width: width, height: ceil(used.height))
        cachedMeasure = (width, maximumLines, renderGeneration, size)
        return size
    }

    private let tapRecognizer = UITapGestureRecognizer()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isEditable = false
        isScrollEnabled = false
        // isSelectable=false 有两个代价，实测都复现了：①UITextView 整个
        // 从可访问性树里消失（VoiceOver 读不到评论正文，手动补
        // isAccessibilityElement 也救不回来——系统对 selectable=false 的
        // 文本视图直接跳过）；②内建链接交互一并关闭（这个本来就要关，
        // 链接分发走自己的手势）。所以反过来：保持 selectable=true 保住
        // 可访问性，长按选择/放大镜用 selectedTextRange 写死 nil 压住。
        isSelectable = true
        // 与 SwiftUI Text 排版对齐：零内边距零行片 padding
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        backgroundColor = .clear
        // 关键坑：UITextView 默认把 .link 文本染成 tintColor，必须置空字典
        // 才能保住字符串里写死的 accent 链接色。
        linkTextAttributes = [:]
        // 横向可压缩（容器多宽就多宽，折行交给 TextKit）；
        // isScrollEnabled=false 时 intrinsicContentSize 随内容自算高度。
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // 可访问性在 SwiftUI 侧挂（accessibilityLabel 修饰）：UIKit 层无论
        // 怎么设 isAccessibilityElement 都进不了树（实测），且只要底层视图
        // 自称可访问元素，SwiftUI 就不再为它合成节点。所以这里显式关掉，
        // 把标签职责完全交给 SwiftUI 修饰。
        isAccessibilityElement = false

        delegate = self
        tapRecognizer.addTarget(self, action: #selector(handleTap(_:)))
        tapRecognizer.delegate = self
        addGestureRecognizer(tapRecognizer)

        // 表情图到位 → 重转换（v1.8c）。通知约定主线程 post，防御性切主。
        emotionObserver = NotificationCenter.default.addObserver(
            forName: EmotionStore.didUpdateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reloadEmotions() }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.reloadEmotions() }
                }
            }
        }
    }

    isolated deinit {
        if let emotionObserver {
            NotificationCenter.default.removeObserver(emotionObserver)
        }
    }

    /// 仅当本视图存在待加载表情（或词表更新前含 `[`）时才重跑转换，避免广播唤醒所有文本视图。
    private func reloadEmotions() {
        guard hasPendingEmotions, let source = sourceAttributed else { return }
        let version = EmotionStore.shared.version
        guard version != appliedEmotionVersion else { return }
        appliedEmotionVersion = version
        let result = WLRichTextConversion.convertWithStatus(
            source, fontSize: sourceFontSize, lineSpacing: sourceLineSpacing)
        hasPendingEmotions = result.hasPendingEmotions
        if attributedText == nil || !attributedText!.isEqual(to: result.text) {
            setRenderedText(result.text)
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    // MARK: 长按选择压制（isSelectable=true 的代价反过来收回）：
    // 选择范围写死 nil，放大镜/选择柄起不来；单击不受影响。
    override var selectedTextRange: UITextRange? {
        get { nil }
        set {}
    }

    // MARK: 排版宽度钉死（与测量一致）：UITextView 的 textContainer 宽度
    // 不随 bounds 自动更新（它假定滚动场景自己排版），显示宽度必须在这里
    // 手动钉成 bounds 宽，否则容器宽 stale、行折在错误位置。
    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if width > 0, textContainer.size.width != width {
            textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
    }

    // MARK: 命中测试（spec 修正案：touch 在 touch-down 时一次性归属最深命中视图，
    // 手势识别失败不会把点击还给下层——穿透必须在 point(inside:) 层做掉）

    /// 点在字形上（含行内空白字符）→ true，本视图吃这次点击；
    /// 点在框内空白（行尾空白、末行之后的空白）→ false，命中测试跳过本视图。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard bounds.contains(point) else { return false }
        return characterIndexAtGlyphHit(point) != nil
    }

    /// 触摸点 → 字符下标；点不在任何字形附近（空白区）返回 nil。
    /// 判定：characterIndex(for:) 会把空白区映射到最近字符（行尾空白常映射到
    /// 行末字符），所以必须二次校验——垂直方向落在该字形所在行片的使用区内、
    /// 水平方向落在该字形外框 ±2pt 内，才算字形命中。
    private func characterIndexAtGlyphHit(_ point: CGPoint) -> Int? {
        let length = attributedText.length
        guard length > 0 else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let index = layoutManager.characterIndex(
            for: point, in: textContainer,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        guard index < length else { return nil }
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
        let tolerance: CGFloat = 2
        // 垂直：行片使用区（不含行尾空白）上下 2pt 容差
        let lineRect = layoutManager.lineFragmentUsedRect(
            forGlyphAt: glyphIndex, effectiveRange: nil
        )
        guard point.y >= lineRect.minY - tolerance,
              point.y <= lineRect.maxY + tolerance else { return nil }
        // 水平：字形外框左右 2pt 容差——行尾空白映射到行末字符/零宽换行符
        // 时 x 落在框外，正确判为空白穿透。
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        guard point.x >= glyphRect.minX - tolerance,
              point.x <= glyphRect.maxX + tolerance else { return nil }
        return index
    }

    private func linkURL(atCharacterIndex index: Int) -> URL? {
        guard index < attributedText.length else { return nil }
        let value = attributedText.attribute(.link, at: index, effectiveRange: nil)
        if let url = value as? URL { return url }
        if let string = value as? String { return URL(string: string) }
        return nil
    }

    // MARK: 手势分发：链接字符 → onLinkTap；其余字符 → onTextTap

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        guard let index = characterIndexAtGlyphHit(point) else { return }
        if let url = linkURL(atCharacterIndex: index) {
            onLinkTap?(url)
        } else {
            onTextTap?()
        }
    }

    /// point(inside:) 已经把空白区挡在命中测试之外，这里是第二道闸：
    /// 布局恰好在两次调用间变化时，宁可这次点击无效也不误触。
    /// （同名方法是 UIView 自己的钩子——它同时喂 delegate 与视图内建询问，
    /// override 后两条路径都生效。）
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === tapRecognizer else { return true }
        let point = gestureRecognizer.location(in: self)
        return characterIndexAtGlyphHit(point) != nil
    }

    // MARK: 双保险：内建链接交互永不走系统路由（isSelectable=false 时它
    // 本来就不该激活；万一激活，路由也只能走 onLinkTap 一条道，且已经在
    // handleTap 里走过了——这里恒 nil 防重复弹 Safari/alert）。iOS 17 起
    // 链接交互并入 text item 体系，用现代 API 而不是 deprecated 的
    // shouldInteractWith(_:in:interaction:)。
    func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        nil
    }

    func textView(
        _ textView: UITextView,
        menuConfigurationFor textItem: UITextItem,
        defaultMenu: UIMenu
    ) -> UITextItem.MenuConfiguration? {
        nil
    }
}
