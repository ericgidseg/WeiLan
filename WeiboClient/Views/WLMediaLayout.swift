import CoreGraphics
import SwiftUI

// MARK: - 按比例自适应媒体尺寸计算（单图 / 视频 / 多图宫格 / 评论附图）

/// 统一管理信息流、详情、引用转发卡与评论区的图片/视频比例排版规则：
/// - 竖图/竖屏视频（9:16 ~ 4:5）保留自然竖向构图，并平滑约束最大高度与宽度，避免拉爆一屏；
/// - 方图（1:1）取平衡边长；
/// - 横图/横屏视频（4:3 ~ 21:9）占满内容列宽并按真实比例展示，不再粗暴裁成固定 3:2 或 16:9；
/// - 长图（高/宽 > 2.2）采用竖屏预览并顶部对齐裁切，左下角标示「长图」；
/// - 2/3/4 张多图宫格按图片实际朝向微调格比，5~9 图维持经典等方九宫格。
enum WLMediaLayout {

    enum Context: Sendable {
        case feed
        case detail
        case retweet
        case comment
    }

    struct FrameSpec: Equatable, Sendable {
        /// 经安全区间 clamp 后的展示宽高比（宽 / 高）。
        let aspectRatio: CGFloat
        /// 结合最大高度上限推导出的最大宽度（配合 `.aspectRatio(fit)` 使用，零 GeometryReader）。
        let maxWidth: CGFloat
        /// 是否属于竖向长图（高/宽 > 2.2，展示「长图」徽章并采用顶部对齐裁切）。
        let isLongImage: Bool
        /// 是否属于超宽横图（宽/高 > 2.6）。
        let isWidePanorama: Bool

        /// 长图顶对齐露出开头标题/正文，普通图居中裁切。
        var cropAlignment: Alignment { isLongImage ? .top : .center }
    }

    /// 长图阈值：宽/高 < 1 / 2.2（即高 > 2.2 × 宽）。
    static let longImageThreshold: CGFloat = 1.0 / 2.2
    /// 超宽全景图阈值：宽/高 > 2.6。
    static let widePanoramaThreshold: CGFloat = 2.6

    // MARK: - 单图比例

    static func singleImage(ratio rawRatio: CGFloat?, context: Context) -> FrameSpec {
        let validRatio = rawRatio.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let ratio = validRatio ?? (4.0 / 3.0)

        let (minAspect, maxAspect, portraitMaxH, squareMaxH, hardMaxW): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat?) = {
            switch context {
            case .feed:
                return (9.0 / 16.0, 2.20, 330, 272, nil)
            case .detail:
                return (9.0 / 16.0, 2.20, 420, 360, nil)
            case .retweet:
                return (0.62, 2.00, 236, 206, nil)
            case .comment:
                return (0.65, 1.75, 152, 132, 168)
            }
        }()

        let clamped = min(max(ratio, minAspect), maxAspect)
        let maxHeight = interpolatedMaxHeight(
            clampedRatio: clamped,
            portraitMaxH: portraitMaxH,
            squareMaxH: squareMaxH
        )
        let derivedMaxW = maxHeight * clamped
        let finalMaxW = hardMaxW.map { min($0, derivedMaxW) } ?? derivedMaxW

        return FrameSpec(
            aspectRatio: clamped,
            maxWidth: finalMaxW,
            isLongImage: validRatio.map { $0 < longImageThreshold } ?? false,
            isWidePanorama: validRatio.map { $0 > widePanoramaThreshold } ?? false
        )
    }

    // MARK: - 视频比例

    static func video(ratio rawRatio: CGFloat?, context: Context) -> FrameSpec {
        let validRatio = rawRatio.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let ratio = validRatio ?? (16.0 / 9.0)

        let (minAspect, maxAspect, portraitMaxH, squareMaxH): (CGFloat, CGFloat, CGFloat, CGFloat) = {
            switch context {
            case .feed:
                return (9.0 / 16.0, 2.20, 340, 276)
            case .detail:
                return (9.0 / 16.0, 2.20, 420, 360)
            case .retweet, .comment:
                return (0.62, 2.00, 240, 208)
            }
        }()

        let clamped = min(max(ratio, minAspect), maxAspect)
        let maxHeight = interpolatedMaxHeight(
            clampedRatio: clamped,
            portraitMaxH: portraitMaxH,
            squareMaxH: squareMaxH
        )

        return FrameSpec(
            aspectRatio: clamped,
            maxWidth: maxHeight * clamped,
            isLongImage: false,
            isWidePanorama: false
        )
    }

    // MARK: - 多图宫格自适应单格比例

    /// 根据图片数量与已知宽高比集合，计算多图宫格的共享单格比例：
    /// - 2 图：在 0.78（竖图双拼）~ 1.25（横图双拼）间自适应；
    /// - 3 图：全竖图用 0.82，全横图用 1.12，混排用 1.0；
    /// - 4 图（2×2）：在 0.82 ~ 1.25 间自适应；
    /// - 5~9 图：保持经典 1:1 等方九宫格。
    static func gridTileAspect(count: Int, knownRatios: [CGFloat]) -> CGFloat {
        let valid = knownRatios.filter { $0.isFinite && $0 > 0 }
        guard !valid.isEmpty else { return 1.0 }

        switch count {
        case 2:
            let avg = valid.map { min(max($0, 0.65), 1.50) }.reduce(0, +) / CGFloat(valid.count)
            return min(max(avg, 0.78), 1.25)
        case 3:
            if valid.count == 3, valid.allSatisfy({ $0 < 0.86 }) {
                return 0.82
            }
            if valid.count == 3, valid.allSatisfy({ $0 > 1.35 }) {
                return 1.12
            }
            return 1.0
        case 4:
            let avg = valid.map { min(max($0, 0.65), 1.50) }.reduce(0, +) / CGFloat(valid.count)
            return min(max(avg, 0.82), 1.25)
        default:
            return 1.0
        }
    }

    /// 连续单调高度上限插值：ratio ≤ 0.72 取 `portraitMaxH`，0.72…1.0 平滑过渡至 `squareMaxH`，
    /// 保证宽随宽高比单调递增、高单调递减且无任何阶跃跳动。
    private static func interpolatedMaxHeight(
        clampedRatio: CGFloat,
        portraitMaxH: CGFloat,
        squareMaxH: CGFloat
    ) -> CGFloat {
        let t = min(max((clampedRatio - 0.72) / (1.0 - 0.72), 0), 1)
        return portraitMaxH + (squareMaxH - portraitMaxH) * t
    }
}
