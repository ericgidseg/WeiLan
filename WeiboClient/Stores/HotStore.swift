import Combine
import Foundation
import OSLog

/// 热搜榜（屏 9）。榜单本身不翻页——`refresh` 重拉；`Board` 对应
/// `filter_type` 的五个实测值（api 层注释同款口径）。
@MainActor
final class HotStore: ObservableObject {

    enum Board: String, CaseIterable, Sendable {
        /// 全站
        case realtimehot
        /// 文娱
        case fun
        /// 社会
        case social
        /// 生活
        case lifenav
        /// 个性化
        case mineband
    }

    @Published private(set) var items: [WeiboHotItem] = []
    /// 该 store 服务的榜。v1.8d 起一榜一 store（趋势屏五榜常驻保活，
    /// 横向翻页容器里各榜独立加载/保位），初始化定死后不再变。
    let board: Board
    @Published private(set) var isLoading = false
    @Published private(set) var loaded = false
    @Published var error: WeiboError?

    private let api: WeiboApi
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "HotStore")

    init(api: WeiboApi = .shared, board: Board = .realtimehot) {
        self.api = api
        self.board = board
        #if DEBUG
        if DebugFixtures.enabled {
            // 首帧即结果态，避免骨架→内容切换在 LazyVStack 里留残影。
            items = DebugFixtures.hotItems()
            loaded = true
        }
        #endif
    }

    /// 拉当前榜。board 切换后 view 调这个。
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        error = nil
        #if DEBUG
        if DebugFixtures.enabled {
            items = DebugFixtures.hotItems()
            loaded = true
            return
        }
        #endif
        do {
            items = try await api.hotBoard(filterType: board.rawValue)
            loaded = true
        } catch let e as WeiboError {
            handle(e)
        } catch {
            handle(.transport(error.localizedDescription))
        }
    }

    private func handle(_ error: WeiboError) {

        // 本地生命周期取消（-999/任务掐断）不是网络事实：列表内容不动、
        // 不画错误态——视图销毁时的在飞请求被掐是常态不是病（spec §12）。
        if case .transport(let detail) = error, detail == "cancelled" {
            return
        }
        logger.error("hotBoard failed: \(error.errorDescription ?? "?")")
        if case .needsLogin = error {
            SessionStore.shared.handleNeedsLogin()
        }
        self.error = error
    }
}
