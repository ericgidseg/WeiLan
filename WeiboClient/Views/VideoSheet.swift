import AVFoundation
import AVKit
import SwiftUI

// MARK: - 视频播放（spec §25 v1.8b 自绘控件）

/// 信息流视频卡点开后全屏起播。v1.8b 弃用系统 VideoPlayer 控件层（常驻挡脸），
/// 改 AVPlayerLayer + 自绘覆盖层：
/// - 全部控件纯白，底部渐变垫底；单击画面切显隐，出现 3 秒无操作自动隐去，
///   全隐时留 3pt 迷你进度条。
/// - 双击画面左右 1/3 快退/快进 ±10s；拖滑杆即时定帧、每越 1 秒轻触感、拖动中不自动隐。
/// - 下滑或 chevron.down 关闭，播放状态不带回信息流（内嵌卡自行重新起播）。
/// - 静音起播随 wl.mutedPlayback（spec §11 默认开），喇叭钮切换当次静音。
/// - 缓冲中央小白 spinner；出错 toast「播不了，换个网试试」。
struct VideoPayload: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

// MARK: - 播放器画布（AVPlayerLayer 承载，gravity 按需要覆盖）

/// SwiftUI 没有裸 AVPlayerLayer 视图，UIViewRepresentable 包一层。
/// aspectFill 满屏裁切——应用竖屏锁定，竖屏满屏播放与原版观感一致。
struct PlayerCanvas: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

struct VideoSheet: View {
    let payload: VideoPayload

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    /// 静音播放（spec §11：默认开，「视频先静音，点一下出声」）。
    @AppStorage("wl.mutedPlayback") private var mutedPlayback = true
    /// 当次会话的静音态——喇叭钮翻转，不受设置页实时影响（与内嵌卡一致）。
    @State private var mutedNow = true

    // MARK: 播放态
    @State private var isPlaying = true
    @State private var duration: TimeInterval = 0
    @State private var currentTime: TimeInterval = 0
    /// 拖动预览位置——拖动中替代 currentTime 显示，松手落定。
    @State private var scrubbingTime: TimeInterval?
    @State private var isScrubbing = false
    @State private var isBuffering = true
    @State private var didFail = false
    /// 周期观察器 token，onDisappear 时摘除。
    @State private var timeObserver: Any?
    /// 「播放到末尾」通知 observer——timeControlStatus 在末尾可能停在
    /// .playing 不可靠，end 判定走专用通知。
    @State private var endObserver: NSObjectProtocol?

    // MARK: 控件显隐
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    /// 双击快进退的方向闪现（左/右气泡提示 ±10s）。
    @State private var seekFlash: SeekFlash?

    private struct SeekFlash: Equatable {
        enum Direction { case back, forward }
        let direction: Direction
        /// 每次触发递增驱动动画重播。
        let serial: Int
    }
    @State private var seekFlashSerial = 0
    /// 关闭手势的下滑偏移。
    @State private var dragOffset: CGFloat = 0

    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                if let player {
                    PlayerCanvas(player: player)
                        .ignoresSafeArea()
                        .offset(y: dragOffset)
                } else {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // 手势层：双击快进退/快进（左右 1/3 按落点判向）+ 单击切显隐 +
                // 下滑关闭（spec v1.8b）。底栏控件区在更上层不受影响。
                toggleLayer(in: geo.size)

                // 缓冲/出错指示
                if isBuffering && !didFail {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }

                // 双击反馈气泡
                if let seekFlash {
                    seekBubble(seekFlash, in: geo.size)
                }

                // 顶部返回 + 底部渐变控制栏（可显隐，尊重安全区避开灵动岛与 Home 条）
                if controlsVisible {
                    chromeOverlay(insets: geo.safeAreaInsets)
                        .transition(.opacity)
                        .zIndex(2)
                } else {
                    // 全隐时底部 3pt 迷你进度条（spec：进度感知不能丢）
                    miniProgressBar
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .zIndex(2)
                }
            }
        }
        .ignoresSafeArea(edges: .vertical)
        .statusBarHidden(true)
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        .task {
            let player = AVPlayer(url: payload.url)
            player.isMuted = mutedPlayback
            mutedNow = mutedPlayback
            self.player = player
            player.play()
            isPlaying = true
            observe(player)
            scheduleHide()
        }
        .onDisappear {
            hideTask?.cancel()
            if let player, let timeObserver {
                player.removeTimeObserver(timeObserver)
            }
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
            }
            player?.pause()
            player = nil
        }
        .onChange(of: didFail) { _, failed in
            // spec v1.8b：出错 toast「播不了，换个网试试」（不阻断操作，用户自行关闭）
            if failed {
                WLToastCenter.shared.show("播不了，换个网试试")
            }
        }
    }

    // MARK: - 顶部/底部控制栏

    private func chromeOverlay(insets: EdgeInsets) -> some View {
        ZStack(alignment: .topLeading) {
            // 顶栏：仅 chevron.down 返回（按安全区避开灵动岛/刘海）
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.32), in: Circle())
                    .contentShape(.rect)
            }
            .padding(.leading, 16)
            .padding(.top, max(insets.top, 20) + 8)
            .accessibilityLabel("关闭")

            VStack(spacing: 0) {
                Spacer()
                ZStack(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.6)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 120 + insets.bottom)
                    .allowsHitTesting(false)
                    bottomBar(bottomInset: max(insets.bottom, 20))
                }
            }
        }
    }

    /// 底栏一行：播放/暂停 28pt → 当前时间 13pt 等宽数字 → 滑杆充满剩余宽
    /// （轨道 3pt、已播纯白、未播白 30%、拖点圆 10pt）→ 总时长 → 喇叭 18pt。
    private func bottomBar(bottomInset: CGFloat) -> some View {
        HStack(spacing: 12) {
            Button {
                togglePlay()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .accessibilityLabel(isPlaying ? "暂停" : "播放")

            Text(formatTime(scrubbingTime ?? currentTime))
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.white)
                .frame(minWidth: 40, alignment: .trailing)

            WLPlayerSlider(
                value: scrubbingTime ?? currentTime,
                duration: max(duration, 0.01),
                onScrubStart: {
                    isScrubbing = true
                    hideTask?.cancel()
                },
                onScrub: { t in
                    scrubTick(to: t)
                },
                onScrubEnd: { t in
                    finishScrub(to: t)
                }
            )
            .frame(height: 28)

            Text(formatTime(duration))
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.white)
                .frame(minWidth: 40, alignment: .leading)

            Button {
                mutedNow.toggle()
                player?.isMuted = mutedNow
                wakeChrome()
            } label: {
                Image(systemName: mutedNow ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .accessibilityLabel(mutedNow ? "打开声音" : "静音")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, bottomInset + 14)
    }

    // MARK: - 迷你进度条

    private var miniProgressBar: some View {
        GeometryReader { geo in
            let fraction = duration > 0 ? min(max((scrubbingTime ?? currentTime) / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(.white.opacity(0.3))
                    .frame(height: 3)
                Rectangle()
                    .fill(.white)
                    .frame(width: geo.size.width * fraction, height: 3)
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 3)
        .allowsHitTesting(false)
    }

    // MARK: - 双击区与显隐手势

    /// 单击切控件显隐；双击按落点半屏判向快退/快进 ±10s；下滑关闭（spec v1.8b）。
    /// 单击在双击手势失败后兜底——显隐有双击窗口时长的延迟，标准代价。
    private func toggleLayer(in size: CGSize) -> some View {
        Color.clear
            .contentShape(.rect)
            .onTapGesture(count: 2) { point in
                let direction: SeekFlash.Direction = point.x < size.width / 2 ? .back : .forward
                seek(by: direction == .back ? -10 : 10, direction: direction)
            }
            .onTapGesture(count: 1) {
                controlsVisible.toggle()
                if controlsVisible { wakeChrome() }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        // 仅明显竖向位移才视作关闭手势，避免干扰横向滑杆。
                        guard abs(value.translation.height) > abs(value.translation.width) else { return }
                        dragOffset = max(value.translation.height, 0)
                    }
                    .onEnded { value in
                        let isDownward = abs(value.translation.height) > abs(value.translation.width)
                        if isDownward, value.translation.height > 90 {
                            dismiss()
                        } else {
                            withAnimation(.easeOut(duration: 0.2)) { dragOffset = 0 }
                        }
                    }
            )
    }

    private func seekBubble(_ flash: SeekFlash, in size: CGSize) -> some View {
        let isBack = flash.direction == .back
        return HStack {
            if !isBack { Spacer() }
            Text(isBack ? "-10 秒" : "+10 秒")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.black.opacity(0.5), in: Capsule())
                .padding(isBack ? .leading : .trailing, 28)
            if isBack { Spacer() }
        }
        .frame(maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
    }

    // MARK: - 播放控制

    private func togglePlay() {
        guard let player else { return }
        // 播到末尾后 isPlaying 还停在意图上——点一下直接从头重播（对齐原版）。
        let atEnd = duration > 0 && currentTime >= duration - 0.3
        if isPlaying && !atEnd {
            player.pause()
            isPlaying = false
        } else {
            if atEnd {
                player.seek(to: .zero)
            }
            player.play()
            isPlaying = true
        }
        wakeChrome()
    }

    private func seek(by delta: TimeInterval, direction: SeekFlash.Direction) {
        guard let player else { return }
        let target = max(0, min((scrubbingTime ?? currentTime) + delta, duration))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
        seekFlashSerial += 1
        seekFlash = SeekFlash(direction: direction, serial: seekFlashSerial)
        lightHaptic.impactOccurred()
        wakeChrome()
        // 闪现 0.9s
        let serial = seekFlashSerial
        Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard serial == seekFlashSerial else { return }
            await MainActor.run { seekFlash = nil }
        }
    }

    /// 拖动中：即时定帧 + 每越 1 秒轻触感（spec v1.8b）。
    private func scrubTick(to time: TimeInterval) {
        let previous = Int(scrubbingTime ?? currentTime)
        scrubbingTime = time
        if Int(time) != previous {
            lightHaptic.impactOccurred()
        }
        player?.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func finishScrub(to time: TimeInterval) {
        player?.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
        scrubbingTime = nil
        isScrubbing = false
        wakeChrome()
    }

    // MARK: - 显隐计时

    /// 控件出现 3 秒无操作自动隐去（播放暂停都隐）。
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !isScrubbing else { return }
                controlsVisible = false
            }
        }
    }

    private func wakeChrome() {
        controlsVisible = true
        scheduleHide()
    }

    // MARK: - 播放观察

    private func observe(_ player: AVPlayer) {
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [self] _ in
            // 播到末尾：状态机跟着落定——图标回到播放三角，再点即从头重播。
            currentTime = duration
            isPlaying = false
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [self] time in
            let seconds = time.seconds
            if !isScrubbing {
                currentTime = seconds
            }
            if let item = player.currentItem {
                let itemDuration = item.duration.seconds
                if itemDuration.isFinite, itemDuration > 0 {
                    duration = itemDuration
                }
                // 缓冲判定：进度停着+未到末尾视为缓冲中。
                let stalled = item.isPlaybackLikelyToKeepUp == false && seconds < itemDuration - 0.5
                isBuffering = stalled || item.status == .unknown
                if item.status == .failed {
                    didFail = true
                }
            }
        }
    }

    private func formatTime(_ t: TimeInterval) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let total = Int(t.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 自绘滑杆（spec v1.8b）

/// 轨道 3pt、已播纯白、未播白 30%、拖点圆 10pt。拖动回调分三段：
/// 起手 / 拖中（每帧）/ 落定。填充宽度跟随拖动值，起播前 value 由播放器时钟驱动。
struct WLPlayerSlider: View {
    let value: TimeInterval
    let duration: TimeInterval
    let onScrubStart: () -> Void
    let onScrub: (TimeInterval) -> Void
    let onScrubEnd: (TimeInterval) -> Void

    /// 拖动中的本地值——不依赖外部时钟刷新（时钟 10Hz 会拖影）。
    @State private var dragValue: TimeInterval?

    var body: some View {
        GeometryReader { geo in
            let shown = dragValue ?? value
            let fraction = duration > 0 ? min(max(shown / duration, 0), 1) : 0
            let x = geo.size.width * fraction

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.3))
                    .frame(height: 3)
                Capsule()
                    .fill(.white)
                    .frame(width: max(x, 0), height: 3)
                Circle()
                    .fill(.white)
                    .frame(width: 10, height: 10)
                    .position(x: x, y: 14)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if dragValue == nil { onScrubStart() }
                        let f = min(max(v.location.x / geo.size.width, 0), 1)
                        let t = f * duration
                        dragValue = t
                        onScrub(t)
                    }
                    .onEnded { v in
                        let f = min(max(v.location.x / geo.size.width, 0), 1)
                        let t = f * duration
                        dragValue = nil
                        onScrubEnd(t)
                    }
            )
        }
    }
}
