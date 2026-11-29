import SwiftUI

// MARK: - 聊天页（spec §18.3 屏 16）

/// 气泡：我侧右 accent 底 accentOn 字、对方左 surface2 底 t1 字；r18、
/// 10×14 内边距、最大宽 76% 屏宽。相邻 >5 分钟插居中 `HH:mm`；
/// dm_type=9 居中灰条；图消息降级成链接行（一期只收发文本）。
/// 底部输入条复用 §17.3 评论条同款：pill `发私信…` + `发送` 胶囊。
struct DMChatView: View {
    @StateObject private var store: DMChatStore
    @Environment(\.openURL) private var openURL
    /// 菜单要的会话原始 scheme（`sinaweibo://messagelist?…`）。
    private let scheme: String?
    @State private var draft = ""
    /// 本地失败泡：`send()` 丢稿时把草稿留在这条上，叹号可点重发（§18.3）。
    /// store 不区分哪条失败——发送是唯一动作，失败的就是最后一条草稿。
    @State private var failedText: String?
    /// `sendFailed` 到达时 draft 已清——发送时先把内容暂存这里。
    @State private var pendingSend: String?

    init(link: DMChatLink) {
        _store = StateObject(wrappedValue: DMChatStore(uid: link.uid, gid: link.gid))
        self.scheme = link.scheme
    }

    /// 当前登录 uid：决定气泡左右（ownUID 没有时退比 `senderID == uid`）。
    private var ownUID: String? { SessionStore.shared.uid }
    /// 导航中 = 对方名（群聊用 data.title）。
    private var peerName: String {
        store.title ?? store.peer?.screenName ?? "私信"
    }

    var body: some View {
        // 气泡最大宽 = 屏宽 76%（spec §18.3）——取外层实测宽。
        GeometryReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    earlierSentinel
                    ForEach(Array(store.messages.enumerated()), id: \.element.id) {
                        index, message in
                        messageBlock(index: index, message: message,
                                     bubbleMax: proxy.size.width * 0.76)
                    }
                    if let failed = failedText {
                        failedBubble(failed, bubbleMax: proxy.size.width * 0.76)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            // 贴底锚定：顶部 prepend 旧消息不跳位置（spec §18.3）。
            .defaultScrollAnchor(.bottom)
        }
        .background(Color.wl.bg)
        .navigationTitle(peerName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // 2026-11-26 菜单定稿（§25.2）：系统紧凑菜单锚定按钮旁。
                Menu {
                    if let uid = store.uid {
                        Button("查看主页") { openURL(WLDeepLink.uidURL(uid)) }
                    }
                    Button("在微博上打开对话") { openOnWeibo() }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.wl.t2)
                }
                .accessibilityLabel("菜单")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        .task { await store.load() }
        .onChange(of: store.sendFailed) { _, failed in
            guard failed else { return }
            store.sendFailed = false
            // 失败不丢稿：刚才那条草稿挂成失败泡，叹号可点重发。
            failedText = pendingSend ?? draft
            pendingSend = nil
            WLToastCenter.shared.show("没发出去。")
        }
        // 真消息落到尾（发出去/收到新的），失败泡让位。
        .onChange(of: store.messages.last?.id) { _, _ in failedText = nil }
        #if DEBUG
        .onAppear {
            // 假数据复核：WEILAN_FAILSEND=1 时摆一条假失败泡（截图失败态）。
            if DebugFixtures.enabled,
               ProcessInfo.processInfo.environment["WEILAN_FAILSEND"] == "1" {
                failedText = "这条假装没发出去"
            }
        }
        #endif
    }

    // MARK: - 消息块（时间行 + 气泡）

    /// 相邻 >5 分钟插居中 `HH:mm` 11 t3（首条也画一行）。
    @ViewBuilder
    private func messageBlock(index: Int, message: DMMessage,
                              bubbleMax: CGFloat) -> some View {
        let previous = index > 0 ? store.messages[index - 1] : nil
        let showTime = previous.flatMap { prev in
            guard let a = prev.createdAt, let b = message.createdAt else { return true }
            return b.timeIntervalSince(a) > 5 * 60
        } ?? true

        if showTime, let date = message.createdAt {
            Text(WLTime.hhmm(date))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Color.wl.t3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }

        if message.isSystemNotice {
            // dm_type=9：居中灰条，不画气泡
            Text(message.plainText)
                .font(.system(size: 12))
                .foregroundStyle(Color.wl.t3)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color.wl.surface2, in: Capsule())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        } else {
            bubbleRow(index: index, message: message, bubbleMax: bubbleMax,
                      previousIncomingRun: incomingRunEnded(at: index))
        }
    }

    /// 「对方首泡带头像」判定：上一条连续对方消息的末位下标。
    /// 当前 index 不是对方连续段的第一条 → 收 28pt 占位。
    private func incomingRunEnded(at index: Int) -> Bool {
        guard index > 0 else { return false }
        let prev = store.messages[index - 1]
        guard !prev.isSystemNotice, !prev.isOutgoing(ownUID: ownUID) else { return false }
        // 对方段内还要跨过时间行：上一条与本条 >5min 也算新段。
        if let a = prev.createdAt, let b = store.messages[index].createdAt,
           b.timeIntervalSince(a) > 5 * 60 {
            return false
        }
        return true
    }

    // MARK: - 气泡

    /// 我侧右 accent/accentOn、对方左 surface2/t1；对方首泡左挂 28 头像，
    /// 同会话连续段后续泡用 28 占位对齐。
    private func bubbleRow(index: Int, message: DMMessage, bubbleMax: CGFloat,
                           previousIncomingRun: Bool) -> some View {
        let outgoing = message.isOutgoing(ownUID: ownUID)
        return HStack(alignment: .top, spacing: 8) {
            if outgoing {
                Spacer(minLength: 40)
                bubble(message, outgoing: true, bubbleMax: bubbleMax)
            } else {
                if !previousIncomingRun, let url = senderAvatar(message) {
                    RemoteImage(url: url, aspect: 1, bucket: .avatar)
                        .frame(width: 28, height: 28)
                        .clipShape(Circle())
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }
                bubble(message, outgoing: false, bubbleMax: bubbleMax)
                Spacer(minLength: 40)
            }
        }
        .padding(.bottom, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            (outgoing ? "我：" : "\(senderName(message))：")
                + String((message.isImage ? "[图片] " : "") + message.plainText).prefix(80)
        )
    }

    private func bubble(_ message: DMMessage, outgoing: Bool,
                        bubbleMax: CGFloat) -> some View {
        Group {
            if message.isImage {
                // 图片消息一期降级成链接行（spec §18.3）
                if let url = message.imageURL.flatMap(URL.init(string:)) {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            Image(systemName: "photo")
                                .font(.system(size: 15))
                            Text("[图片]")
                                .font(.system(size: 15))
                                .underline()
                        }
                    }
                    .accessibilityLabel("[图片]")
                } else {
                    Text("[图片]")
                        .font(.system(size: 15))
                        .underline()
                }
            } else {
                Text(bubbleText(message, outgoing: outgoing))
                    .font(.system(size: 15))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(outgoing ? Color.wl.accentOn : Color.wl.t1)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(outgoing ? Color.wl.accent : Color.wl.surface,
                    in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            if !outgoing {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Color.wl.hairline.opacity(0.75), lineWidth: 0.5)
            }
        }
        .frame(maxWidth: bubbleMax, alignment: outgoing ? .trailing : .leading)
    }

    /// 正文富文本：#/@/链接对方侧 accent、我侧 accentOn 下划线（深色 #0C0C0E 对比 6.9:1、浅色纯白，
    /// 修复深色模式白字压蓝底仅 3.0:1 低于 WCAG 4.5:1 的对比度缺陷）。
    private func bubbleText(_ message: DMMessage, outgoing: Bool) -> AttributedString {
        var text = WLText.attributed(from: message.textHTML)
        guard outgoing else { return text }
        text.foregroundColor = Color.wl.accentOn
        for run in text.runs where run[WLAccentRunAttribute.self] == true {
            text[run.range].foregroundColor = Color.wl.accentOn
            text[run.range].underlineStyle = .single
        }
        return text
    }

    /// 发送失败：本地占位泡（accent 底）+ 右上红叹号点重发（§18.3）。
    private func failedBubble(_ text: String, bubbleMax: CGFloat) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 40)
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(Color.wl.accentOn)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.wl.accent.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 18))
                .frame(maxWidth: bubbleMax, alignment: .trailing)
                .overlay(alignment: .topTrailing) {
                    Button {
                        Task {
                            failedText = nil
                            await store.send(text)
                        }
                    } label: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.wl.danger)
                            .background(Circle().fill(Color.wl.bg).padding(2))
                            .offset(x: 8, y: -8)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("发送失败，双击重发")
                }
        }
        .padding(.bottom, 6)
        .accessibilityLabel("发送失败，双击重发")
    }

    // MARK: - 顶部「加载更早」

    /// 拉到顶触发 `loadEarlier`（游标）——小 spinner，底部锚定不跳位置。
    private var earlierSentinel: some View {
        Group {
            if store.isLoadingEarlier {
                ProgressView()
                    .tint(Color.wl.accent)
                    .padding(.vertical, 10)
            } else if !store.reachedEnd, !store.messages.isEmpty {
                Color.clear
                    .frame(height: 1)
                    .onAppear { Task { await store.loadEarlier() } }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 底部输入条（§17.3 评论条同款：pill + 发送胶囊）

    private var inputBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.wl.hairline).frame(height: 0.5)
            HStack(spacing: 10) {
                TextField("发私信…", text: $draft)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.wl.t1)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(Color.wl.surface2, in: Capsule())
                    .accessibilityLabel("私信输入框")

                Button(action: send) {
                    Text("发送")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(canSend ? Color.wl.accentOn : Color.wl.t2.opacity(0.6))
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .background(
                            canSend ? Color.wl.accent : Color.wl.surface2,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(canSend ? "发送" : "发送，已禁用")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color.wl.surface)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !store.isSending
    }

    /// 成功气泡就地追加尾部（store.send 回包 append）；失败留给
    /// `sendFailed` → toast + 本地失败泡。
    private func send() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pendingSend = text
        Task { await store.send(text) }
        draft = ""
        failedText = nil
    }

    // MARK: - 菜单动作

    /// 「在微博上打开对话」：会话行带来的 sinaweibo scheme 优先，
    /// 没有就退网页版私信页。
    private func openOnWeibo() {
        if let scheme, let url = URL(string: scheme),
           UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
            return
        }
        openURL(URL(string: "https://m.weibo.cn/message/chat")!)
    }

    // MARK: - 发送者资料（消息体常不内嵌 user，从 data.users 表补）

    private func sender(_ message: DMMessage) -> WeiboUser? {
        if message.isOutgoing(ownUID: ownUID) { return nil }
        if let sid = message.senderID { return store.users[sid] }
        return store.peer
    }

    private func senderName(_ message: DMMessage) -> String {
        sender(message)?.screenName ?? peerName
    }

    private func senderAvatar(_ message: DMMessage) -> URL? {
        sender(message)?.avatar.flatMap(URL.init(string:))
    }
}
