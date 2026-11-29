import SwiftUI

@main
struct WeiboClient: App {
    /// 设置 → 外观三选（spec §11）：dark/light/system，默认跟随系统。
    /// 与 SettingsSheet 共用一个 AppStorage key。
    @AppStorage("wl.appearance") private var appearance = "system"

    init() {
        // AirFeedback 崩溃上报 + AirTraffic 匿名统计（平台件，一行启动）。
        AirIntegration.start()
        SessionDiagnostics.shared.log("launch", "build \(SessionDiagnostics.buildStamp)")
        // v1.8c：表情表启动装载（磁盘旧表先上岗，后台刷新 /api/emotions；
        // 未登录期拉取失败静默，有旧表用旧表）。
        Task { await EmotionStore.shared.loadTableIfNeeded() }
    }

    private var scheme: ColorScheme? {
        switch appearance {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(scheme)
        }
    }
}
