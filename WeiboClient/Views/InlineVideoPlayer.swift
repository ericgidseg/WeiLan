import AVKit
import SwiftUI

// MARK: - 信息流内嵌自动播放（spec §11「自动播放视频」：默认关，Wi-Fi 限定）

/// 入屏即播、出屏即停的内嵌播放器。系统没有轻量内嵌控件，用
/// AVPlayerLayer 直挂：无控制条（点了照样进全屏播放器，内嵌只负责
/// 「安静地在信息流里动起来」）。
///
/// 约束（全是 spec 既定行为）：
/// - 只在 wl.autoplayVideo 开 + Wi-Fi 时启用，蜂窝永不自动播。
/// - 起播随 wl.mutedPlayback（默认开=静音）；点小喇叭出声，当次会话内
///   不随设置翻转（与全屏播放器同一约定）。
/// - 同时最多一路在播：后入屏的顶掉先入屏的（滚动经过多张视频卡时
///   不会叠着出声/抢解码）。
@MainActor
final class InlineVideoCoordinator {
    static let shared = InlineVideoCoordinator()
    /// 当前在播的会话 token——新会话来踢旧的。
    private(set) var activeToken: UUID?
    private var stopActive: (() -> Void)?

    func claim(_ token: UUID, stop: @escaping () -> Void) {
        if activeToken != token {
            stopActive?()
            activeToken = token
            stopActive = stop
        }
    }

    func release(_ token: UUID) {
        if activeToken == token {
            activeToken = nil
            stopActive = nil
        }
    }
}

@MainActor
struct InlineVideoPlayer: UIViewRepresentable {
    let url: URL
    /// 静音起播（wl.mutedPlayback 快照）
    let muted: Bool
    /// 是否入屏可见（≥60% 由外层判定后传入）
    let visible: Bool
    /// 播放态外报：起播 true、暂停/播完停住 false（VideoCard 据此藏/回播放钮，
    /// spec §6 v1.7 补充）。异步跳到 main 再调，避开 updateUIView 的重入。
    var onPlaybackStateChange: ((Bool) -> Void)? = nil

    @MainActor
    final class Coordinator {
        var player: AVPlayer?
        var token = UUID()
        var playerLayer: AVPlayerLayer?
        var endObserver: NSObjectProtocol?
        var rateObserver: NSKeyValueObservation?
        /// 最近一次外报的播放态——重渲染时 state 重建会再问一遍。
        var lastReportedPlaying: Bool?

        func report(_ playing: Bool, via callback: ((Bool) -> Void)?) {
            guard playing != lastReportedPlaying else { return }
            lastReportedPlaying = playing
            guard let callback else { return }
            DispatchQueue.main.async { callback(playing) }
        }

        func teardown() {
            SessionDiagnostics.shared.log("autoplay", "teardown")
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
            }
            endObserver = nil
            rateObserver = nil
            player?.pause()
            player = nil
            playerLayer?.player = nil
            InlineVideoCoordinator.shared.release(token)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerContainerView {
        PlayerContainerView()
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        let coordinator = context.coordinator
        uiView.playerLayer.videoGravity = .resizeAspectFill
        coordinator.playerLayer = uiView.playerLayer

        if visible {
            if coordinator.player == nil {
                SessionDiagnostics.shared.log("autoplay", "player create \(url.lastPathComponent)")
                let player = AVPlayer(url: url)
                player.isMuted = muted
                uiView.playerLayer.player = player
                coordinator.player = player
                // 播放态外报：rate 非零即在播（缓冲期也报在播——画面层只管藏钮）。
                coordinator.rateObserver = player.observe(\.rate, options: [.new]) { [weak coordinator] _, change in
                    let rate = change.newValue ?? 0
                    Task { @MainActor [weak coordinator] in
                        coordinator?.report(rate != 0, via: onPlaybackStateChange)
                    }
                }
                // 播完回到开头停住（信息流循环感，不起播第二次吵人）
                coordinator.endObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: player.currentItem, queue: .main
                ) { [weak player] _ in
                    player?.seek(to: .zero)
                    player?.pause()
                }
            } else {
                // 会话内出声翻转（点小喇叭）：muted 变了就跟——不重播不抢焦点。
                if coordinator.player?.isMuted != muted {
                    coordinator.player?.isMuted = muted
                }
            }
            // 同时只一路：占位再播
            InlineVideoCoordinator.shared.claim(coordinator.token) { [weak coordinator] in
                coordinator?.player?.pause()
            }
            if InlineVideoCoordinator.shared.activeToken == coordinator.token {
                coordinator.player?.play()
                SessionDiagnostics.shared.log("autoplay", "play() called muted=\(muted)")
            }
        } else {
            // 出屏停+放资源：滚远了再滚回来从头起播，符合「入屏即播」语义
            if coordinator.player != nil {
                coordinator.report(false, via: onPlaybackStateChange)
                coordinator.teardown()
            }
        }
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
