import SwiftUI

// MARK: - 未支持卡片兜底

/// card_type != 9 的卡片先降级成一行 surface 占位（spec §15），
/// 文案「暂不支持的内容，在微博上查看」，点击跳 m.weibo.cn scheme/URL。
///
/// ```swift
/// UnsupportedCardRow(cardType: card.cardType, scheme: card.scheme) { url in
///     // url 多是 https 链接，丢给 SafariSheet 或 openURL
/// }
/// ```
struct UnsupportedCardRow: View {
    let cardType: Int
    let scheme: String?
    let openURL: (String) -> Void

    var body: some View {
        if cardType == 9 {
            // 9 是标准微博卡片，不该走到这个兜底
            EmptyView()
        } else {
            Button {
                guard let scheme, !scheme.isEmpty else { return }
                openURL(scheme)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "safari")
                        .font(.footnote)
                        .foregroundStyle(Color.wl.t3)
                        .accessibilityHidden(true)
                    Text("暂不支持的内容，在微博上查看")
                        .font(.footnote)
                        .foregroundStyle(Color.wl.t2)
                    Spacer()
                    if canOpen {
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(Color.wl.t3)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.wl.nestedSurface,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.wl.nestedBorder, lineWidth: 0.5)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .accessibilityLabel("暂不支持的内容，在微博上查看")
            .accessibilityHint(canOpen ? "双击在微博打开" : "")
        }
    }

    private var canOpen: Bool {
        scheme.map { !$0.isEmpty } ?? false
    }
}

// MARK: - 在网页打开

/// 小号「在浏览器打开」按钮，详情页 / 设置页等处复用（spec §6 菜单项：浏览器打开）。
struct OpenInWebButton: View {
    var title: LocalizedStringKey = "在浏览器打开"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "safari")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

#Preview {
    ZStack {
        Color.wl.canvas.ignoresSafeArea()
        VStack {
            UnsupportedCardRow(cardType: 11, scheme: "https://m.weibo.cn") { _ in }
            UnsupportedCardRow(cardType: 42, scheme: nil) { _ in }
            OpenInWebButton {}
        }
        .padding()
    }
}
