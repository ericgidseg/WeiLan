import SwiftUI
@preconcurrency import UIKit

// MARK: - 底栏单击回顶 / 双击回顶+刷新（spec §31.2 v1.8f）

/// 三件套：
/// - `TabReselectCenter`：双击判窗/成交/触觉反馈的时序中枢，ContentView 持实例，
///   首页/趋势订阅它的 scroll token（每次根页重选递增——只驱回顶）与
///   refresh token（仅双击成交递增——延迟补刷当前栏/榜）。
/// - `WLTabTapRecognizer`：窗口级被动 tap 观察器——永不离 .possible、
///   不拦截不消费，落指瞬间就地快照「命中标签/选中态/path 判空」三元组，
///   干净抬指才上报。
/// - `TabTapSpy`：零交互安装器（ViewerDismissInstaller 同族挂法），把
///   识别器挂上 window，幂等装卸。
///
/// 为什么不是 UITabBarController 委托钩子（v1.8f 真机验证推翻的第一版）：
/// iOS 27 的 SwiftUI TabView 是原生实现，视图树里根本没有
/// UITabBarController——委托永远装不上，而且「系统单击回顶/pop-to-root」
/// 这类 UIKit-era 行为也不存在：单击回顶与深页 pop 全部由我们补位承担。
///
/// §31.2 验收口径逐条落点（同前版，不重复）——判窗/三击近似/清零规则
/// 见 TabReselectCenter 各注。

/// 双击判窗与成交分发中心。不标 @MainActor：全部驱动来自 UIKit 主线程的
/// 触摸回调与 SwiftUI body/订阅闭包，与 ViewerDismissGestureRecognizer
/// 一系的 Coordinator 同款非隔离口径（@preconcurrency 下也能直接调）。
final class TabReselectCenter: ObservableObject {
    /// 首页根页重选计数——每次根页重选都递增（单击/双击首击/成交击一视同仁）：
    /// 只驱回顶，绝不碰网络。iOS 27 没有系统单击回顶（SwiftUI 原生底栏），
    /// 这条通道就是单击回顶的全部实现，不是补位。
    @Published private(set) var timelineScrollToken = 0
    /// 趋势根页重选计数（同上）。
    @Published private(set) var trendingScrollToken = 0
    /// 首页双击成交计数——FeedView 订阅：递增即延迟刷当前栏。
    @Published private(set) var timelineRefreshToken = 0
    /// 趋势双击成交计数——WLTrendPager 订阅：递增即延迟刷当前榜。
    @Published private(set) var trendingRefreshToken = 0

    /// 双击间隔上限（§31.2 判窗原文）。
    private static let window: TimeInterval = 0.4
    /// 新一轮首击候选：(标签, 时间戳)。nil = 序列清零（无进行中的一组）。
    private var pending: (tab: Int, at: TimeInterval)?

    /// 底栏 tap 上报入口（识别器抬指直调；三元组全是落指瞬间的快照）。
    func noteTabTap(tab: Int, reselected: Bool, pathEmpty: Bool) {
        guard reselected, pathEmpty else {
            // 换标签或 pop-to-root：都不是回顶意图。清零重来——「点到别的
            // 标签则两次都按单击处理」；pop 导航的下一击不应继承旧时间戳。
            pending = nil
            return
        }
        // 根页重选一律回顶（单击也在内——iOS 27 无系统行为，这是唯一通道）。
        switch tab {
        case 0: timelineScrollToken += 1
        case 1: trendingScrollToken += 1
        default:
            break // 「我的」不做任何事（§31.2）
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let pending, pending.tab == tab, now - pending.at <= Self.window {
            // 第二击成交：消费掉这一组（清零——第三击起重新计首击，
            // 「三击及以上无语义」的实现近似，见文件头注）。
            self.pending = nil
            fire(tab: tab)
        } else {
            // 首击（或超时重开）——只记时间戳不刷新：单击绝不能带网络请求。
            pending = (tab, now)
        }
    }

    /// 成交：轻触觉确认 + 对应标签刷新 token 递增（刷新由订阅方延迟落地）。
    /// 「我的」不做任何事（§31.2）——token 与触觉都不发：没有后续的确认
    /// 只会骗用户以为刷了什么。
    private func fire(tab: Int) {
        SessionDiagnostics.shared.log("tab", "双击成交 tab=\(tab)")
        switch tab {
        case 0:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            timelineRefreshToken += 1
        case 1:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            trendingRefreshToken += 1
        default:
            break
        }
    }
}

// MARK: - 窗口级被动 tap 观察器

/// 自定义 UIGestureRecognizer（v1.8f 第三轮实证修正）：【必须进入识别状态
/// 才能持续收到触摸】。真机日志铁证：永不离 .possible 时 UIKit 只把
/// touchesBegan 送来「试探」，moved/ended 与后续 tap 序列一律停止投递——
/// tap1 快照打完即死。修正口径（与真机验证过的 ViewerDismissGestureRecognizer
/// 同宗）：底部条带内落指立即进 .began，干净抬指转 .ended（UIKit 自动回
/// .possible），被掐转 .cancelled；带外落指旁观不进识别（本来就不需要
/// 追踪）。进识别无拦截效果：cancelsTouchesInView=false + delays* 全 false，
/// tab 按钮的 UIControl 事件不是手势、与识别状态互不相干；滚动/点击均不衰减。
/// 三件事不变：
/// 1. touchesBegan：落指瞬间就地快照——命中标签辨认、选中态、path 判空；
/// 2. touchesMoved/Ended：移动超阈/多指/超时长即作废，干净抬指才算 tap；
/// 3. 上报：抬指确认干净后交出落指时快照的三元组。
final class WLTabTapRecognizer: UIGestureRecognizer {

    /// 落指瞬间实况查询：当前选中的标签索引（0=首页 1=趋势 2=我的）。
    /// 闭包读 SwiftUI State 存储直通最新值（ViewerDismiss 同款活读模式）。
    var snapshotSelection: (() -> Int)?
    /// 落指瞬间实况查询：指定标签的导航栈是否在根页。
    var snapshotPathEmpty: ((_ tab: Int) -> Bool)?
    /// tap 上报：(命中标签索引, 是否重选, 落指时该栈是否在根页)。
    /// 命中不在任何标签上不上报。
    var onTap: ((_ tab: Int, _ reselected: Bool, _ pathEmpty: Bool) -> Void)?

    /// 位移作废阈（pt）——超过即视为滚动/拖动起手，不是 tap。
    private static let moveSlop: CGFloat = 12
    /// 底栏几何带高度（pt）：iPhone 底栏 49pt 栏体 + 主屏幕指示区 ≈ 83pt，
    /// iOS 26 玻璃浮栏再留浮动余量。只有带内落指才进识别/辨认/打点。
    private static let bottomBandHeight: CGFloat = 100
    /// 按压时长上限（s）——长压抬指不算 tap。
    private static let maxDuration: TimeInterval = 0.9

    private var trackedTouch: UITouch?
    private var startPoint: CGPoint = .zero
    private var startTime: TimeInterval = 0
    /// 落指瞬间快照的三元组——抬指时世界已变（切换/pop），只有这份快照可信。
    private var snapshotTab: Int = -1
    private var snapshotReselected = false
    private var snapshottedPathEmpty = true
    private var invalidated = false

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    // MARK: 互斥链豁免（v1.8f 第四轮实证病根）

    /// 进 .began 后系统照样不投递 ended——底栏区域存在系统/ SwiftUI 的
    /// 手势识别器抢先或同批识别，互斥链把我们掐进 .failed，失败态的
    /// 识别器不再收任何触摸（第四轮实证：began 到了 ended 永远缺席）。
    /// 双向豁免：我们永不被掐（canBePrevented false），也永不掐别人
    /// （canPrevent false——我们是纯观察器，没有排斥任何手势的语义，
    /// 底栏点击/滚动/长按一切照常）。与 ViewerDismissGestureRecognizer
    /// 的 pan 豁免同宗，但这里更强：观察器连非 pan 也不该有胜负。
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let activeCount = event.allTouches?.filter {
            $0.phase != .ended && $0.phase != .cancelled
        }.count ?? touches.count
        guard let touch = touches.first, let view else { return }
        let point = touch.location(in: view)
        let inBand = point.y >= view.bounds.height - Self.bottomBandHeight
        if activeCount > 1 {
            // 第二指落下：本轮作废（捏合/多指语义都不归底栏 tap）。
            // trackedTouch 不清——它的 ended 还会来，届时统一收尾复位状态。
            if trackedTouch != nil { invalidated = true }
            return
        }
        guard trackedTouch == nil else { return }
        guard inBand else {
            // 带外落指旁观：不进识别（持续投递只认识别状态，见类头注）
            // 不辨认——带外本来与底栏无关。
            return
        }
        trackedTouch = touch
        startPoint = point
        startTime = touch.timestamp
        invalidated = false
        snapshotTab = -1
        // 持续投递的入场券：立即进识别状态。无拦截效果（cancels=false），
        // 但 moved/ended/cancelled 从此必达（第三轮真机实证）。
        state = .began
        // 全部快照在落指瞬间就地完成——辨认 + 选中态 + path 判空。
        if let tab = identifyTab(at: point, in: view) {
            snapshotTab = tab
            let selected = snapshotSelection?() ?? -1
            snapshotReselected = (tab == selected)
            snapshottedPathEmpty = snapshotPathEmpty?(tab) ?? true
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch), let view else { return }
        let p = touch.location(in: view)
        if abs(p.x - startPoint.x) > Self.moveSlop || abs(p.y - startPoint.y) > Self.moveSlop {
            invalidated = true
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else {
            // 非跟踪指的抬指（多指序列已在 began 里作废）——无需动作；
            // 跟踪指的 ended 必定送达（.began 状态保证），届时统一收尾。
            return
        }
        // 本轮触摸序列到此为止：无论成交与否都转 .ended（识别结束），
        // UIKit 自动把状态归回 .possible。tap 是否成立由上报与否表达。
        state = .ended
        let tab = snapshotTab
        let resel = snapshotReselected
        let pathEmpty = snapshottedPathEmpty
        let wasInvalidated = invalidated
        let duration = touch.timestamp - startTime
        trackedTouch = nil
        invalidated = false
        snapshotTab = -1
        guard tab >= 0 else { return }
        guard !wasInvalidated else { return }
        guard duration <= Self.maxDuration else { return }
        onTap?(tab, resel, pathEmpty)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        state = .cancelled
        trackedTouch = nil
        invalidated = false
        snapshotTab = -1
    }

    /// UIKit 在 .ended/.cancelled/.failed 落定后自动 reset 归位 .possible——
    /// 这里只兜底清干净（正常路径 touchesEnded 已清）。
    override func reset() {
        super.reset()
        trackedTouch = nil
        invalidated = false
        snapshotTab = -1
    }
    // MARK: 命中辨认

    /// 辨认落指点属于哪枚底栏标签（v1.8f 第三轮真机实证定调）。
    /// 实证链：_UITabButton[首页标签] < … < UITabBar[Tab Bar] < … <
    /// UITransitionView < UIWindow——三条铁律：
    /// 1. label 主路成立：_UITabButton 携带 a11y label「首页标签」，
    ///    读到即最硬证据，直接采信；
    /// 2. UITransitionView 是根控制器【常驻】包装（与盖页无关！）——
    ///    「呈现容器否决」会杀死每一次正常 tap，已废弃；
    /// 3. 真正的判别信号是链上有无底栏构件（类名含 "TabBar"：
    ///    UITabBar/_UITabBarItemPlatterView/_UIBottomTabBarGroupView……）：
    ///    底栏盖住的区域里任何落指的命中链必穿过它；盖页/内容区的 tap
    ///    链上绝不会有它。几何兜底只在底栏构件在链时启用——链上没有
    ///    底栏构件的带内落指就是没点到底栏（栏被收起/被盖页遮住），
    ///    不辨认。内容区误报因此结构性消失，旧的 scrollview/外来文案
    ///    两道否决一并退役（它们防的情形已被「无底栏构件」覆盖）。
    private func identifyTab(at point: CGPoint, in view: UIView) -> Int? {
        guard let deepest = view.hitTest(point, with: nil) else { return nil }
        var labelMatch: Int?
        var hitTabChrome = false
        var node: UIView? = deepest
        while let current = node {
            let className = String(describing: type(of: current))
            if className.contains("TabBar") { hitTabChrome = true }
            switch current.accessibilityLabel {
            case "首页标签": labelMatch = 0
            case "趋势": labelMatch = 1
            case "我的": labelMatch = 2
            default: break
            }
            node = current.superview
        }
        if let labelMatch { return labelMatch }
        guard hitTabChrome else { return nil }
        // 底栏构件在链但 label 缺席（防御性兜底）：x 三等分几何判定。
        let third = view.bounds.width / 3
        let index = third > 0 ? Int(point.x / third) : -1
        guard (0...2).contains(index) else { return nil }
        return index
    }

}

// MARK: - 识别器安装器（ViewerDismissInstaller 同族挂法）

/// 零交互探针：把观察器挂到 window 上——底栏在 SwiftUI 原生实现里的宿主
/// 层次逐版本在变，window 是唯一恒定的覆盖点。探针视图不吃命中
/// （isUserInteractionEnabled=false）且不限零尺寸——全尺寸铺在背景里
/// 提高「SwiftUI 真的实例化它」的确定性（零尺寸 representable 是否实例化
/// 无文档承诺；横向尺寸不影响任何东西，反正不命中不绘制）。
/// 装/卸幂等，dismantle 时摘除。
struct TabTapSpy: UIViewRepresentable {
    /// 落指瞬间实况查询当前选中标签索引（ContentView 注入，读 State 活存储）。
    var snapshotSelection: () -> Int
    /// 落指瞬间实况查询指定标签导航栈是否在根页。
    var snapshotPathEmpty: (_ tab: Int) -> Bool
    /// tap 上报：(命中标签, 是否重选, 落指时该栈是否在根页)。
    var onTap: (_ tab: Int, _ reselected: Bool, _ pathEmpty: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        let recognizer = WLTabTapRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.noop(_:))
        )
        context.coordinator.recognizer = recognizer
        configure(recognizer, coordinator: context.coordinator)
        view.onMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.installIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {
        configure(context.coordinator.recognizer, coordinator: context.coordinator)
        context.coordinator.installIfNeeded(from: view)
    }

    static func dismantleUIView(_ view: InstallerView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    private func configure(_ recognizer: WLTabTapRecognizer?, coordinator: Coordinator) {
        recognizer?.snapshotSelection = snapshotSelection
        recognizer?.snapshotPathEmpty = snapshotPathEmpty
        recognizer?.onTap = onTap
    }

    /// 窗口挂载钩子是安装的最可靠时机（makeUIView 时探针常未进 window）。
    final class InstallerView: UIView {
        var onMoveToWindow: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onMoveToWindow?() }
        }
    }

    /// 不标 @MainActor：整个类只被 UIKit 主线程的手势/视图回调驱动，
    /// 与 ViewerDismissGestureRecognizer.Coordinator 同款非隔离口径。
    /// @unchecked Sendable：对象全程主线程进出，无并发访问，显式承诺
    /// 与 PhotoSaver/ViewerDismiss 同宗。
    final class Coordinator: NSObject, @unchecked Sendable {
        var recognizer: WLTabTapRecognizer?

        /// target-action 只为满足初始化签名：识别器全部逻辑在 touches* 回调里，
        /// 永不离 .possible 也就永远不会触发 action。
        @objc func noop(_ recognizer: WLTabTapRecognizer) {}

        /// 幂等安装：宿主 = window 本身（理由见结构头注）。
        func installIfNeeded(from view: UIView) {
            guard let recognizer, let window = view.window else { return }
            if recognizer.view === window { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            window.addGestureRecognizer(recognizer)
        }

        func uninstall() {
            guard let recognizer else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            recognizer.removeTarget(self, action: #selector(noop(_:)))
            self.recognizer = nil
        }
    }
}
