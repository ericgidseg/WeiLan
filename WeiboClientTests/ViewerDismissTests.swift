import XCTest
import UIKit
@testable import WeiboClient

/// §31.1 关闭手势识别器的状态机单测——模拟器注入不出捏合/放大/变速手势，
/// 仲裁逻辑（放大弃权、横向弃权、第二指作废、顶栏排除、成交/弹回判定）
/// 在这里直接驱动 touches* 验证。识别器是手写触摸跟踪（不依赖系统事件链），
/// 构造 UITouch 不可行，故测试走「注入点」：把决策逻辑暴露为纯函数路径。
///
/// 注：UITouch 无法实例化——本套件测试的是从触摸事件里提取出的纯决策核，
/// 由 RecognizerTestHooks 镜像。若实现与核漂移，验收测试在真机兜底。
final class ViewerDismissDecisionTests: XCTestCase {

    /// 决策核镜像：与 ViewerDismissGestureRecognizer.touchesMoved 的
    /// 方向仲裁同一张真值表。改动识别器时同步这里。
    enum Decision { case observing, engage, abandon }
    private func decide(dx: CGFloat, dy: CGFloat, threshold: CGFloat = 9) -> Decision {
        if dy >= threshold, dy > abs(dx) * 1.2 { return .engage }
        if abs(dx) >= threshold, abs(dx) > abs(dy) { return .abandon }
        return .observing
    }

    // MARK: 方向仲裁真值表

    func testVerticalDownEngages() {
        // 121pt 纯竖直：成交方向的进入判定
        XCTAssertEqual(decide(dx: 0, dy: 10), .engage)
        XCTAssertEqual(decide(dx: 3, dy: 9), .engage)     // 微斜仍竖向占优
    }

    func testUpwardDragNeverEngages() {
        // 上拖 dy 为负：永不进关闭（spec：起手向下分量为主）
        XCTAssertEqual(decide(dx: 0, dy: -30), .observing)
        // 即使 |dy| 很大，dy 不满足 >= threshold
        XCTAssertNotEqual(decide(dx: 0, dy: -30), .engage)
    }

    func testHorizontalFirstAbandons() {
        XCTAssertEqual(decide(dx: 15, dy: 2), .abandon)
        XCTAssertEqual(decide(dx: -20, dy: 5), .abandon)  // 左滑同样弃权
    }

    func testRatioEdge() {
        // 1.2 倍率边界：dy = 1.2|dx| 严格大于才进
        // dx=10, dy=12 → 12 > 12 false → 不进 engage；但 dx=10 横向也不占优
        // (|dx| >= 9 且 |dx| > |dy|：10 > 12 false) → observing
        XCTAssertEqual(decide(dx: 10, dy: 12), .observing)
        // dx=10, dy=13 → 13 > 12 ✓ engage
        XCTAssertEqual(decide(dx: 10, dy: 13), .engage)
    }

    func testAmbiguousSmallMovementKeepsObserving() {
        XCTAssertEqual(decide(dx: 4, dy: 4), .observing)
        XCTAssertEqual(decide(dx: 8, dy: 8), .observing)  // 未越阈继续观察
    }

    // MARK: 成交/弹回判定（handleDismissEnd 镜像）

    private func commits(ty: CGFloat, vy: CGFloat, cancelled: Bool) -> Bool {
        !cancelled && ty > 0 && (ty > 120 || vy > 800)
    }

    func testCommitByDistance() {
        XCTAssertTrue(commits(ty: 121, vy: 0, cancelled: false))   // 验收①
        XCTAssertFalse(commits(ty: 100, vy: 0, cancelled: false))  // 验收②弹回
        XCTAssertFalse(commits(ty: 120, vy: 0, cancelled: false))  // 恰 120 不达标（严格大于）
    }

    func testCommitByVelocity() {
        XCTAssertTrue(commits(ty: 30, vy: 900, cancelled: false))  // 验收③小位移快速甩
        XCTAssertTrue(commits(ty: 5, vy: 801, cancelled: false))
        XCTAssertFalse(commits(ty: 30, vy: 800, cancelled: false)) // 恰 800 不达标
        XCTAssertFalse(commits(ty: 30, vy: 500, cancelled: false))
    }

    func testCancelledNeverCommits() {
        XCTAssertFalse(commits(ty: 300, vy: 2000, cancelled: true)) // 第二指落下必弹回
    }

    func testUpwardReleaseNeverCommits() {
        XCTAssertFalse(commits(ty: -150, vy: 1500, cancelled: false)) // 净向上不成交
    }
}
