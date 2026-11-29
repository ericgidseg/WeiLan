import SwiftUI
import UIKit

// MARK: - 微澜色板（docs/weilan-design.md §1）

/// 深色优先、浅色同给；唯一主色微澜蓝 #3E9FD8 只做认证/链接/选中/加载。
/// 用法：`Color.wl.surface`、`Text(...).foregroundStyle(Color.wl.t2)`
enum WL {
    static func dyn(_ dark: UInt32, _ light: UInt32) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        }
    }
}

private extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    enum wl {
        /// 页面底（仅用于分组设置/管理页如「我的」、设置项、频道管理）
        static let bg = Color(uiColor: WL.dyn(0x0C0C0E, 0xF5F5F7))
        /// Level 0：信息流 / 详情 / 主页 / 搜索 / 转发链 / 消息中心主画布与顶栏底
        static let canvas = Color(uiColor: WL.dyn(0x0C0C0E, 0xFFFFFF))
        /// 浮层胶囊、输入底栏表面
        static let surface = Color(uiColor: WL.dyn(0x1C1C1F, 0xFFFFFF))
        /// Level 1：引用转发微博卡、引用上下文（浅色微沉中性灰白、深色轻抬升）
        static let cardSurface = Color(uiColor: WL.dyn(0x161619, 0xF7F7F9))
        /// Level 1：引用卡片与浮层细描边
        static let cardBorder = Color(uiColor: WL.dyn(0x2B2B30, 0xE8E8EC))
        /// Level 2：二级内嵌容器（楼中楼回复块、引用卡内兜底/已删占位、内嵌媒体占位）
        static let nestedSurface = Color(uiColor: WL.dyn(0x202025, 0xEFEFF3))
        /// Level 2：二级内嵌容器细描边
        static let nestedBorder = Color(uiColor: WL.dyn(0x32323A, 0xE2E2E8))
        /// 胶囊/占位/输入胶囊底
        static let surface2 = Color(uiColor: WL.dyn(0x262629, 0xF2F2F4))
        /// 分隔线
        static let hairline = Color(uiColor: WL.dyn(0x2E2E32, 0xE3E3E6))
        /// 区块轻分隔带（如详情正文与评论区过渡）
        static let dividerBand = Color(uiColor: WL.dyn(0x141417, 0xF4F4F6))
        /// 主文字
        static let t1 = Color(uiColor: WL.dyn(0xF2F2F4, 0x151517))
        /// 次级（来源/时间/计数）
        static let t2 = Color(uiColor: WL.dyn(0x9C9CA3, 0x5B5B60))
        /// 轻元信息（发布时间/来源/IP属地，深浅模式均保证清晰对比）
        static let meta = Color(uiColor: WL.dyn(0x8E8E96, 0x8E8E93))
        /// 占位/禁用/骨架
        static let t3 = Color(uiColor: WL.dyn(0x63636A, 0xA2A2A8))
        /// 链接/话题/加载/选中（微澜蓝）
        static let accent = Color(uiColor: WL.dyn(0x3E9FD8, 0x1F7FBB))
        /// accent 上的文字
        static let accentOn = Color(uiColor: WL.dyn(0x0C0C0E, 0xFFFFFF))
        /// 微博认证徽章暖橙
        static let verified = Color(uiColor: WL.dyn(0xFF9F1C, 0xF5820B))
        /// 收藏星标激活色
        static let starActive = Color(uiColor: WL.dyn(0xFFAC33, 0xF59E0B))
        /// 点赞红心激活色
        static let likeActive = Color(uiColor: WL.dyn(0xFF4D6A, 0xE53955))
        /// 错误/退出登录
        static let danger = Color(uiColor: WL.dyn(0xFF453A, 0xD70015))
        /// 大图查看器底（恒黑）
        static let viewerBg = Color.black
    }
}

// MARK: - 共享轻量交互与分页驱动件

/// 轻按微缩按钮样式（FAB / 主 CTA 共用）：0.96× 微缩 + 柔和透明度变化，不弹跳。
struct WLPressScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 分页进度独立观察器：把 60–120fps 的横滑进度变化隔离在顶栏指示器内部，
/// 避免宿主页面（FeedView / WLTrendPager）与列表每帧整棵重算。
@MainActor
final class WLPagerProgress: ObservableObject {
    @Published var fraction: CGFloat = 0
}

/// 认证用户暖橙 V 徽章（信息流/引用卡/详情页共用，对齐现代微博卡片视觉）。
struct WLVerifiedBadge: View {
    var size: CGFloat = 14

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.wl.verified, Color(uiColor: WL.dyn(0xFF7A00, 0xE86200))],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            VerifiedVMark()
                .stroke(
                    Color.white,
                    style: StrokeStyle(
                        lineWidth: max(1.4, size * 0.135),
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
                .padding(size * 0.27)
                .offset(y: size * 0.03)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private struct VerifiedVMark: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX + rect.width * 0.08, y: rect.minY + rect.height * 0.12))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.08))
            p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.08, y: rect.minY + rect.height * 0.12))
            return p
        }
    }
}

/// 「微澜」极简水纹徽记：三道冷蓝青同心细弧，仅用于欢迎页与关于页品牌区。
struct WLRippleMark: View {
    var size: CGFloat = 56

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Color.wl.accent.opacity(0.18), lineWidth: 1.25)
                .frame(width: size, height: size)
            Circle()
                .strokeBorder(Color.wl.accent.opacity(0.42), lineWidth: 1.5)
                .frame(width: size * 0.66, height: size * 0.66)
            Circle()
                .fill(Color.wl.accent)
                .frame(width: size * 0.24, height: size * 0.24)
        }
        .accessibilityHidden(true)
    }
}
