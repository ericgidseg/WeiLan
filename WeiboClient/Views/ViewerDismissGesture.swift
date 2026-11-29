import SwiftUI
@preconcurrency import UIKit

// MARK: - 大图查看器下滑关闭手势（spec §31.1 v1.8f）

/// 为什么不用 SwiftUI DragGesture：TabView 分页 pan（及页内 ScrollView）
/// 先吃掉触摸流，外层 `.gesture(DragGesture)` 永远等不到识别——真机上
/// 大图只能靠左上角 × 关闭（v1.8e 及之前的实际表现，已确认根因）。
///
/// 架构与边缘返回识别器（HGEdgeBack 一脉）同族：不继承 UIPan，自己
/// 跟踪触点、自己算位移和速度——UIPan 子类化截流已证伪（位移累计只在
/// super 链里发生，拦住 super 就攒不出 translation），而系统对
/// gestureRecognizerShouldBegin 的咨询发生在位移 0.3–2pt 的噪声区，
/// 方向判定写进咨询是赌博。方向判定全部收进识别器内部，位移攒过决策
/// 阈（9pt）时方向已是实信号：
///   · 竖向向下占优（dy ≥ 9 且 dy > 1.2×|dx|）：进识别，画面跟手；
///   · 横向占优先越阈（|dx| ≥ 9 且 |dx| > |dy|）：本轮永久弃权——
///     状态停 .possible 不进排斥链、不占识别位，横滑翻页零干扰，
///     之后手指再竖着拐弯也不复活（spec 仲裁：谁先生效归谁，
///     方向一旦判定就锁死，不许中途换边）；
///   · 都未越阈：继续观察，斜向/犹豫的起手不提前误判。
/// 进 .began 后 UIKit 互斥链自动掐掉竞争的分页 pan——关闭下拖中途
/// 大角度横甩不换页（验收⑤）；反向由弃权保证（验收⑥）。
/// 第二指落下：在飞则 .cancelled 弹回，未进识别则本轮弃权——捏合
/// 接管一切（验收④的另一半）。放大态由 engagementAllowed 在决策
/// 瞬间实况把关：放大中竖拖永远归页内 ScrollView 平移，绝不关闭。

/// 竖向下拖关闭识别器。状态机：idle 观察（.possible）→ 位移过阈定方向 →
/// 进识别 .began → .changed… → .ended / .cancelled；或弃权到底。
final class ViewerDismissGestureRecognizer: UIGestureRecognizer {

    /// 方向决策所需的位移门槛（pt）——此刻位移已是实信号
    var decisionThreshold: CGFloat = 9
    /// 顶栏命中区高度：chrome 可见时落指点在条带内本轮弃权——
    /// ×/计数/菜单行上的拖动不该触发关闭拖拽（spec §31.1 仲裁注；
    /// 采用固定条带的简单正确做法，chrome 隐藏时全区域一视同仁）
    var chromeStripHeight: CGFloat = 110

    /// 决策瞬间实况查询：当前能否进关闭拖拽（未放大）。在决策点读，
    /// 不在安装时固化——放大态在捏合/双击缩放过程中随时变化。
    var engagementAllowed: (() -> Bool)?
    /// chrome 是否可见：可见时顶部条带算按钮命中区，不参与关闭判定
    var chromeVisible: (() -> Bool)?

    /// 当前位移（落指点为原点，识别器 view 坐标）。成交判定以落指
    /// 起算的总行程为准——验收按手指全程位移计（121pt 成交/100pt 弹回）。
    private(set) var dragTranslation: CGPoint = .zero
    /// 当前速度（最近 ~120ms 采样窗口），pt/s，y 向下为正
    private(set) var dragVelocity: CGPoint = .zero

    private var trackedTouch: UITouch?
    private var startX: CGFloat = 0
    private var startY: CGFloat = 0
    /// 本轮已弃权（横向先越阈/第二指/顶栏起手/放大态）——全抬手前不再表态
    private var abandoned = false
    /// 速度采样窗口（时间戳升序）
    private var samples: [(t: TimeInterval, x: CGFloat, y: CGFloat)] = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        // 识别后触摸照常下发：竞争手势已被互斥链掐掉，底层视图不需要
        // 再补一刀 touchesCancelled（与边缘返回识别器同口径）。
        cancelsTouchesInView = false
    }

    override func reset() {
        super.reset()
        trackedTouch = nil
        dragTranslation = .zero
        dragVelocity = .zero
        samples.removeAll()
        // abandoned 故意不在这里清：reset 在终态后立即发生，手指可能
        // 还按在屏上——弃权语义要活到本轮手指全抬（见 touchesEnded）。
    }

    // MARK: 决策窗口保护

    /// pan 类识别器（分页/缩放）即便抢先识别，也无权把我们掐死在
    /// 决策窗口里：它们是不是真能吃竖向拖拽不可控（本案根因就是
    /// 触摸流被抢先消费），只有自己活到攒够位移，方向仲裁才作数。
    /// 我们进识别后照样掐它们（canPrevent 默认 true），互斥方向
    /// 天然只活一个；非 pan 识别器（长按等）维持系统默认。
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
        if other is UIPanGestureRecognizer { return false }
        return super.canBePrevented(by: other)
    }

    // MARK: 触摸跟踪

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        // 全景手指数：同批双指 touchesBegan 只调一次，先后双指分两批——
        // 两种形态都要抓住「第二指」
        let activeCount = event.allTouches?.filter {
            $0.phase != .ended && $0.phase != .cancelled
        }.count ?? touches.count

        if activeCount > 1 {
            // 第二指落下：捏合接管一切——在飞的关闭拖拽作废弹回，
            // 未进识别的本轮弃权到底
            if state == .began || state == .changed {
                state = .cancelled
            }
            abandoned = true
            trackedTouch = nil
            return
        }
        guard let touch = touches.first, trackedTouch == nil else { return }
        trackedTouch = touch
        let p = touch.location(in: view)
        startX = p.x
        startY = p.y
        dragTranslation = .zero
        dragVelocity = .zero
        samples.removeAll()
        recordSample(p, time: touch.timestamp)

        // 顶栏命中区：chrome 可见时落指点在条带内，本轮弃权
        if chromeVisible?() == true, p.y <= chromeStripHeight {
            abandoned = true
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch), let view else { return }
        let p = touch.location(in: view)
        let dx = p.x - startX
        let dy = p.y - startY
        recordSample(p, time: touch.timestamp)
        dragVelocity = computeVelocity()

        switch state {
        case .possible:
            guard !abandoned else { return }
            if dy >= decisionThreshold, dy > abs(dx) * 1.2 {
                // 竖向向下占优（1.2 倍率，spec §31.1 判定口径）——方向是
                // 实信号。放大态在决策瞬间实况把关：竖拖归平移，本轮弃权。
                guard engagementAllowed?() ?? true else {
                    abandoned = true
                    return
                }
                // 进识别前补上当前位移：.began 当帧画面就跟手，不等下一次 move
                dragTranslation = CGPoint(x: dx, y: dy)
                state = .began
            } else if abs(dx) >= decisionThreshold, abs(dx) > abs(dy) {
                // 横向占优先越阈：本轮永久弃权——横滑翻页已占先，
                // 关闭这次不许再进（spec §31.1：不许中途换边）
                abandoned = true
            }
        case .began, .changed:
            dragTranslation = CGPoint(x: dx, y: dy)
            state = .changed
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else {
            clearSequenceIfAllUp(event)
            return
        }
        if let view {
            let p = touch.location(in: view)
            dragTranslation = CGPoint(x: p.x - startX, y: p.y - startY)
            // 抬手点补记采样：按住不动再松手时，采样窗口自然滑空，
            // 速度衰减到零，不会沿用上一次 move 的旧速度误成交
            recordSample(p, time: touch.timestamp)
            dragVelocity = computeVelocity()
        }
        if state == .began || state == .changed {
            state = .ended
        }
        trackedTouch = nil
        clearSequenceIfAllUp(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        if let touch = trackedTouch, touches.contains(touch) {
            if state == .began || state == .changed {
                state = .cancelled
            }
            trackedTouch = nil
        }
        clearSequenceIfAllUp(event)
    }

    /// 本轮手指全抬：弃权标记解禁，下一轮落指重新表态
    private func clearSequenceIfAllUp(_ event: UIEvent?) {
        let activeCount = event?.allTouches?.filter {
            $0.phase != .ended && $0.phase != .cancelled
        }.count ?? 0
        if activeCount == 0 {
            abandoned = false
            samples.removeAll()
        }
    }

    // MARK: 速度估算

    private func recordSample(_ p: CGPoint, time: TimeInterval) {
        samples.append((t: time, x: p.x, y: p.y))
        let cutoff = time - 0.12
        while let first = samples.first, first.t < cutoff {
            samples.removeFirst()
        }
    }

    private func computeVelocity() -> CGPoint {
        guard let first = samples.first, let last = samples.last,
              last.t - first.t > 0.005 else { return .zero }
        let dt = last.t - first.t
        return CGPoint(x: (last.x - first.x) / dt, y: (last.y - first.y) / dt)
    }
}

// MARK: - 识别器安装器

/// 零尺寸探针：把识别器挂到盖页根视图（沿 superview 爬到 window 正
/// 下方那层——整棵盖页视图树都在它内部，图片正中/边缘/黑区起手的
/// 触摸全能见到，验收⑦三区平等由此保证；confirmationDialog 等更
/// 上层的覆盖物不走这里）。装/卸幂等，dismantle 时摘除。
struct ViewerDismissInstaller: UIViewRepresentable {
    /// 决策瞬间实况查询（闭包读 @State 存储，永远是最新值）
    var isZoomed: () -> Bool
    var chromeHidden: () -> Bool
    /// 跟手回调：dragOffset = translation.y（同时驱动偏移/缩放/黑底透明度）
    var onDrag: (CGFloat) -> Void
    /// 收尾回调：translationY / velocityY / 是否被取消（第二指或系统中断）
    var onEnd: (CGFloat, CGFloat, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.isUserInteractionEnabled = false
        let recognizer = ViewerDismissGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePan(_:))
        )
        context.coordinator.recognizer = recognizer
        configure(recognizer, coordinator: context.coordinator)
        view.onMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.installIfNeeded(from: view)
        }
        // makeUIView 时盖页常未进 window：didMoveToWindow 回调是安装的
        // 最可靠时机，updateUIView 里再补装一次双保险（幂等，重复无害）。
        return view
    }

    func updateUIView(_ view: InstallerView, context: Context) {
        configure(context.coordinator.recognizer, coordinator: context.coordinator)
        context.coordinator.installIfNeeded(from: view)
    }

    static func dismantleUIView(_ view: InstallerView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    private func configure(_ recognizer: ViewerDismissGestureRecognizer?, coordinator: Coordinator) {
        coordinator.onDrag = onDrag
        coordinator.onEnd = onEnd
        recognizer?.engagementAllowed = { !isZoomed() }
        recognizer?.chromeVisible = { !chromeHidden() }
    }

    /// 窗口挂载钩子是安装的最可靠时机（makeUIView 时盖页常未进 window）
    final class InstallerView: UIView {
        var onMoveToWindow: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onMoveToWindow?() }
        }
    }

    /// 不标 @MainActor：整个类只被 UIKit 主线程的手势/视图回调驱动
    /// （@preconcurrency 下的非隔离调用点——didMoveToWindow 等——也能
    /// 直接调），与 PhotoSaver 的 nonisolated 处理同宗。强引用持有识别器：
    /// 挂进宿主前它没有别的属主（target 是弱引用，不构成环；dismantle
    /// 时一并 removeTarget 保险）。
    /// @unchecked Sendable：UIKit 的 removeTarget 把 target 标成 sending
    /// 参数，非 Sendable 类型传 self 编译不过——对象全程主线程进出
    /// （手势/视图回调），无并发访问，显式承诺与 PhotoSaver 同款。
    final class Coordinator: NSObject, @unchecked Sendable {
        var onDrag: (CGFloat) -> Void = { _ in }
        var onEnd: (CGFloat, CGFloat, Bool) -> Void = { _, _, _ in }
        var recognizer: ViewerDismissGestureRecognizer?

        @objc func handlePan(_ recognizer: ViewerDismissGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed:
                onDrag(recognizer.dragTranslation.y)
            case .ended:
                onEnd(recognizer.dragTranslation.y, recognizer.dragVelocity.y, false)
            case .cancelled:
                onEnd(recognizer.dragTranslation.y, recognizer.dragVelocity.y, true)
            default:
                break
            }
        }

        /// 幂等安装：宿主 = 盖页根视图（window 正下方那层）
        func installIfNeeded(from view: UIView) {
            guard let recognizer, let host = coverRoot(of: view) else { return }
            if recognizer.view === host { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            host.addGestureRecognizer(recognizer)
        }

        func uninstall() {
            guard let recognizer else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            recognizer.removeTarget(self, action: #selector(handlePan(_:)))
            self.recognizer = nil
        }

        /// 沿 superview 爬到 window 正下方：盖页内容树的根
        private func coverRoot(of view: UIView) -> UIView? {
            guard view.window != nil else { return nil }
            var top = view
            while let parent = top.superview, !(parent is UIWindow) {
                top = parent
            }
            return top
        }
    }
}
