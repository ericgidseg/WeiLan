import SwiftUI
import UIKit

// MARK: - 左缘右滑返回恢复（spec §28 v1.8d：自绘顶栏只画外观不许接管手势）

/// 用户真机反馈「app 还要加上左侧右划退到上一级」。
///
/// 病因：微澜多处页面用 `.toolbar(.hidden, for: .navigationBar)` 隐藏系统栏
/// 自绘顶栏（首页双栏切换器、详情/主页/搜索等）——UIKit 的
/// `interactivePopGestureRecognizer` 在导航栏隐藏时被系统判定禁用，
/// 且这个禁用对整个导航栈生效：哪怕推进去的页面系统栏是可见的，
/// 左缘右滑也滑不动。iPhone 通用手感必须恢复。
///
/// 标准修法：给手势识别器换上一个「只看栈里是否真有上一级」的委托——
/// 左缘发起的右滑永远交还系统做返回。与横滑切栏/切榜不冲突（spec §28）：
/// 这个手势识别器自带左缘热区约束，内容区中部发起的横扫根本走不到它。
///
/// 挂法：在每个 NavigationStack 根内容里垫一个零尺寸 UIViewController，
/// 沿响应链找到所属 UINavigationController 换委托（幂等，换过一次不再动）。
@MainActor
private final class PopGestureEnablerDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav = gestureRecognizer.view as? UINavigationController else { return true }
        // 栈里真有上一级才放行；根页面左缘右滑不做任何事。
        return nav.viewControllers.count > 1
    }

    // 不和任何其他手势（横向分页扫动等）强制同时识别——系统默认的
    // 左缘热区判定已经足够隔离：横扫起点不在左缘的根本不会触发它。
}

private struct EdgeSwipeBackEnabler: UIViewControllerRepresentable {
    @MainActor
    final class ProbeViewController: UIViewController {
        /// 委托实例必须常驻（手势识别器的 delegate 是弱引用）。
        private static let delegate = PopGestureEnablerDelegate()

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            arm()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            arm()
        }

        /// 沿响应链找所属 UINavigationController，给 pop 手势换委托。幂等。
        private func arm() {
            var responder: UIResponder? = view.next
            var nav: UINavigationController?
            while let r = responder {
                if let found = r as? UINavigationController {
                    nav = found
                    break
                }
                responder = r.next
            }
            guard let nav, let pop = nav.interactivePopGestureRecognizer else { return }
            guard !(pop.delegate is PopGestureEnablerDelegate) else { return }
            pop.delegate = Self.delegate
        }
    }

    func makeUIViewController(context: Context) -> ProbeViewController {
        ProbeViewController()
    }

    func updateUIViewController(_ uiViewController: ProbeViewController, context: Context) {}
}

extension View {
    /// 恢复系统左缘右滑返回（spec §28）。挂在 NavigationStack 根内容上，
    /// 对整个栈生效；零布局影响。
    func wlEnableEdgeSwipeBack() -> some View {
        background {
            EdgeSwipeBackEnabler()
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}
