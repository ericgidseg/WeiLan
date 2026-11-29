import SwiftUI
import UIKit

// MARK: - 写侧 toast（spec §17.5 统一件）

/// 底黑 #1A1A1E 85%、白字 15、r18 高 36、下沿 safe+64、2s 自散；
/// 走 UIAccessibilityAnnouncement 朗读。全局一个中心，哪层 view 调都行——
/// sheet 里的 toast 要在 sheet 自己的 overlay 再铺一份 WLToastOverlay。
@MainActor
final class WLToastCenter: ObservableObject {

    static let shared = WLToastCenter()

    struct Item: Equatable {
        let id: UUID
        let text: String
    }

    @Published private(set) var current: Item?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ text: String) {
        let item = Item(id: UUID(), text: text)
        current = item
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            if self?.current?.id == item.id {
                self?.current = nil
            }
        }
        // spec §17.5：toast 走 UIAccessibilityAnnouncement 朗读
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

/// 挂在屏幕根的 bottom overlay（下沿 safe+64）。`WLToastCenter.shared` 单例
/// 驱动——多处铺 overlay 都安全（谁在上一层谁显示）。
struct WLToastOverlay: View {
    @ObservedObject private var center = WLToastCenter.shared

    var body: some View {
        ZStack {
            if let item = center.current {
                Text(item.text)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .frame(height: 36)
                    .background(
                        Color(white: 0.102).opacity(0.85), // #1A1A1E 85%
                        in: RoundedRectangle(cornerRadius: 18)
                    )
                    .padding(.bottom, 64) // spec §17.5：下沿 safe+64（避悬浮钮）
                    .transition(.opacity)
                    .id(item.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: center.current)
    }
}
