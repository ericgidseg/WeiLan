import SwiftUI
import UIKit

// MARK: - 正文字号档（spec §11 阅读组「字号」：小 14/标准 16/大 18，只改微博正文）

/// 视图里 `@AppStorage("wl.fontSize")` 拿到 raw 值后从这里换算尺寸——
/// 必须走 AppStorage 而不是静态读 UserDefaults：前者变了会触发 SwiftUI
/// 重渲（spec §11：改即生效不用重启），后者不会。
enum WLBodyFont {
    static func size(for raw: String) -> CGFloat {
        switch raw {
        case "small": return 14
        case "large": return 18
        default: return 16
        }
    }

    /// 16pt 档行距 5（≈1.5 倍行高），其他档等比。
    static func lineSpacing(for raw: String) -> CGFloat { size(for: raw) * 5.0 / 16.0 }
}

// MARK: - 微博卡（信息流双栏缩进 / 详情全宽 / 转发链紧凑卡）

/// 信息流采用经典双栏缩进：左侧 40pt 圆头像钉顶，右侧内容列统一对齐作者头区、正文、
/// 媒体/视频卡、描边引用转发卡与底部操作条（左：评论/转发/赞，右端：收藏星标）。
/// 详情变体省略底计数行（由 StatusDetailView 下方标签栏承接），保持正文与配图通栏舒展。
struct StatusCard: View {
    enum Variant {
        /// 时间线：双栏缩进、40pt 头像、≤6 行截断 + 全文、底部操作条 + 右端星标。
        case feed
        /// 详情：42pt 头像、通栏正文不限行、绝对时间、无底部计数行。
        case detail
        /// 转发链原微博（spec §16.5）：40pt 头像、≤3 行、只留计数行、非链接化。
        case compact
    }

    /// 正文字号档（spec §11 阅读组）：small/standard/large → 14/16/18。
    /// AppStorage 驱动——设置里改完回到信息流即刻重渲。
    @AppStorage("wl.fontSize") private var fontSizeRaw = "standard"

    let post: WeiboPost
    var variant: Variant = .feed
    /// 写侧三回调（spec §6/§17）：转发→确认弹窗，评论→详情，赞→乐观翻面。
    /// 宿主不传则对应段只读。
    var onComment: (() -> Void)? = nil
    var onLike: (() -> Void)? = nil
    var onRepost: (() -> Void)? = nil

    private var isDetail: Bool { variant == .detail }

    @Environment(\.openURL) private var openURL
    @Environment(\.wlNavigate) private var navigate
    /// 全屏媒体呈现走根级中心——盖页挂懒加载行上会被行回收搞成孤儿
    /// （关不掉/僵尸渲染层糊屏），见 MediaPresenter 头注。
    @EnvironmentObject private var mediaPresenter: MediaPresenter

    var body: some View {
        Group {
            switch variant {
            case .feed:
                feedLayout
            case .detail:
                detailLayout
            case .compact:
                compactLayout
            }
        }
        // feed 里整卡一个 label（链接已接管导航）；详情/紧凑卡把子元素放出
        // 来，让九宫格的「第 n 张」a11y 标签可达（spec §13）
        .accessibilityElement(children: variant == .feed ? .ignore : .contain)
        .accessibilityLabel(Text(accessibilitySummary))
    }

    // MARK: - 信息流双栏缩进布局

    private var feedLayout: some View {
        HStack(alignment: .top, spacing: 11) {
            avatarButton(size: 40)

            VStack(alignment: .leading, spacing: 0) {
                feedHeader

                if !post.plainText.isEmpty {
                    bodyText.padding(.top, 7)
                }

                mediaBlock(outerRadius: 12, topPadding: 9)

                if let retweeted = post.retweetedPost {
                    retweetBlock(retweeted).padding(.top, 9)
                }

                actionBar.padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 详情页通栏布局（无重复计数行）

    private var detailLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                avatarButton(size: 42)
                authorMetaStack(nameSize: 16, badgeSize: 14, isDetail: true)
                Spacer(minLength: 0)
            }

            if !post.plainText.isEmpty {
                bodyText.padding(.top, 10)
            }

            mediaBlock(outerRadius: 12, topPadding: 10)

            if let retweeted = post.retweetedPost {
                retweetBlock(retweeted).padding(.top, 10)
            }
        }
    }

    // MARK: - 转发链紧凑卡

    private var compactLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                avatarButton(size: 40)
                authorMetaStack(nameSize: 15.5, badgeSize: 14, isDetail: false)
                Spacer(minLength: 0)
            }

            if !post.plainText.isEmpty {
                bodyText.padding(.top, 8)
            }

            mediaBlock(outerRadius: 12, topPadding: 9)

            if let retweeted = post.retweetedPost {
                retweetBlock(retweeted).padding(.top, 9)
            }

            countRow.padding(.top, 10)
        }
    }

    // MARK: - 头像与头区

    private func avatarButton(size: CGFloat) -> some View {
        RemoteImage(
            url: post.user?.avatar.flatMap(URL.init(string:)),
            aspect: 1,
            bucket: .avatar
        )
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle()
                .strokeBorder(Color.wl.hairline.opacity(0.4), lineWidth: 0.5)
        }
        // 头像进主页（spec §6/§16.3）：走 weilan:// 深链，不嵌 link
        .contentShape(Circle())
        .onTapGesture { openUser(post.user?.id) }
    }

    private var feedHeader: some View {
        HStack(alignment: .top, spacing: 6) {
            authorMetaStack(nameSize: 15.5, badgeSize: 14, isDetail: false)
                .padding(.top, 1)

            Spacer(minLength: 4)

            moreMenu
        }
    }

    private func authorMetaStack(nameSize: CGFloat, badgeSize: CGFloat, isDetail: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(post.user?.screenName ?? "未知用户")
                    .font(.system(size: nameSize, weight: .semibold))
                    .foregroundStyle(Color.wl.t1)
                    .lineLimit(1)
                if post.user?.verified == true {
                    WLVerifiedBadge(size: badgeSize)
                }
            }
            let meta = WLTime.feedMeta(date: post.createdAt, source: post.source, isDetail: isDetail)
            if !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.wl.meta)
                    .lineLimit(1)
            }
        }
        .contentShape(.rect)
        .onTapGesture { openUser(post.user?.id) }
    }

    /// 三点菜单（系统紧凑 Menu，低饱和度避免喧宾夺主）。
    private var moreMenu: some View {
        Menu {
            Button("在微博上打开") { mediaPresenter.showSafari(post.permalink) }
            Button("复制链接") { UIPasteboard.general.url = post.permalink }
            // 外链直交系统浏览器——不能走 openURL 环境通道（已被 WeilanNavStack 接管）
            Button("浏览器打开") { UIApplication.shared.open(post.permalink) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13))
                .foregroundStyle(Color.wl.t3.opacity(0.75))
                .frame(width: 28, height: 22, alignment: .trailing)
                .contentShape(.rect)
        }
        .accessibilityLabel("菜单")
    }

    // MARK: - 正文

    private var bodyText: some View {
        let raw = WLText.attributed(from: post.longTextHTML ?? post.textHTML)
        let displayed: AttributedString
        let effectiveLineLimit: Int
        switch variant {
        case .feed:
            let result = WLText.truncated(
                raw,
                maxUnits: 112,
                forceEllipsis: post.isLongText,
                suffix: "全文"
            )
            displayed = result.text
            effectiveLineLimit = result.wasTruncated ? 7 : 6
        case .compact:
            displayed = raw
            effectiveLineLimit = 3
        case .detail:
            displayed = raw
            effectiveLineLimit = 0
        }
        // v1.8b：正文走 WLRichText 按字形分发：链接字符 → openURL 路由；
        // 非链接字形 → onTextTap 显式桥进详情。
        return WLRichText(
            attrString: displayed,
            fontSize: WLBodyFont.size(for: fontSizeRaw),
            lineSpacing: WLBodyFont.lineSpacing(for: fontSizeRaw),
            lineLimit: effectiveLineLimit,
            onLinkTap: { openURL($0) },
            onTextTap: variant == .feed ? { navigate(post) } : nil
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 媒体与视频

    @ViewBuilder
    private func mediaBlock(outerRadius: CGFloat, topPadding: CGFloat) -> some View {
        let context: WLMediaLayout.Context = isDetail ? .detail : .feed
        if !post.pics.isEmpty {
            PicsGrid(pics: post.pics, outerRadius: outerRadius, context: context) { index in
                mediaPresenter.showPhoto(media: post.pics, index: index)
            }
            .padding(.top, topPadding)
        } else if let videoURL = post.videoURL.flatMap(URL.init(string:)) {
            VideoCard(
                url: videoURL,
                poster: post.videoPoster,
                duration: post.videoDuration,
                initialAspectRatio: post.videoAspectRatio,
                context: context,
                cornerRadius: outerRadius
            ) {
                mediaPresenter.showVideo(url: videoURL)
            }
            .padding(.top, topPadding)
        }
    }

    // MARK: - 引用 / 转发卡片

    @ViewBuilder
    private func retweetBlock(_ retweeted: WeiboPost) -> some View {
        if retweeted.user == nil {
            // 原文已删（Level 2 内嵌占位）：整块 t3 居中，吞掉点击不穿透外卡
            Text("这条微博已经不在了。")
                .font(.system(size: 14.5))
                .foregroundStyle(Color.wl.t3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(
                    Color.wl.nestedSurface,
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.wl.nestedBorder, lineWidth: 0.5)
                }
                .contentShape(.rect)
                .onTapGesture {}
        } else {
            retweetBlockContent(retweeted)
        }
    }

    /// 描边浅底圆角引用卡：内含作者名 + 认证徽章（无嵌套头像）、下行时间来源、
    /// 引用正文（截断时附 `...原文` 蓝色提示）与圆角内嵌媒体。点块直达原博详情。
    private func retweetBlockContent(_ retweeted: WeiboPost) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(retweeted.user?.screenName ?? "未知用户")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Color.wl.t1)
                        .lineLimit(1)
                    if retweeted.user?.verified == true {
                        WLVerifiedBadge(size: 13)
                    }
                }
                let meta = WLTime.feedMeta(date: retweeted.createdAt, source: retweeted.source)
                if !meta.isEmpty {
                    Text(meta)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.wl.meta)
                        .lineLimit(1)
                }
            }
            .contentShape(.rect)
            .onTapGesture { openUser(retweeted.user?.id) }

            if !retweeted.plainText.isEmpty {
                let raw = WLText.attributed(from: retweeted.longTextHTML ?? retweeted.textHTML)
                let result = WLText.truncated(
                    raw,
                    maxUnits: 72,
                    forceEllipsis: retweeted.isLongText,
                    suffix: "原文"
                )
                WLRichText(
                    attrString: result.text,
                    fontSize: WLBodyFont.size(for: fontSizeRaw) * 15.0 / 16.0,
                    lineSpacing: WLBodyFont.lineSpacing(for: fontSizeRaw) * 0.85,
                    lineLimit: result.wasTruncated ? 5 : 4,
                    onLinkTap: { openURL($0) },
                    onTextTap: { navigate(retweeted) }
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }

            if !retweeted.pics.isEmpty {
                PicsGrid(pics: retweeted.pics, outerRadius: 10, context: .retweet) { index in
                    mediaPresenter.showPhoto(media: retweeted.pics, index: index)
                }
                .padding(.top, 8)
            } else if let url = retweeted.videoURL.flatMap(URL.init(string:)) {
                VideoCard(
                    url: url,
                    poster: retweeted.videoPoster,
                    compact: true,
                    duration: retweeted.videoDuration,
                    initialAspectRatio: retweeted.videoAspectRatio,
                    context: .retweet,
                    cornerRadius: 10
                ) {
                    mediaPresenter.showVideo(url: url)
                }
                .padding(.top, 8)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.wl.cardSurface,
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.wl.cardBorder, lineWidth: 0.75)
        }
        .contentShape(.rect)
        .onTapGesture {
            navigate(retweeted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "转发的微博：@\(retweeted.user?.screenName ?? "")：\(String(retweeted.plainText.prefix(40)))"
        )
        .accessibilityAction(named: "查看原微博") {
            navigate(retweeted)
        }
    }

    // MARK: - 操作条（feed）/ 计数行（compact）

    /// 左组：评论 → 转发 → 赞（等宽左对齐列）；右端钉齐收藏星标。
    private var actionBar: some View {
        HStack(spacing: 0) {
            actionItem(
                icon: "bubble",
                count: post.commentsCount,
                onTap: onComment
            )
            actionItem(
                icon: "arrow.2.squarepath",
                count: post.repostsCount,
                onTap: onRepost
            )
            actionItem(
                icon: post.liked ? "heart.fill" : "heart",
                count: post.attitudesCount,
                tintColor: post.liked ? Color.wl.likeActive : nil,
                bounceValue: post.liked,
                onTap: onLike
            )
            Spacer(minLength: 4)
            FavoriteStarButton(post: post)
        }
    }

    /// 操作条单项：描边图标 15 + 紧凑计数 13（等宽数字防跳动）；右留 12pt 安全间距、68pt 最小列宽兼顾纵齐与大数不撞邻列。
    private func actionItem(
        icon: String,
        count: Int,
        tintColor: Color? = nil,
        bounceValue: Bool = false,
        onTap: (() -> Void)? = nil
    ) -> some View {
        let label = HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .regular))
                .symbolEffect(.bounce, value: bounceValue)
            if count > 0 {
                Text(Self.compactCount(count))
                    .font(.system(size: 13, weight: .regular))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .foregroundStyle(tintColor ?? Color.wl.t2)
        .padding(.trailing, 12)
        .frame(minWidth: 68, minHeight: 34, alignment: .leading)
        .contentShape(.rect)

        return Group {
            if let onTap {
                Button(action: onTap) { label }
                    .buttonStyle(.plain)
            } else {
                label
            }
        }
        .accessibilityHidden(true) // 整卡已合并成一条 a11y 标签
    }

    /// 紧凑计数：万以上缩写（如 3.9万），防窄屏挤压列距。
    private static func compactCount(_ count: Int) -> String {
        if count >= 100_000_000 {
            let s = String(format: "%.1f", Double(count) / 100_000_000)
            return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "亿"
        }
        if count >= 10_000 {
            let s = String(format: "%.1f", Double(count) / 10_000)
            return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "万"
        }
        return "\(count)"
    }

    /// 紧凑变体计数行（转发链原卡，spec §16.5/§17.2）。
    private var countRow: some View {
        HStack(spacing: 0) {
            countColumnButton("转发", post.repostsCount, action: onRepost)
            countColumn("评论", post.commentsCount)
            countColumn("赞", post.attitudesCount)
        }
    }

    private func countColumn(_ word: String, _ count: Int, active: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text("\(count)")
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(active ? Color.wl.likeActive : Color.wl.t1)
            Text(word)
                .font(.system(size: 13))
                .foregroundStyle(active ? Color.wl.likeActive : Color.wl.t2)
        }
        .frame(maxWidth: .infinity, minHeight: 36)
    }

    private func countColumnButton(
        _ word: String, _ count: Int,
        active: Bool = false,
        action: (() -> Void)?
    ) -> some View {
        Group {
            if let action {
                Button(action: action) {
                    countColumn(word, count, active: active).contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                countColumn(word, count, active: active)
            }
        }
    }

    /// 头像/名 → 屏 10。weilan:// 深链由 WeilanNavStack 的 OpenURLAction 分发。
    private func openUser(_ uid: String?) {
        guard let uid else { return }
        openURL(WLDeepLink.uidURL(uid))
    }

    // MARK: - 无障碍

    private var accessibilitySummary: String {
        var parts = [
            post.user?.screenName ?? "未知用户",
            post.createdAt.map(WLTime.relative) ?? "",
            String(post.plainText.prefix(40)),
        ]
        if !post.pics.isEmpty { parts.append("\(post.pics.count) 张图片") }
        if post.videoURL != nil { parts.append("视频微博") }
        if let rt = post.retweetedPost {
            parts.append("转发的微博：@\(rt.user?.screenName ?? "")：\(String(rt.plainText.prefix(30)))")
        }
        parts += ["评论 \(post.commentsCount)", "转发 \(post.repostsCount)", "赞 \(post.attitudesCount)"]
        return parts.joined(separator: "，")
    }
}

// MARK: - 独立收藏星标叶视图（隔离 FavoriteStateStore 观察，不触发整卡重绘）

private struct FavoriteStarButton: View {
    let post: WeiboPost
    @ObservedObject private var favorites = FavoriteStateStore.shared

    var body: some View {
        let isFavorited = favorites.isFavorited(post)
        Button {
            Task {
                let ok = await favorites.toggle(post)
                if !ok {
                    WLToastCenter.shared.show("没收藏上。")
                }
            }
        } label: {
            Image(systemName: isFavorited ? "star.fill" : "star")
                .font(.system(size: 15.5, weight: .regular))
                .foregroundStyle(isFavorited ? Color.wl.starActive : Color.wl.t2)
                .symbolEffect(.bounce, value: isFavorited)
                .frame(width: 34, height: 34, alignment: .trailing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorited ? "取消收藏" : "收藏")
    }
}

// MARK: - 图片九宫格（按图幅比例自适应 + 紧内隙 2.5pt + 外框圆角）

/// n=1 单图按原比例（9:16 ~ 2.2:1）配合高度上限自然展示；n=2/3/4 按图组朝向自适应格比；
/// n=5~9 维持经典等方三列九宫格。非懒加载 VStack+HStack 消除嵌套测量开销。
struct PicsGrid: View {
    let pics: [WeiboMedia]
    var thumbSize: CGFloat? = nil
    var outerRadius: CGFloat = 12
    var context: WLMediaLayout.Context = .feed
    let onOpen: (Int) -> Void

    @AppStorage("wl.dataSaver") private var dataSaver = false
    /// 解码后补充的真实宽高比（仅在服务端未下发尺寸且 n ∈ 2...4 时用于优化多图格比）。
    @State private var resolvedRatios: [Int: CGFloat] = [:]
    private let gridGap: CGFloat = 2.5

    /// 综合服务端元数据、图片加载器内存缓存与刚解码比例，算出当前多图共享格比。
    private var adaptiveTileAspect: CGFloat {
        guard (2...4).contains(pics.count) else { return 1.0 }
        var known: [CGFloat] = []
        known.reserveCapacity(pics.count)
        for index in pics.indices {
            if let r = pics[index].aspectRatio {
                known.append(r)
            } else if let r = resolvedRatios[index] {
                known.append(r)
            } else if let url = thumbURL(pics[index]),
                      let r = WeiboImageLoader.shared.cachedAspectRatio(for: url) {
                known.append(r)
            }
        }
        return WLMediaLayout.gridTileAspect(count: pics.count, knownRatios: known)
    }

    var body: some View {
        if let thumbSize {
            fixedGrid(thumbSize: thumbSize)
        } else if pics.count == 1 {
            SinglePicCell(
                media: pics[0],
                dataSaver: dataSaver,
                context: context,
                cornerRadius: outerRadius
            ) {
                onOpen(0)
            }
        } else {
            let columnCount = (pics.count == 2 || pics.count == 4) ? 2 : 3
            let rows = (pics.count + columnCount - 1) / columnCount
            let isFullRect = pics.count % columnCount == 0
            let tileAspect = adaptiveTileAspect
            VStack(spacing: gridGap) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: gridGap) {
                        ForEach(0..<columnCount, id: \.self) { col in
                            let index = row * columnCount + col
                            if index < pics.count {
                                gridCell(
                                    at: index,
                                    row: row,
                                    col: col,
                                    rows: rows,
                                    columnCount: columnCount,
                                    isFullRect: isFullRect,
                                    tileAspect: tileAspect
                                )
                            } else {
                                Color.clear
                                    .aspectRatio(tileAspect, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
            .overlay {
                if isFullRect {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .strokeBorder(
                            context == .retweet
                                ? Color.wl.nestedBorder.opacity(0.75)
                                : Color.wl.hairline.opacity(0.32),
                            lineWidth: 0.5
                        )
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func fixedGrid(thumbSize: CGFloat) -> some View {
        let columnCount = 2
        let rows = (pics.count + columnCount - 1) / columnCount
        return VStack(alignment: .leading, spacing: gridGap) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: gridGap) {
                    ForEach(0..<columnCount, id: \.self) { col in
                        let index = row * columnCount + col
                        if index < pics.count {
                            GridTileImage(
                                url: thumbURL(pics[index]),
                                aspect: 1.0,
                                knownRatio: pics[index].aspectRatio,
                                isNested: context == .retweet
                            )
                            .frame(width: thumbSize, height: thumbSize)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(.rect)
                            .onTapGesture { onOpen(index) }
                            .accessibilityLabel("第 \(index + 1) 张，共 \(pics.count) 张，双击查看")
                        }
                    }
                }
            }
        }
    }

    private func gridCell(
        at index: Int,
        row: Int,
        col: Int,
        rows: Int,
        columnCount: Int,
        isFullRect: Bool,
        tileAspect: CGFloat
    ) -> some View {
        let shape = tileShape(row: row, col: col, index: index, rows: rows, columnCount: columnCount)
        let shouldReportRatio = (2...4).contains(pics.count) && pics[index].aspectRatio == nil
        return GridTileImage(
            url: thumbURL(pics[index]),
            aspect: tileAspect,
            knownRatio: pics[index].aspectRatio ?? resolvedRatios[index],
            isNested: context == .retweet,
            onRatioResolved: shouldReportRatio ? { ratio in
                if abs((resolvedRatios[index] ?? 0) - ratio) > 0.03 {
                    resolvedRatios[index] = ratio
                }
            } : nil
        )
        .clipShape(shape)
        .overlay {
            if !isFullRect {
                shape
                    .strokeBorder(
                        context == .retweet
                            ? Color.wl.nestedBorder.opacity(0.7)
                            : Color.wl.hairline.opacity(0.28),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
        }
        .contentShape(.rect)
        .onTapGesture { onOpen(index) }
        .accessibilityLabel("第 \(index + 1) 张，共 \(pics.count) 张，双击查看")
    }

    /// 仅外周顶点带 `outerRadius`，内缝直角贴合 2.5pt 间隙；缺口末行外角同样圆润收边。
    private func tileShape(
        row: Int,
        col: Int,
        index: Int,
        rows: Int,
        columnCount: Int
    ) -> UnevenRoundedRectangle {
        let tl: CGFloat = (row == 0 && col == 0) ? outerRadius : 0
        let tr: CGFloat = (row == 0 && col == columnCount - 1) ? outerRadius : 0
        let bl: CGFloat = (row == rows - 1 && col == 0) ? outerRadius : 0
        let isFullBR = (row == rows - 1 && col == columnCount - 1)
        let isRaggedLast = (row == rows - 1 && index == pics.count - 1 && pics.count % columnCount != 0)
        let isAboveEmpty = (row == rows - 2 && col == columnCount - 1 && (row + 1) * columnCount + col >= pics.count)
        let br: CGFloat
        if isFullBR || isRaggedLast {
            br = outerRadius
        } else if isAboveEmpty {
            br = outerRadius * 0.65
        } else {
            br = 0
        }
        return UnevenRoundedRectangle(
            topLeadingRadius: tl,
            bottomLeadingRadius: bl,
            bottomTrailingRadius: br,
            topTrailingRadius: tr,
            style: .continuous
        )
    }

    /// 信息流缩略档：省流量模式 + 蜂窝时降档到 orj360（查看器仍取原图）。
    private func thumbURL(_ media: WeiboMedia) -> URL? {
        guard let url = (media.small ?? media.large).flatMap(URL.init(string:)) else { return nil }
        guard dataSaver else { return url }
        return NetworkCostMonitor.shared.shouldDowngrade(dataSaverOn: true)
            ? SinaimgDowngrade.thumbnailURL(for: url) : url
    }
}

/// 九宫格单格异步图：复刻 RemoteImage 同步内存缓存 + 固定比例防溢出契约，
/// 不硬编码 8pt 内圆角，把外周/内缝裁切权交给 PicsGrid；嵌套在引用卡内时占位用 Level 2 `nestedSurface`。
private struct GridTileImage: View {
    let url: URL?
    var aspect: CGFloat = 1.0
    var knownRatio: CGFloat? = nil
    var isNested: Bool = false
    var onRatioResolved: ((CGFloat) -> Void)? = nil

    @State private var phase: Phase = .loading
    @State private var attempt = 0
    @State private var decodedRatio: CGFloat?

    private enum Phase {
        case loading
        case loaded(UIImage)
        case failed
    }

    private struct TaskKey: Equatable {
        let url: URL?
        let attempt: Int
    }

    private var resolvedImage: UIImage? {
        if case .loaded(let img) = phase { return img }
        guard let url else { return nil }
        return WeiboImageLoader.shared.cachedImage(for: url, bucket: .thumb)
    }

    private var effectiveRatio: CGFloat? {
        if let knownRatio, knownRatio > 0 { return knownRatio }
        if let decodedRatio, decodedRatio > 0 { return decodedRatio }
        if let url, let cached = WeiboImageLoader.shared.cachedAspectRatio(for: url) { return cached }
        return nil
    }

    private var isLongTile: Bool {
        guard let ratio = effectiveRatio else { return false }
        return ratio < WLMediaLayout.longImageThreshold
    }

    private var cropAlignment: Alignment {
        isLongTile ? .top : .center
    }

    private var placeholderSurface: Color {
        isNested ? Color.wl.nestedSurface : Color.wl.surface2
    }

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay(alignment: cropAlignment) {
                tileContent
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if isLongTile {
                    Text("长图")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
            .task(id: TaskKey(url: url, attempt: attempt)) { await load() }
    }

    @ViewBuilder
    private var tileContent: some View {
        if let image = resolvedImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            switch phase {
            case .loading:
                placeholderSurface
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            case .failed:
                Button {
                    attempt += 1
                } label: {
                    placeholderSurface
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.wl.t3)
                        }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func load() async {
        guard let url else {
            phase = .failed
            return
        }
        if let cached = WeiboImageLoader.shared.cachedImage(for: url, bucket: .thumb) {
            let ratio = WeiboImageLoader.shared.cachedAspectRatio(for: url)
                ?? (cached.size.width / max(cached.size.height, 1))
            if ratio.isFinite, ratio > 0 {
                decodedRatio = ratio
                onRatioResolved?(ratio)
            }
            phase = .loaded(cached)
            return
        }
        phase = .loading
        let image = await WeiboImageLoader.shared.image(for: url, needsAuth: false, bucket: .thumb)
        guard !Task.isCancelled else { return }
        if let image {
            let ratio = WeiboImageLoader.shared.cachedAspectRatio(for: url)
                ?? (image.size.width / max(image.size.height, 1))
            if ratio.isFinite, ratio > 0 {
                decodedRatio = ratio
                onRatioResolved?(ratio)
            }
            phase = .loaded(image)
        } else {
            phase = .failed
        }
    }
}

/// 单图：按 WLMediaLayout 自适应真实比例与高度上限（竖图/方图/横图/长图各有优雅收口），
/// 先查服务端元数据与内存宽高比缓存避免滚动复用时高度跳动；长图左下角显「长图」徽章。
private struct SinglePicCell: View {
    let media: WeiboMedia
    let dataSaver: Bool
    let context: WLMediaLayout.Context
    let cornerRadius: CGFloat
    let onOpen: () -> Void
    @State private var rawRatio: CGFloat?

    init(
        media: WeiboMedia,
        dataSaver: Bool,
        context: WLMediaLayout.Context = .feed,
        cornerRadius: CGFloat,
        onOpen: @escaping () -> Void
    ) {
        self.media = media
        self.dataSaver = dataSaver
        self.context = context
        self.cornerRadius = cornerRadius
        self.onOpen = onOpen
        let url = Self.resolveURL(media, dataSaver: dataSaver)
        let initial = media.aspectRatio ?? url.flatMap { WeiboImageLoader.shared.cachedAspectRatio(for: $0) }
        _rawRatio = State(initialValue: initial)
    }

    private static func resolveURL(_ media: WeiboMedia, dataSaver: Bool) -> URL? {
        guard let url = (media.small ?? media.large).flatMap(URL.init(string:)) else { return nil }
        guard dataSaver else { return url }
        return NetworkCostMonitor.shared.shouldDowngrade(dataSaverOn: true)
            ? SinaimgDowngrade.thumbnailURL(for: url) : url
    }

    var body: some View {
        let url = Self.resolveURL(media, dataSaver: dataSaver)
        let spec = WLMediaLayout.singleImage(ratio: rawRatio, context: context)
        RemoteImage(
            url: url,
            aspect: spec.aspectRatio,
            bucket: .feed,
            cropAlignment: spec.cropAlignment,
            cornerRadius: cornerRadius,
            onImage: { image in
                let ratio = (url.flatMap { WeiboImageLoader.shared.cachedAspectRatio(for: $0) })
                    ?? (image.size.width / max(image.size.height, 1))
                if rawRatio == nil || abs((rawRatio ?? 0) - ratio) > 0.02 {
                    rawRatio = ratio
                }
            }
        )
        .frame(maxWidth: spec.maxWidth, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    context == .retweet
                        ? Color.wl.nestedBorder.opacity(0.75)
                        : Color.wl.hairline.opacity(0.35),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomLeading) {
            if spec.isLongImage || spec.isWidePanorama {
                Text(spec.isLongImage ? "长图" : "宽图")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(.rect)
        .onTapGesture(perform: onOpen)
        .accessibilityLabel(spec.isLongImage ? "长图，第 1 张，共 1 张，双击查看" : "第 1 张，共 1 张，双击查看")
    }
}

// MARK: - 视频卡

/// 信息流视频封面：按 WLMediaLayout 自适应横/竖视频真实比例、连续圆角、居中纯白播放三角
/// （轻投影保证明暗背景可读）、右下角半透深色时长胶囊（如 19:33）与左上 GIF 标。
struct VideoCard: View {
    let url: URL
    let poster: String?
    var compact = false
    /// 视频时长秒；nil 或 ≤0 不出时长胶囊。
    var duration: Int? = nil
    var initialAspectRatio: CGFloat? = nil
    var context: WLMediaLayout.Context = .feed
    var cornerRadius: CGFloat = 12
    let onPlay: () -> Void

    @State private var rawRatio: CGFloat?
    /// 自动播放可见度（≥60% 入屏起播）。
    @State private var visibleRatio: CGFloat = 0
    /// 本次会话内是否出声过（点一下出声后不再随设置翻转）
    @State private var unmutedOnce = false
    /// 内嵌正在播：起播藏中央播放三角，播完/暂停回来。
    @State private var playingInline = false

    init(
        url: URL,
        poster: String?,
        compact: Bool = false,
        duration: Int? = nil,
        initialAspectRatio: CGFloat? = nil,
        context: WLMediaLayout.Context = .feed,
        cornerRadius: CGFloat = 12,
        onPlay: @escaping () -> Void
    ) {
        self.url = url
        self.poster = poster
        self.compact = compact
        self.duration = duration
        self.initialAspectRatio = initialAspectRatio
        self.context = context
        self.cornerRadius = cornerRadius
        self.onPlay = onPlay
        let cached = poster.flatMap(URL.init(string:)).flatMap {
            WeiboImageLoader.shared.cachedAspectRatio(for: $0)
        }
        _rawRatio = State(initialValue: initialAspectRatio ?? cached)
    }

    private var isGIF: Bool { url.absoluteString.lowercased().contains("gif") }

    /// m:ss（不足一小时）；超过一小时 h:mm:ss 兜底。
    private static func durationText(_ seconds: Int) -> String {
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var autoplayActive: Bool {
        NetworkCostMonitor.shared.autoplayAllowed(autoplayOn: WLSettings.autoplayVideo)
    }

    var body: some View {
        let posterURL = poster.flatMap(URL.init(string:))
        let effectiveContext: WLMediaLayout.Context = compact ? .retweet : context
        let spec = WLMediaLayout.video(ratio: rawRatio, context: effectiveContext)
        Color.clear
            .aspectRatio(spec.aspectRatio, contentMode: .fit)
            .frame(maxWidth: spec.maxWidth, alignment: .leading)
            .overlay {
                ZStack {
                    RemoteImage(
                        url: posterURL,
                        aspect: spec.aspectRatio,
                        bucket: .feed,
                        cornerRadius: cornerRadius,
                        onImage: { image in
                            let ratio = (posterURL.flatMap { WeiboImageLoader.shared.cachedAspectRatio(for: $0) })
                                ?? (image.size.width / max(image.size.height, 1))
                            guard ratio.isFinite, ratio > 0 else { return }
                            if initialAspectRatio == nil,
                               rawRatio == nil || abs((rawRatio ?? 0) - ratio) > 0.02 {
                                rawRatio = ratio
                            }
                        }
                    )

                    if autoplayActive {
                        InlineVideoPlayer(
                            url: url,
                            muted: unmutedOnce ? false : WLSettings.mutedPlayback,
                            visible: visibleRatio >= 0.6,
                            onPlaybackStateChange: { playing in
                                playingInline = playing
                            }
                        )
                        .allowsHitTesting(false)
                    }

                    if !playingInline {
                        Image(systemName: "play.fill")
                            .font(.system(size: compact ? 22 : 28, weight: .regular))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 6, x: 0, y: 2)
                            .offset(x: 1.5)
                            .accessibilityHidden(true)
                    }

                    if isGIF {
                        Text("GIF")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }

                    let showSpeaker = autoplayActive && playingInline
                    let validDuration = (duration ?? 0) > 0 ? duration : nil
                    if showSpeaker || validDuration != nil {
                        HStack(spacing: 4) {
                            if showSpeaker {
                                Image(systemName: unmutedOnce || !WLSettings.mutedPlayback
                                      ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white)
                                    .contentShape(.rect)
                                    .onTapGesture { unmutedOnce = true }
                                    .accessibilityLabel(unmutedOnce ? "已开声音" : "点开声音")
                            }
                            if let validDuration {
                                Text(Self.durationText(validDuration))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        effectiveContext == .retweet
                            ? Color.wl.nestedBorder.opacity(0.75)
                            : Color.wl.hairline.opacity(0.3),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
            .onTapGesture(perform: onPlay)
            .modifier(ConditionalVisibilityTracker(active: autoplayActive) { frame in
                let ratio = Self.visibilityRatio(of: frame)
                if abs(ratio - visibleRatio) > 0.05 {
                    visibleRatio = ratio
                }
            })
            .accessibilityLabel("视频微博，双击播放")
    }

    private struct ConditionalVisibilityTracker: ViewModifier {
        let active: Bool
        let onChange: (CGRect) -> Void

        func body(content: Content) -> some View {
            if active {
                content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: onChange)
            } else {
                content
            }
        }
    }

    private static func visibilityRatio(of frame: CGRect) -> CGFloat {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return 0 }
        let screen = scene.screen.bounds
        let visible = frame.intersection(screen)
        guard !visible.isNull, frame.height > 0 else { return 0 }
        return max(0, min(1, visible.height / frame.height))
    }
}

// MARK: - 菜单/sheet 用的 Identifiable 包装

struct SafariURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
    init(_ url: URL) { self.url = url }
}

extension WeiboPost {
    /// 详情/菜单链接：bid 优先，退回数字 id。
    var permalink: URL {
        URL(string: "https://m.weibo.cn/detail/\(bid ?? id)")!
    }
}
