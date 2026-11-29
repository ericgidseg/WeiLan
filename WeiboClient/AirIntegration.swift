// AirIntegration.swift — one-line startup for AirFeedback (crash reports)
// and AirTraffic (anonymous usage stats). Call `AirIntegration.start()`
// once at launch, e.g. in the App's init().

import Foundation
import PostHog

enum AirIntegration {
    /// Runtime ingestion key resolved from Info.plist (`AIRBUILD_API_KEY`) or
    /// process environment (`AIRBUILD_API_KEY`). Empty when unconfigured so
    /// open-source / local builds gracefully no-op without sending requests.
    static var apiKey: String {
        let plistKey = (Bundle.main.object(forInfoDictionaryKey: "AIRBUILD_API_KEY") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !plistKey.isEmpty { return plistKey }
        return ProcessInfo.processInfo.environment["AIRBUILD_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func start() {
        let key = apiKey
        guard !key.isEmpty else { return }

        // AirFeedback 崩溃上报（MetricKit，配置密钥后启动）
        AirCrashReports.start(
            apiKey: key,
            endpoint: "https://apps.air.build/v1/ingest/crashes",
            teamID: ""
        )
        // AirTraffic 统计（匿名模式——不 identify、不关联账号；形状不内容）
        // Note: posthog-ios v4 renamed the config init parameter apiKey → projectToken.
        let config = PostHogConfig(
            projectToken: key,
            host: "https://apps.air.build/traffic"
        )
        config.captureApplicationLifecycleEvents = true
        config.captureScreenViews = false
        config.sessionReplay = false
        config.surveys = false
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        config.personProfiles = .never
        PostHogSDK.shared.setup(config)
    }
}
