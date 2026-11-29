import SafariServices
import SwiftUI

// MARK: - Safari 兜底页

/// 「在网页打开」的最小 SFSafariViewController 封装。
///
/// 用法：
/// ```swift
/// .sheet(item: $safariURL) { url in SafariSheet(url: url) }
/// ```
struct SafariSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
