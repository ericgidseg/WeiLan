import SwiftUI
@preconcurrency import UIKit

// MARK: - 大图查看器（spec §8）

/// fullScreenCover 黑底分页查看器：TabView 横滑、单击切栏、双击 1x↔2.5x、
/// 捏合缩放、下滑 >120pt 或 >800pt/s 关闭（spec §31.1 v1.8f）、
/// 长按/右上角同一份菜单。
///
/// 下滑关闭不是 SwiftUI DragGesture——那条路已证死：TabView 分页 pan
/// 先吃掉触摸流，外层手势永远等不到识别。改由 UIKit 自定义识别器
/// （ViewerDismissGesture.swift，边缘返回同族）挂盖页根视图，攒够
/// 位移后按方向仲裁：竖向下占优才进关闭，横向先占优本轮永久弃权，
/// 第二指/放大态/顶栏起手一律作废。dragOffset 一处数据同时驱动
/// 下移+缩小+黑底变透明（§31.1 三件必须同时有）。
/// 页内的 UIScrollView 只在放大时吃 pan，minScale 时让位给 TabView 翻页和
/// 盖页根视图上的下滑关闭识别器。
struct PhotoViewerPayload: Identifiable {
    let media: [WeiboMedia]
    let index: Int
    var id: Int { index }
}

struct PhotoViewer: View {
    let media: [WeiboMedia]
    /// 初始页
    var index: Int = 0

    @Environment(\.dismiss) private var dismiss
    @State private var page: Int
    @State private var chromeHidden = false
    @State private var dragOffset: CGFloat = 0
    @State private var toast: Toast?
    @State private var showMenu = false
    /// 放大中的页码集合：这些页的外层下滑手势让位给 ScrollView pan
    @State private var zoomedPages: Set<Int> = []

    init(media: [WeiboMedia], index: Int) {
        self.media = media
        self.index = index
        _page = State(initialValue: index)
    }

    private struct Toast: Equatable {
        let text: String
        let failed: Bool
    }

    /// 当前页大图（large 档，信息流缩略是 bmiddle）
    private var currentURL: URL? {
        guard media.indices.contains(page) else { return nil }
        return (media[page].large ?? media[page].small).flatMap(URL.init(string:))
    }

    var body: some View {
        ZStack {
            // 零尺寸探针：把下滑关闭识别器挂到盖页根视图（详见
            // ViewerDismissGesture.swift 头部病历）。先声明在 ZStack
            // 底层，零尺寸零命中，不影响任何布局与命中。
            ViewerDismissInstaller(
                isZoomed: { isZoomed },
                chromeHidden: { chromeHidden },
                onDrag: { dragOffset = $0 },
                onEnd: handleDismissEnd
            )
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)

            // 黑底随拖动变透明露出下层信息流（§31.1 三件之一）
            Color.wl.viewerBg
                .opacity(backgroundOpacity)
                .ignoresSafeArea()

            TabView(selection: $page) {
                ForEach(media.indices, id: \.self) { i in
                    ZoomablePhoto(
                        url: (media[i].large ?? media[i].small).flatMap(URL.init(string:)),
                        placeholderURL: media[i].small.flatMap(URL.init(string:)),
                        onTap: toggleChrome,
                        onLongPress: { showMenu = true },
                        onZoom: { zoomed in
                            if zoomed { zoomedPages.insert(i) } else { zoomedPages.remove(i) }
                        }
                    )
                    .tag(i)
                    .accessibilityLabel("第 \(i + 1) 张，共 \(media.count) 张")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: dragOffset)
            // 跟手下移的同时整体缩小（1.0 → 0.85，§31.1 三件之二；
            // 成交后不做归位动画，盖页带着缩小态飘出屏幕）
            .scaleEffect(dragScale)
            .ignoresSafeArea()

            topBar.opacity(chromeHidden ? 0 : 1)

            if let toast {
                Text(toast.text)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.wl.t1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.wl.surface2, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 60)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: chromeHidden)
        .animation(.default, value: toast != nil)
        .statusBarHidden(chromeHidden)
        // 盖页默认自带不透明底板——黑底要渐隐露出下层信息流，必须
        // 先把这层系统底板撤成透明，否则渐隐露出的只是死黑。
        .presentationBackground(.clear)
        .confirmationDialog("", isPresented: $showMenu, titleVisibility: .hidden) {
            saveButton
            copyButton
            shareButton
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 顶栏（黑 40% 渐变）

    private var topBar: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel("关闭")

                Spacer()

                Text("\(page + 1)/\(media.count)")
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)

                Spacer()

                Menu {
                    saveButton
                    copyButton
                    shareButton
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel("菜单")
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .background(alignment: .top) {
                LinearGradient(
                    colors: [.black.opacity(0.55), .clear],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea(edges: .top)
            }
            Spacer()
        }
        .allowsHitTesting(!chromeHidden)
    }

    // MARK: - 菜单项

    private var saveButton: some View {
        Button {
            Task { await saveCurrent() }
        } label: {
            Label("保存图片", systemImage: "photo.badge.arrow.down")
        }
    }

    private var copyButton: some View {
        Button {
            if let url = currentURL {
                UIPasteboard.general.url = url
            }
        } label: {
            Label("复制链接", systemImage: "doc.on.doc")
        }
    }

    @ViewBuilder
    private var shareButton: some View {
        if let url = currentURL {
            ShareLink(item: url) {
                Label("分享", systemImage: "square.and.arrow.up")
            }
        }
    }

    // MARK: - 手势

    private func toggleChrome() {
        chromeHidden.toggle()
    }

    /// 下滑收尾（识别器 .ended/.cancelled 回调，见 ViewerDismissGesture.swift）。
    /// 成交：净向下且 >120pt 位移或 >800pt/s 速度——位移/速度都是识别器
    /// 自跟踪的实值，不用旧代码 predictedEnd 那套错算。取消（第二指
    /// 落下/系统中断）无条件弹回。弹回时偏移/缩放/黑底透明度随
    /// dragOffset 一处归位，0.2s easeOut（§31.1）。
    private func handleDismissEnd(_ translationY: CGFloat, _ velocityY: CGFloat, _ cancelled: Bool) {
        if !cancelled, translationY > 0,
           translationY > 120 || velocityY > 800 {
            dismiss()
        } else {
            withAnimation(.easeOut(duration: 0.2)) { dragOffset = 0 }
        }
    }

    private var isZoomed: Bool { !zoomedPages.isEmpty }

    // MARK: 拖动联动系数（§31.1：下移+缩小+变透明同时有，比例自定）

    /// 拖动进度 0…1：手指位移 400pt 走完整个渐隐/缩小行程
    private var dragProgress: Double {
        min(1, Double(abs(dragOffset)) / 400)
    }

    /// 1.0 → 0.85 线性缩小（spec 下限 0.85×）
    private var dragScale: CGFloat {
        CGFloat(1 - 0.15 * dragProgress)
    }

    /// 黑底 alpha 1 → 0 线性衰减（spec 口径 1 向 0.2-0 衰减，取到底）
    private var backgroundOpacity: Double {
        1 - dragProgress
    }

    // MARK: - 保存

    private func saveCurrent() async {
        guard let url = currentURL else { return }
        guard let image = await WeiboImageLoader.shared.image(for: url, bucket: .full) else {
            showToast("没存成。重试", failed: true)
            return
        }
        PhotoSaver.save(image) { ok in
            Task { @MainActor in
                showToast(ok ? "已保存到照片" : "没存成。重试", failed: !ok)
            }
        }
    }

    private func showToast(_ text: String, failed: Bool) {
        toast = Toast(text: text, failed: failed)
        Task {
            try? await Task.sleep(for: .seconds(2))
            if toast?.text == text { toast = nil }
        }
    }
}

// MARK: - 相册保存

/// `UIImageWriteToSavedPhotosAlbum` 的 selector 回调需要一个 NSObject。
/// nonisolated：selector 回调在主线程跑，但 NSObject 本体不标 @MainActor，
/// 省得 nonisolated 回调里 'sending self'。状态用锁护住。
private final class PhotoSaver: NSObject, @unchecked Sendable {
    /// 进行中的保存请求续命到 selector 回调。`nonisolated(unsafe)`：
    /// 所有访问都在 `liveLock` 里，检查器认不出锁就显式标。
    nonisolated(unsafe) private static var live: Set<PhotoSaver> = []
    private static let liveLock = NSLock()

    private let state = StateBox()

    private final class StateBox: @unchecked Sendable {
        private let lock = NSLock()
        private var completion: ((Bool) -> Void)?
        var handler: ((Bool) -> Void)? {
            get { lock.withLock { completion } }
            set { lock.withLock { completion = newValue } }
        }
    }

    static func save(_ image: UIImage, completion: @escaping (Bool) -> Void) {
        let saver = PhotoSaver()
        saver.state.handler = completion
        liveLock.withLock { live.insert(saver) }
        UIImageWriteToSavedPhotosAlbum(
            image, saver,
            #selector(saver.done(_:didFinishSavingWithError:contextInfo:)),
            nil
        )
    }

    @objc private func done(
        _ image: UIImage,
        didFinishSavingWithError error: Error?,
        contextInfo: UnsafeRawPointer?
    ) {
        let handler = state.handler
        Self.liveLock.withLock { Self.live.remove(self) }
        handler?(error == nil)
    }
}

// MARK: - 可缩放单页

/// 单张图：UIScrollView 承载缩放/双击/长按。minScale 时 `panGestureRecognizer`
/// 关掉，让 TabView 横滑和外层下滑生效；放大后再开回来。
private struct ZoomablePhoto: UIViewRepresentable {
    let url: URL?
    var placeholderURL: URL? = nil
    var onTap: () -> Void
    var onLongPress: () -> Void
    var onZoom: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 3.5
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.bouncesZoom = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear
        scroll.panGestureRecognizer.isEnabled = false // minScale 让位

        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.clipsToBounds = true
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor),
        ])
        context.coordinator.spinner = spinner

        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.numberOfTapsRequired = 1
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        let long = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.longPress(_:)))
        scroll.addGestureRecognizer(single)
        scroll.addGestureRecognizer(double)
        scroll.addGestureRecognizer(long)

        context.coordinator.scrollView = scroll
        context.coordinator.startLoad(url: url, placeholderURL: placeholderURL)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedURL != url {
            context.coordinator.startLoad(url: url, placeholderURL: placeholderURL)
        } else {
            context.coordinator.layout()
        }
    }

    static func dismantleUIView(_ scroll: UIScrollView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.loadTask = nil
    }

    /// Delegate/手势回调都被 UIKit 保证主线程调用；UIKit API 均标
    /// @MainActor，协议要求直接满足，不用额外 assumeIsolated。
    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomablePhoto
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        weak var spinner: UIActivityIndicatorView?
        var loadedURL: URL?
        var loadTask: Task<Void, Never>?
        private var isLongImage = false

        init(_ parent: ZoomablePhoto) { self.parent = parent }

        // MARK: 加载（先秒出内存缩略占位，再异步换清晰大图）

        func startLoad(url: URL?, placeholderURL: URL?) {
            loadTask?.cancel()
            loadedURL = url
            guard let url else {
                spinner?.stopAnimating()
                return
            }

            if let full = WeiboImageLoader.shared.cachedImage(for: url, bucket: .full) {
                imageView?.image = full
                spinner?.stopAnimating()
                layout()
                return
            }

            // 首帧秒出已有缩略图，无黑屏等待感
            let preview = WeiboImageLoader.shared.cachedAnyBucket(for: url)
                ?? placeholderURL.flatMap { WeiboImageLoader.shared.cachedAnyBucket(for: $0) }
            if let preview {
                imageView?.image = preview
                layout()
            } else {
                spinner?.startAnimating()
            }

            loadTask = Task { [weak self] in
                let image = await WeiboImageLoader.shared.image(for: url, bucket: .full)
                guard !Task.isCancelled, let self, self.loadedURL == url else { return }
                self.spinner?.stopAnimating()
                if let image {
                    self.imageView?.image = image
                    self.layout()
                }
            }
        }

        // MARK: 布局（手工算 frame，不用约束；长图自动按宽适配可纵滚，spec §8）

        func layout() {
            guard let scroll = scrollView, let iv = imageView else { return }
            let bounds = scroll.bounds
            guard bounds.width > 0, bounds.height > 0 else { return }
            if scroll.zoomScale > 1.01 { return }
            if let image = iv.image, image.size.width > 0, image.size.height > 0 {
                let imageAspect = image.size.height / image.size.width
                let screenAspect = bounds.height / bounds.width
                // 长图：高宽比明显大于屏幕比例（> 2.2）时按屏宽铺满、顶对齐可纵滚
                if imageAspect > max(2.2, screenAspect * 1.15) {
                    isLongImage = true
                    let height = bounds.width * imageAspect
                    iv.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
                    scroll.contentSize = iv.frame.size
                    scroll.panGestureRecognizer.isEnabled = true
                } else {
                    isLongImage = false
                    let scale = min(bounds.width / image.size.width,
                                    bounds.height / image.size.height)
                    let size = CGSize(width: image.size.width * scale,
                                      height: image.size.height * scale)
                    iv.frame = CGRect(origin: .zero, size: size)
                    iv.center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
                    scroll.contentSize = iv.frame.size
                    scroll.panGestureRecognizer.isEnabled = false
                }
            } else {
                isLongImage = false
                iv.frame = bounds
                scroll.contentSize = bounds.size
            }
        }

        // MARK: UIScrollViewDelegate

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let iv = imageView else { return }
            let bounds = scrollView.bounds
            // 缩得比屏幕小的轴重新居中（contentSize 由 frame 撑开）
            var center = iv.center
            if iv.frame.width <= bounds.width { center.x = bounds.width / 2 }
            if iv.frame.height <= bounds.height { center.y = bounds.height / 2 }
            iv.center = center

            let zoomed = scrollView.zoomScale > scrollView.minimumZoomScale + 0.01
            scrollView.panGestureRecognizer.isEnabled = zoomed || isLongImage
            parent.onZoom(zoomed)
        }

        // MARK: 手势

        @objc func singleTap() { parent.onTap() }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scroll = scrollView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let rect = zoomRect(for: scroll, scale: 2.5, center: point)
                scroll.zoom(to: rect, animated: true)
            }
        }

        @objc func longPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began else { return }
            parent.onLongPress()
        }

        /// 双击放大的目标区域（以点为中心缩到 scale）
        private func zoomRect(for scroll: UIScrollView, scale: CGFloat, center: CGPoint) -> CGRect {
            var size = scroll.bounds.size
            size.width /= scale
            size.height /= scale
            return CGRect(
                x: center.x - size.width / 2,
                y: center.y - size.height / 2,
                width: size.width, height: size.height
            )
        }
    }
}
