import Foundation
import Network

// MARK: - 网络代价监测（spec §11 省流量/自动播放的 Wi-Fi 门槛）

/// NWPathMonitor 单例：两个开关共一份事实——
/// - 自动播放：只在 Wi-Fi 下播（`.usesInterfaceType(.wifi)`，有线/其他按流量算）
/// - 省流量：蜂窝下降档（`isConstrained || 非 wifi`——isExpensive 在 iOS
///   对普通蜂窝也常为 true，这里用「非 Wi-Fi 即蜂窝」判，个人热点同理省）。
@MainActor
final class NetworkCostMonitor: ObservableObject {
    static let shared = NetworkCostMonitor()

    /// 当前是否 Wi-Fi（ simulator 恒 true；真机蜂窝 false ）
    @Published private(set) var isWiFi = true

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "weilan.network-cost")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            // 「非蜂窝即 Wi-Fi 级」：spec 的约束是蜂窝永不自动播/蜂窝降档，
            // Wi-Fi/有线/模拟器虚拟接口都算畅通档。之前正向枚举 wifi+wired
            // 会把模拟器的虚拟接口误判成蜂窝（自动播放永远不生效）。
            let notCellular = !path.usesInterfaceType(.cellular)
            Task { @MainActor in
                self?.isWiFi = notCellular
            }
        }
        monitor.start(queue: queue)
    }

    /// 省流量降档生效判断：开关开 且 非 Wi-Fi。
    func shouldDowngrade(dataSaverOn: Bool) -> Bool {
        dataSaverOn && !isWiFi
    }

    /// 自动播放允许判断：开关开 且 Wi-Fi。
    func autoplayAllowed(autoplayOn: Bool) -> Bool {
        autoplayOn && isWiFi
    }
}

// MARK: - sinaimg 降档（省流量）

enum SinaimgDowngrade {
    /// sinaimg 系图床按路径分档：信息流小图 mw690（v1.8f 升档后的新常态）→
    /// orj360（省流量仍可用的小图档）。thumbnail 只有 150px 左右（实测 2.9KB），
    /// 真机九宫格上彻底花掉，不再用它做降档目标（2026-11-27 信息流图糊案：
    /// 病根就是缩略档喂不饱高分屏，降档不能重蹈覆辙）。
    /// 命中规则才重写（filename 不变、路径段单换），其余原样返回——
    /// 宁可不降也不造 404。
    static func thumbnailURL(for url: URL) -> URL {
        guard let host = url.host, host.hasSuffix("sinaimg.cn") else { return url }
        var components = url.pathComponents
        // 路径形如 ["", "bmiddle", "abc.jpg"] 或 ["", "large", "abc.jpg"]
        for (i, comp) in components.enumerated() where i < components.count - 1 {
            if ["large", "bmiddle", "mw690", "orj1080", "orj960", "mw1024", "mw2000"].contains(comp) {
                components[i] = "orj360"
                var rebuilt = ""
                for c in components.dropFirst() { rebuilt += "/" + c }
                var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
                parts?.path = rebuilt
                return parts?.url ?? url
            }
        }
        return url
    }
}

// MARK: - 首页「关注」列表刷新后位置策略

/// 首页「关注」列表刷新后的阅读位置选择：
/// - `keepReading`：保留阅读位置，新微博插在上方，尽量停留在当前微博；
/// - `jumpToTop`：回到最新微博，刷新后从顶部最新微博开始阅读。
enum WLRefreshPosition: String, CaseIterable, Sendable, Identifiable {
    case keepReading = "keepReading"
    case jumpToTop = "jumpToTop"

    static let storageKey = "wl.refreshPosition"
    static let defaultValue: WLRefreshPosition = .keepReading

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepReading: "保留阅读位置"
        case .jumpToTop: "回到最新微博"
        }
    }

    var subtitle: String {
        switch self {
        case .keepReading: "刷新后尽量停留在当前微博。"
        case .jumpToTop: "刷新后从最新微博开始阅读。"
        }
    }

    var demoFooter: String {
        switch self {
        case .keepReading: "阅读位置保持不变"
        case .jumpToTop: "自动回到最新微博"
        }
    }
}

// MARK: - 带默认值的开关读取（AppStorage 默认值不落盘，直接读 bool 会把
// 默认开误判成关——object(forKey:) 为 nil 时用规格默认值）

enum WLSettings {
    /// 打开时自动刷新：默认开（spec §11）
    static var autoRefresh: Bool {
        UserDefaults.standard.object(forKey: "wl.autoRefresh") as? Bool ?? true
    }
    /// 回到上次的位置：默认关（spec §11）
    static var restorePosition: Bool {
        UserDefaults.standard.object(forKey: "wl.restorePosition") as? Bool ?? false
    }
    /// 首页「关注」列表刷新后的位置：默认保留阅读位置
    static var refreshPosition: WLRefreshPosition {
        guard let raw = UserDefaults.standard.string(forKey: WLRefreshPosition.storageKey),
              let value = WLRefreshPosition(rawValue: raw)
        else { return WLRefreshPosition.defaultValue }
        return value
    }
    /// 自动播放视频：默认关（spec §11）
    static var autoplayVideo: Bool {
        UserDefaults.standard.object(forKey: "wl.autoplayVideo") as? Bool ?? false
    }
    /// 省流量模式：默认关（spec §11）
    static var dataSaver: Bool {
        UserDefaults.standard.object(forKey: "wl.dataSaver") as? Bool ?? false
    }
    /// 静音播放：默认开（spec §11）
    static var mutedPlayback: Bool {
        UserDefaults.standard.object(forKey: "wl.mutedPlayback") as? Bool ?? true
    }
}
