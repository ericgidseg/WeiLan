import SwiftUI
import UIKit

// MARK: - 首页频道自定义弹层

/// 首页频道管理 sheet（`自定义频道`）：
/// - 我的频道：支持右侧原生拖柄排序（`.onMove`）、左侧一键移除（锁定项「关注」保留不可删）、
///   轻点频道行直达该频道并收起弹层；
/// - 添加自定义标签：输入任意关键词或话题，作为首页独立标签浏览（空值禁用、重名 toast 提示）；
/// - 更多频道：3 列自适应胶囊网格，轻点 `+` 快速添加到「我的频道」，含未启用的自定义标签。
struct HomeChannelManageSheet: View {
    @ObservedObject var store: HomeChannelStore
    /// 轻点已启用频道行后回调（由宿主切换至该频道），随后自动收起弹层。
    var onSelectChannel: ((HomeChannel) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var customInput = ""
    @FocusState private var isCustomInputFocused: Bool

    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)

    private let chipColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    init(
        store: HomeChannelStore,
        onSelectChannel: ((HomeChannel) -> Void)? = nil
    ) {
        _store = ObservedObject(wrappedValue: store)
        self.onSelectChannel = onSelectChannel
    }

    private var trimmedCustomInput: String {
        customInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmitCustomInput: Bool {
        !trimmedCustomInput.isEmpty
    }

    private var disabledCustomChannels: [HomeChannel] {
        store.customChannels.filter { !store.isEnabled($0.id) }
    }

    private var availableChannels: [HomeChannel] {
        store.availableBuiltInChannels + disabledCustomChannels
    }

    var body: some View {
        NavigationStack {
            List {
                myChannelsSection
                addCustomTopicSection
                moreChannelsSection
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(20)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Color.wl.bg)
            .environment(\.editMode, .constant(.active))
            .navigationTitle("自定义频道")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("恢复默认") {
                        resetToDefaults()
                    }
                    .font(.system(size: 15))
                    .foregroundStyle(Color.wl.t2)
                    .accessibilityLabel("恢复默认频道")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.wl.accent)
                    .accessibilityLabel("完成")
                }
            }
            // sheet 覆盖根 overlay，需在 sheet 内独立铺一份 WLToastOverlay
            .overlay(alignment: .bottom) { WLToastOverlay() }
        }
        .presentationBackground(Color.wl.bg)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .tint(Color.wl.accent)
    }

    // MARK: - Section 1: 我的频道

    private var myChannelsSection: some View {
        Section {
            ForEach(store.enabledChannels) { channel in
                enabledChannelRow(channel)
                    .listRowBackground(Color.wl.surface)
                    .listRowSeparatorTint(Color.wl.hairline)
                    .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 14))
                    .deleteDisabled(true)
            }
            .onMove { source, destination in
                selectionHaptic.selectionChanged()
                store.move(fromOffsets: source, toOffset: destination)
            }
        } header: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("我的频道")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.wl.t1)
                    Text("\(store.enabledChannels.count)")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.wl.t3)
                }
                Text("长按右侧拖动排序，轻点进入，至少保留「关注」")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.wl.t2)
            }
            .textCase(nil)
            .padding(.bottom, 4)
        }
    }

    private func enabledChannelRow(_ channel: HomeChannel) -> some View {
        HStack(spacing: 8) {
            // 左侧固定 32pt 槽位：锁定项展示锁标，其余展示一键移除钮，避免贴近右侧拖柄误触
            if channel.isLocked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.wl.t3)
                    .frame(width: 32, height: 44)
                    .accessibilityHidden(true)
            } else {
                Button {
                    disableChannel(channel)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 19))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, Color.wl.danger)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("移除\(channel.title)频道")
                .accessibilityHint("从我的频道中移除")
            }

            Button {
                selectChannel(channel)
            } label: {
                HStack(spacing: 8) {
                    Text(channel.title)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.wl.t1)
                        .lineLimit(1)

                    if channel.isLocked {
                        channelBadge("默认", highlighted: false)
                    } else if !channel.isBuiltIn {
                        channelBadge("自定义", highlighted: true)
                    }

                    Spacer(minLength: 8)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(enabledRowAccessibilityLabel(for: channel))
            .accessibilityHint("轻点切换到\(channel.title)频道")
            .modifier(CustomDeleteAccessibilityAction(isCustom: !channel.isBuiltIn && !channel.isLocked) {
                deleteCustomTopic(channel)
            })
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 40 }
        .contextMenu {
            if !channel.isLocked {
                Button {
                    disableChannel(channel)
                } label: {
                    Label("移出我的频道", systemImage: "minus.circle")
                }
                if !channel.isBuiltIn {
                    Button(role: .destructive) {
                        deleteCustomTopic(channel)
                    } label: {
                        Label("永久删除标签", systemImage: "trash")
                    }
                }
            }
        }
    }

    private func channelBadge(_ title: String, highlighted: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(highlighted ? Color.wl.accent : Color.wl.t2)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                highlighted
                    ? Color.wl.accent.opacity(colorScheme == .dark ? 0.16 : 0.11)
                    : Color.wl.surface2,
                in: Capsule()
            )
            .accessibilityHidden(true)
    }

    // MARK: - Section 2: 添加自定义标签

    private var addCustomTopicSection: some View {
        Section {
            HStack(spacing: 10) {
                TextField("输入关键词或话题，如 摄影、上海", text: $customInput)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.wl.t1)
                    .tint(Color.wl.accent)
                    .submitLabel(.done)
                    .focused($isCustomInputFocused)
                    .onSubmit {
                        submitCustomTopic()
                    }
                    .accessibilityLabel("输入自定义标签名称")

                if !customInput.isEmpty {
                    Button {
                        customInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.wl.t3)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("清空输入")
                }

                Button {
                    submitCustomTopic()
                } label: {
                    Text("添加")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(canSubmitCustomInput ? Color.wl.accentOn : Color.wl.t3)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(
                            canSubmitCustomInput ? Color.wl.accent : Color.wl.surface2,
                            in: Capsule()
                        )
                }
                .buttonStyle(WLPressScaleButtonStyle())
                .disabled(!canSubmitCustomInput)
                .accessibilityLabel(canSubmitCustomInput ? "添加标签\(trimmedCustomInput)" : "添加，已禁用")
            }
            .padding(.vertical, 6)
            .listRowBackground(Color.wl.surface)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 10))
            .deleteDisabled(true)
            .moveDisabled(true)
        } header: {
            Text("添加自定义标签")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.wl.t1)
                .textCase(nil)
                .padding(.bottom, 2)
        } footer: {
            Text("输入任意关键词或话题，作为首页独立标签浏览。")
                .font(.system(size: 12))
                .foregroundStyle(Color.wl.t2)
                .padding(.top, 2)
        }
    }

    // MARK: - Section 3: 更多频道

    private var moreChannelsSection: some View {
        Section {
            Group {
                if availableChannels.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.wl.t3)
                            .accessibilityHidden(true)
                        Text("已全部添加到我的频道")
                            .font(.system(size: 14))
                            .foregroundStyle(Color.wl.t3)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("已全部添加到我的频道")
                } else {
                    LazyVGrid(columns: chipColumns, spacing: 8) {
                        ForEach(availableChannels) { channel in
                            availableChannelChip(channel)
                        }
                    }
                }
            }
            .listRowBackground(Color.wl.surface)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            .deleteDisabled(true)
            .moveDisabled(true)
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("更多频道")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.wl.t1)
                if !availableChannels.isEmpty {
                    Text("\(availableChannels.count)")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.wl.t3)
                }
            }
            .textCase(nil)
            .padding(.bottom, 2)
        }
    }

    private func availableChannelChip(_ channel: HomeChannel) -> some View {
        Button {
            enableChannel(channel)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(channel.isBuiltIn ? Color.wl.t2 : Color.wl.accent)
                Text(channel.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.wl.t1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 40)
            .background(Color.wl.surface2, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark
                            ? Color.wl.hairline.opacity(0.75)
                            : Color.wl.hairline.opacity(0.7),
                        lineWidth: 0.5
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(WLPressScaleButtonStyle(scale: 0.96))
        .accessibilityLabel(channel.isBuiltIn ? "添加\(channel.title)频道" : "添加自定义标签\(channel.title)")
        .accessibilityHint(channel.isBuiltIn ? "轻点添加到我的频道" : "轻点添加到我的频道，长按可永久删除")
        .modifier(CustomDeleteAccessibilityAction(isCustom: !channel.isBuiltIn) {
            deleteCustomTopic(channel)
        })
        .contextMenu {
            Button {
                enableChannel(channel)
            } label: {
                Label("添加到我的频道", systemImage: "plus.circle")
            }
            if !channel.isBuiltIn {
                Button(role: .destructive) {
                    deleteCustomTopic(channel)
                } label: {
                    Label("永久删除标签", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Actions

    private func selectChannel(_ channel: HomeChannel) {
        selectionHaptic.selectionChanged()
        onSelectChannel?(channel)
        dismiss()
    }

    private func enableChannel(_ channel: HomeChannel) {
        selectionHaptic.selectionChanged()
        withAnimation(.easeInOut(duration: 0.22)) {
            store.enable(channel)
        }
    }

    private func disableChannel(_ channel: HomeChannel) {
        guard !channel.isLocked else { return }
        lightImpact.impactOccurred()
        withAnimation(.easeInOut(duration: 0.22)) {
            store.disable(id: channel.id)
        }
    }

    private func deleteCustomTopic(_ channel: HomeChannel) {
        guard !channel.isBuiltIn else { return }
        lightImpact.impactOccurred()
        withAnimation(.easeInOut(duration: 0.22)) {
            store.removeCustomTopic(id: channel.id)
        }
    }

    private func submitCustomTopic() {
        let trimmed = trimmedCustomInput
        guard !trimmed.isEmpty else { return }
        var added: HomeChannel?
        withAnimation(.easeInOut(duration: 0.22)) {
            added = store.addCustomTopic(title: trimmed)
        }
        if added != nil {
            selectionHaptic.selectionChanged()
            customInput = ""
            isCustomInputFocused = false
            WLToastCenter.shared.show("已添加「\(trimmed)」")
        } else {
            lightImpact.impactOccurred()
            WLToastCenter.shared.show("已有这个标签了")
        }
    }

    private func resetToDefaults() {
        lightImpact.impactOccurred()
        withAnimation(.easeInOut(duration: 0.22)) {
            store.resetToDefaults()
        }
        WLToastCenter.shared.show("已恢复默认频道")
    }

    private func enabledRowAccessibilityLabel(for channel: HomeChannel) -> String {
        if channel.isLocked {
            return "\(channel.title)，默认频道，不可移除"
        }
        if !channel.isBuiltIn {
            return "\(channel.title)，自定义标签"
        }
        return "\(channel.title)频道"
    }
}

/// 仅为自定义标签附加 VoiceOver「永久删除标签」操作，避免内置频道暴露无效动作。
private struct CustomDeleteAccessibilityAction: ViewModifier {
    let isCustom: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if isCustom {
            content.accessibilityAction(named: "永久删除标签", action)
        } else {
            content
        }
    }
}

#Preview {
    HomeChannelManageSheet(store: HomeChannelStore())
}
