import SwiftUI

// MARK: - 全屏媒体呈现中心（糊屏/关不掉修复，视图层）

/// 图片查看器与视频播放器全屏盖页曾经各自挂在信息流卡的行上：
/// LazyVStack 行随时会被回收/重建，盖页失去宿主就成孤儿——关不掉
/// （模拟器 100% 复现），真机上更阴：盖页视图树已脱离但渲染层残留在
/// 屏幕上，UI 照常接收点击，画面却盖着一层放大的糊图/视频帧
/// （yahaha 真机糊屏的成因）。
///
/// 修法：呈现状态收进本中心（@StateObject 挂在 ContentView 根，永不
/// 回收），盖页修饰符也挂在根视图上——宿主生命周期与窗口同寿，
/// SwiftUI 的盖页管理不再有行回收这条死亡通道。卡片只管
/// `mediaPresenter.showPhoto(...)` / `.showVideo(...)`。
/// @MainActor：呈现全是 UI 侧调用，同时满足 Swift 6 下跨闭包捕获的
/// Sendable 纪律（v1.8c openURL 展开分派要在 Task 里捕获它）。
@MainActor
final class MediaPresenter: ObservableObject {
    @Published var viewer: PhotoViewerPayload?
    @Published var video: VideoPayload?
    /// 「在微博上打开」的 Safari 页：同一病——sheet 挂行上一样会孤儿化。
    @Published var safari: SafariURL?

    func showPhoto(media: [WeiboMedia], index: Int) {
        viewer = PhotoViewerPayload(media: media, index: index)
    }

    func showVideo(url: URL) {
        video = VideoPayload(url: url)
    }

    func showSafari(_ url: URL) {
        safari = SafariURL(url)
    }
}
