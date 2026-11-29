import SwiftUI
import UIKit

// MARK: - 首页刷新后的位置（阅读设置二级页）

/// 首页「关注」列表刷新后阅读位置设置：
/// - 顶部「刷新演示」卡片直观展示两种模式在刷新前后的视口变化（支持深浅色与减弱动态效果）；
/// - 下方「刷新后」单选卡提供「保留阅读位置」与「回到最新微博」两项，落盘至 `@AppStorage("wl.refreshPosition")`；
/// - 底部附注「仅适用于首页的「关注」列表。」。
struct RefreshPositionSettingsView: View {
    @AppStorage(WLRefreshPosition.storageKey)
    private var rawMode: String = WLRefreshPosition.defaultValue.rawValue

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedMode: WLRefreshPosition {
        WLRefreshPosition(rawValue: rawMode) ?? WLRefreshPosition.defaultValue
    }

    /// 演示阶段：首帧直接落定在 `.after`（打开即见完整效果），随后温和循环演示。
    private enum DemoPhase {
        case before
        case refreshing
        case after
    }

    @State private var phase: DemoPhase = .after
    /// 点击演示区可手动重播一次动画。
    @State private var replaySeed = 0

    private let selectionHaptic = UISelectionFeedbackGenerator()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                demoSection
                optionsSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(Color.wl.bg)
        .navigationTitle("首页刷新后的位置")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(rawMode)-\(replaySeed)") {
            await runDemoLoop()
        }
        #if DEBUG
        .onAppear {
            if let override = ProcessInfo.processInfo.environment["WEILAN_REFRESH_MODE"],
               WLRefreshPosition(rawValue: override) != nil {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    rawMode = override
                }
            }
        }
        #endif
    }

    // MARK: - 刷新演示

    private var demoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("刷新演示")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.wl.t2)
                .padding(.leading, 8)

            VStack(alignment: .leading, spacing: 12) {
                demoTopBar
                demoViewport
                Text(selectedMode.demoFooter)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.wl.t2)
                    .animation(.easeInOut(duration: 0.2), value: selectedMode)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(demoContainerFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.wl.hairline.opacity(0.7), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .onTapGesture {
                guard !reduceMotion else { return }
                replaySeed += 1
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("刷新演示，当前选择\(selectedMode.title)，\(selectedMode.demoFooter)")
        }
    }

    private var demoTopBar: some View {
        HStack(spacing: 6) {
            Text(phaseLabel)
                .font(.system(size: 12))
                .foregroundStyle(Color.wl.t2)
                .id(phaseLabel)
                .transition(.opacity)

            Spacer(minLength: 8)

            Group {
                switch phase {
                case .before:
                    Color.clear.frame(width: 1, height: 14)
                case .refreshing:
                    HStack(spacing: 5) {
                        ProgressView()
                            .scaleEffect(0.65)
                            .tint(Color.wl.t3)
                        Text("正在刷新")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.wl.t3)
                    }
                case .after:
                    HStack(spacing: 4) {
                        Image(systemName: selectedMode == .keepReading ? "arrow.up" : "arrow.up.to.line")
                            .font(.system(size: 11, weight: .medium))
                        Text(selectedMode == .keepReading ? "上方有新微博" : "已回到最新微博")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(Color.wl.t2)
                }
            }
            .id("\(phase)-\(selectedMode.rawValue)")
            .transition(.opacity)
        }
        .frame(height: 18)
        .animation(.easeInOut(duration: 0.25), value: phase)
        .animation(.easeInOut(duration: 0.25), value: selectedMode)
    }

    private var phaseLabel: String {
        switch phase {
        case .before: "刷新前"
        case .refreshing: "刷新中"
        case .after: "刷新后"
        }
    }

    /// 迷你时间线视口：中槽（y = 93）为原阅读位，左侧圆点标示当前焦点卡。
    /// - 保留阅读位置：新帖（小陈）落入上槽，原阅读帖（小林）与圆点定在中槽不动；
    /// - 回到最新微博：新帖（小陈）滑入顶部焦点槽，圆点随之上移对准最新微博，原帖（小林）顺势下移。
    private var demoViewport: some View {
        let viewportHeight: CGFloat = 186
        let stride: CGFloat = 88 // 78pt 卡片 + 10pt 间距

        let hasNewPost = phase == .after
        let jumpTop = selectedMode == .jumpToTop && hasNewPost

        let dotOffsetY: CGFloat = jumpTop ? -24 : 0
        let newPostOffsetY: CGFloat = {
            if !hasNewPost { return -stride * 1.45 }
            return jumpTop ? -24 : -stride
        }()
        let readingPostOffsetY: CGFloat = jumpTop ? (-24 + stride) : 0
        let olderPostOffsetY: CGFloat = jumpTop ? (-24 + stride * 2) : stride

        return HStack(spacing: 12) {
            // 左侧阅读位置指示圆点：始终对准当前焦点卡垂直中线
            Circle()
                .fill(Color.wl.t1)
                .frame(width: 5, height: 5)
                .offset(y: dotOffsetY)
                .frame(width: 14, height: viewportHeight, alignment: .center)
                .animation(.spring(response: 0.55, dampingFraction: 0.86), value: jumpTop)

            ZStack {
                demoCard(
                    author: "小陈",
                    time: "刚刚",
                    body: "分享今天遇见的小事。",
                    focused: jumpTop
                )
                .opacity(hasNewPost ? 1 : 0)
                .offset(y: newPostOffsetY)

                demoCard(
                    author: "小林",
                    time: "10 分钟前",
                    body: "慢慢看，把这一条读完。",
                    focused: !jumpTop
                )
                .offset(y: readingPostOffsetY)

                demoCard(
                    author: "小周",
                    time: "15 分钟前",
                    body: "窗外刚下过一阵小雨。",
                    focused: false
                )
                .opacity(jumpTop ? 0 : 1)
                .offset(y: olderPostOffsetY)
            }
            .frame(maxWidth: .infinity)
            .frame(height: viewportHeight)
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black.opacity(0.32), location: 0.11),
                        .init(color: .black, location: 0.22),
                        .init(color: .black, location: 0.76),
                        .init(color: .black.opacity(0.28), location: 0.89),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .animation(.spring(response: 0.55, dampingFraction: 0.86), value: phase)
            .animation(.spring(response: 0.55, dampingFraction: 0.86), value: selectedMode)
        }
        .frame(height: viewportHeight)
    }

    private func demoCard(author: String, time: String, body: String, focused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(avatarPlaceholderFill)
                    .frame(width: 22, height: 22)
                Text(author)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(focused ? Color.wl.t1 : Color.wl.t2)
                Spacer(minLength: 8)
                Text(time)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.wl.t3)
            }

            Text(body)
                .font(.system(size: 13))
                .foregroundStyle(focused ? Color.wl.t1 : Color.wl.t2)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78, alignment: .leading)
        .background(
            focused ? demoFocusedCardFill : demoSecondaryCardFill,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            if colorScheme == .dark {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        focused ? Color.white.opacity(0.08) : Color.wl.hairline.opacity(0.45),
                        lineWidth: 0.5
                    )
            }
        }
        .shadow(
            color: focused
                ? Color.black.opacity(colorScheme == .dark ? 0.28 : 0.06)
                : .clear,
            radius: 10, x: 0, y: 4
        )
    }

    // MARK: - 刷新后单选组

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("刷新后")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.wl.t2)
                .padding(.leading, 8)

            VStack(spacing: 0) {
                ForEach(Array(WLRefreshPosition.allCases.enumerated()), id: \.element.id) { index, mode in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.wl.hairline)
                            .frame(height: 0.5)
                            .padding(.leading, 16)
                    }
                    optionRow(mode)
                }
            }
            .background(Color.wl.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.wl.hairline.opacity(0.6), lineWidth: 0.5)
                }
            }

            Text("仅适用于首页的「关注」列表。")
                .font(.system(size: 13))
                .foregroundStyle(Color.wl.t2)
                .padding(.leading, 8)
                .padding(.top, 2)
        }
    }

    private func optionRow(_ mode: WLRefreshPosition) -> some View {
        let isSelected = selectedMode == mode
        return Button {
            guard selectedMode != mode else { return }
            selectionHaptic.selectionChanged()
            withAnimation(.easeInOut(duration: 0.2)) {
                rawMode = mode.rawValue
            }
            if !reduceMotion {
                replaySeed += 1
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(mode.title)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.wl.t1)
                    Text(mode.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t2)
                }
                Spacer(minLength: 8)
                selectionIndicator(selected: isSelected)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mode.title)，\(mode.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func selectionIndicator(selected: Bool) -> some View {
        if selected {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.wl.accentOn, Color.wl.accent)
                .frame(width: 24, height: 24)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
        } else {
            Circle()
                .strokeBorder(Color.wl.t3.opacity(0.45), lineWidth: 1.5)
                .frame(width: 21, height: 21)
                .frame(width: 24, height: 24)
        }
    }

    // MARK: - 演示循环与自适应材质色

    /// 首次进入先停在 `.after` 清晰展示落定效果；用户切换模式或点击演示区后
    /// 从 `.before` → `.refreshing` → `.after` 平滑演播，随后温和循环。
    private func runDemoLoop() async {
        if reduceMotion {
            phase = .after
            return
        }
        if replaySeed > 0 {
            phase = .before
            try? await Task.sleep(for: .milliseconds(900))
        } else {
            phase = .after
            try? await Task.sleep(for: .milliseconds(4500))
        }
        while !Task.isCancelled {
            phase = .before
            try? await Task.sleep(for: .milliseconds(1300))
            guard !Task.isCancelled else { break }

            phase = .refreshing
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { break }

            phase = .after
            try? await Task.sleep(for: .milliseconds(3400))
        }
    }

    private var demoContainerFill: Color {
        colorScheme == .dark
            ? Color(red: 0x15 / 255, green: 0x15 / 255, blue: 0x18 / 255)
            : Color(red: 0xEE / 255, green: 0xEE / 255, blue: 0xF1 / 255)
    }

    private var demoFocusedCardFill: Color {
        colorScheme == .dark ? Color.wl.surface2 : Color.wl.surface
    }

    private var demoSecondaryCardFill: Color {
        colorScheme == .dark
            ? Color.wl.surface.opacity(0.85)
            : Color.wl.surface.opacity(0.75)
    }

    private var avatarPlaceholderFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color.black.opacity(0.10)
    }
}

#Preview {
    NavigationStack {
        RefreshPositionSettingsView()
    }
}
