import SwiftUI
import UIKit

// MARK: - 远程图

/// 信息流用的异步图：加载中 surface2 静态占位（spec 不做 shimmer）→ 出图 → 失败兜底「图片没加载出来 · 重试」。
/// 加载挂在 `.task` 上，滚出屏幕自动取消。
///
/// 布局契约（v1.6 媒体溢出修复，真机复发后再修）：固定 `aspect` 时骨架用
/// Color.clear+`.aspectRatio(.fit)` 钉死框（宽=父级给宽，高=宽/比例），内容走
/// overlay——overlay 严格取宿主尺寸提案，scaledToFill 的图无法撑爆行高。
/// 不用 GeometryReader：它在无限高度提案下自成巨高理想尺寸，外层
/// .aspectRatio(.fit) 约束不住孩子，内容溢出盖邻居行（真机糊屏病根）。
///
/// ```swift
/// RemoteImage(url: picURL)                              // sinaimg 普通图
/// RemoteImage(url: attachURL, needsAuth: true)          // attachment.api.weibo.com
/// RemoteImage(url: picURL, aspect: 4.0 / 3.0)           // 固定宽高比卡片
/// ```
struct RemoteImage: View {
    let url: URL?
    /// 要登录 Cookie 才能拿的图（附件图等）传 true
    var needsAuth: Bool = false
    /// 固定宽高比（宽/高）；nil 时按图片自身比例（fit，不裁）
    var aspect: CGFloat? = nil
    /// 解码尺寸档位（头像 .avatar / 九宫格 .thumb / 单图 .feed）
    var bucket: WeiboImageLoader.SizeBucket = .feed
    /// 裁切对齐方式：普通图居中，长图可传 `.top` 露出顶部标题/正文。
    var cropAlignment: Alignment = .center
    /// 圆角半径（仅在 `aspect != nil` 时生效，默认 8pt）。
    var cornerRadius: CGFloat = 8
    /// 点击失败的「重试」前要不要先回调外层（默认直接重载）
    var onRetry: (() -> Void)? = nil
    /// 出图后回调原图 UIImage（图片查看器拿它做保存/分享，不再下载第二次）
    var onImage: ((UIImage) -> Void)? = nil

    @State private var phase: Phase = .loading
    /// 手动重试计数：改 id 触发重新加载
    @State private var attempt = 0

    private enum Phase {
        case loading
        case loaded(UIImage)
        case failed
    }

    /// 内存同步命中时首帧即出图（LazyVStack 滚动复用零闪烁，不等 .task 下一拍）。
    private var resolvedImage: UIImage? {
        if case .loaded(let img) = phase { return img }
        guard let url else { return nil }
        return WeiboImageLoader.shared.cachedImage(for: url, bucket: bucket)
    }

    var body: some View {
        if let aspect {
            Color.clear
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay(alignment: cropAlignment) {
                    content
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .task(id: TaskKey(url: url, attempt: attempt, bucket: bucket)) { await load() }
                .accessibilityLabel("图片")
        } else {
            // 自由比例（头像等小图）：fit 等比缩放，不裁不放大失真。
            content
                .task(id: TaskKey(url: url, attempt: attempt, bucket: bucket)) { await load() }
                .accessibilityLabel("图片")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let image = resolvedImage {
            if aspect != nil {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            }
        } else {
            switch phase {
            case .loading:
                placeholder
            case .loaded(let image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            case .failed:
                errorView
            }
        }
    }

    // MARK: - 各状态视图

    /// 加载中：surface2 静态占位（设计：不画 shimmer 动画）。
    /// 固定比例时填满外框（.fit 已钉高）；自由比例给 120 最小高撑住骨架。
    private var placeholder: some View {
        Color.wl.surface2
            .frame(maxWidth: .infinity, maxHeight: aspect != nil ? .infinity : nil)
            .frame(minHeight: aspect == nil ? 120 : 0)
    }

    /// 失败：灰块 + wifi.exclamationmark + 「图片没加载出来 · 重试」
    private var errorView: some View {
        Button {
            if let onRetry { onRetry() }
            attempt += 1
        } label: {
            Color.wl.surface2
                .frame(maxWidth: .infinity, maxHeight: aspect != nil ? .infinity : nil)
                .frame(minHeight: aspect == nil ? 120 : 0)
                .overlay {
                    VStack(spacing: 6) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.title3)
                            .accessibilityHidden(true)
                        HStack(spacing: 4) {
                            Text("图片没加载出来")
                            Text("重试")
                                .foregroundStyle(Color.wl.accent)
                        }
                        .font(.caption)
                    }
                    .foregroundStyle(Color.wl.t3)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("图片没加载出来")
        .accessibilityHint("双击重试")
    }

    // MARK: - 加载

    private struct TaskKey: Equatable {
        let url: URL?
        let attempt: Int
        let bucket: WeiboImageLoader.SizeBucket
    }

    private func load() async {
        guard let url else {
            phase = .failed
            return
        }
        if let cached = WeiboImageLoader.shared.cachedImage(for: url, bucket: bucket) {
            onImage?(cached)
            phase = .loaded(cached)
            return
        }
        phase = .loading
        let image = await WeiboImageLoader.shared.image(for: url, needsAuth: needsAuth, bucket: bucket)
        guard !Task.isCancelled else { return }
        if let image { onImage?(image) }
        phase = image.map { .loaded($0) } ?? .failed
    }
}
