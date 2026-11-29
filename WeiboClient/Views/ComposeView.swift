import ImageIO
import PhotosUI
import SwiftUI
import UIKit

// MARK: - 发微博（屏 13，spec §17.1）

/// sheet：顶栏 取消/发微博/发布胶囊，正文 TextEditor + 配图九宫格，
/// 底栏 选图 + N/9，右下字数 N/2000（超限 `超出 N 字` accent + 禁发）。
/// 草稿走 ComposerStore（UserDefaults，7 天）；成败 toast 走 WLToastCenter——
/// sheet 里的 toast 盖在根 overlay 上，所以这里再铺一份。
struct ComposeView: View {
    @ObservedObject var store: ComposerStore
    /// 发出后：view 先收 sheet，再让宿主刷新时间线（toast 在 onSent 里弹）。
    var onSent: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showDraftDialog = false
    /// 「太长了」toast 只在越过上限那一下弹（spec §17.1：出现一次，不重刷）。
    @State private var announcedTooLong = false
    /// 已解码的 80pt 缩略图缓存：避免每敲一个字符都重解 9 张 2000px JPEG 卡主线程。
    @State private var thumbnails: [Data: UIImage] = [:]

    private let textLimit = 2000

    private var overBy: Int { max(0, store.text.count - textLimit) }
    private var tooLong: Bool { overBy > 0 }

    /// spec §17.1：canSend + 未超限 + 不在发送中才可点。
    private var publishEnabled: Bool {
        store.canSend && !tooLong && !store.isSending
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        editorArea

                        if !store.images.isEmpty {
                            imageGrid
                                .padding(.top, 12)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }

                countLine
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                bottomBar
            }
            .background(Color.wl.canvas)
            .navigationTitle("发微博") // 顶栏中 17 Semibold（inline title）
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { cancelTapped() }
                        .font(.system(size: 16)) // 16 Regular t2
                        .foregroundStyle(Color.wl.t2)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    publishButton
                }
            }
        }
        .presentationBackground(Color.wl.canvas)
        // sheet 覆盖根 overlay——写侧 toast 要在 sheet 内再铺一份（§17.5）
        .overlay(alignment: .bottom) { WLToastOverlay() }
        // 有内容或发送中锁下拉关闭：内容在手时下拉当「取消」走草稿确认
        .interactiveDismissDisabled(store.isSending || store.hasContent)
        .onAppear {
            store.restoreDraftIfNeeded()
            syncThumbnails(for: store.images)
            #if DEBUG
            if let seed = ProcessInfo.processInfo.environment["WEILAN_COMPOSE_TEXT"],
               !seed.isEmpty {
                store.debugSeed(seed)
            }
            #endif
        }
        .onChange(of: store.images) { _, imgs in
            syncThumbnails(for: imgs)
        }
        .onChange(of: store.sent) { _, sent in
            guard sent else { return }
            store.discardDraft()
            dismiss()
            onSent()
        }
        .onChange(of: store.sendFailed) { _, failed in
            guard failed else { return }
            WLToastCenter.shared.show("没发出去。")
            store.sendFailed = false
        }
        .onChange(of: tooLong) { _, isTooLong in
            if isTooLong, !announcedTooLong {
                announcedTooLong = true
                WLToastCenter.shared.show("太长了，微博装不下")
            } else if !isTooLong {
                announcedTooLong = false
            }
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPicked(items) }
            pickerItems = []
        }
        .confirmationDialog("", isPresented: $showDraftDialog, titleVisibility: .hidden) {
            Button("保存草稿") {
                store.saveDraft()
                dismiss()
            }
            Button("不保存") {
                store.discardDraft()
                dismiss()
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 顶栏右：发布钮（适配 iOS 27 玻璃顶栏，禁用态不叠双胶囊保可读对比）

    private var publishButton: some View {
        Button {
            Task { await store.send() }
        } label: {
            Group {
                if store.isSending {
                    ProgressView()
                        .tint(Color.wl.accentOn)
                } else {
                    Text("发布")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .padding(.horizontal, publishEnabled || store.isSending ? 12 : 6)
            .frame(minWidth: 44, minHeight: 30, maxHeight: 30)
            .foregroundStyle(publishEnabled || store.isSending ? Color.wl.accentOn : Color.wl.t2.opacity(0.7))
            .background {
                if publishEnabled || store.isSending {
                    Capsule().fill(Color.wl.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!publishEnabled)
        .accessibilityLabel(publishEnabled ? "发布" : "发布，已禁用")
    }

    // MARK: - 正文（17 t1 可长；占位 17 t3）

    private var editorArea: some View {
        TextEditor(text: $store.text)
            .font(.system(size: 17))
            .foregroundStyle(Color.wl.t1)
            .scrollContentBackground(.hidden) // TextEditor 默认白底要去掉
            .frame(minHeight: 160)
            .overlay(alignment: .topLeading) {
                if store.text.isEmpty {
                    Text("说点什么…")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.wl.t3)
                        .padding(.leading, 5)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
    }

    /// 右下 `N/2000` 13 t3 常驻；超限换 `超出 N 字` accent（spec §17.1）。
    private var countLine: some View {
        HStack {
            Spacer(minLength: 0)
            if tooLong {
                Text("超出 \(overBy) 字")
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Color.wl.accent)
            } else {
                Text("\(store.text.count)/\(textLimit)")
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Color.wl.t3)
            }
        }
    }

    // MARK: - 配图九宫格（80×80 r8 三列 4 间距；末格不足 9 时是加号格）

    private var imageGrid: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.fixed(80), spacing: 4, alignment: .top),
                count: 3
            ),
            spacing: 4
        ) {
            ForEach(store.images.indices, id: \.self) { index in
                imageCell(store.images[index], index: index)
            }
            if store.images.count < 9 {
                plusCell
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func imageCell(_ data: Data, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image = thumbnails[data] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.wl.cardSurface
                }
            }
            .frame(width: 80, height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            // 右上 20pt xmark.circle.fill：黑圆底白叉（surface2 底圆点）
            Button {
                store.removeImage(at: index)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("已选第 \(index + 1) 张，共 \(store.images.count) 张，双击移除")
        }
        .frame(width: 80, height: 80)
    }

    /// 加号格本身是个 PhotosPicker（点了直接开系统相册）。
    private var plusCell: some View {
        PhotosPicker(
            selection: $pickerItems,
            maxSelectionCount: max(1, 9 - store.images.count),
            matching: .images
        ) {
            Image(systemName: "plus")
                .font(.system(size: 20))
                .foregroundStyle(Color.wl.t3)
                .frame(width: 80, height: 80)
                .background(Color.wl.cardSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.wl.cardBorder, lineWidth: 0.5)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选图")
    }

    // MARK: - 底栏（左 photo 22 t2 → 相册；右 N/9 13 t3，无图隐藏；16pt 内边距对齐正文）

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.wl.hairline).frame(height: 0.5)
            HStack {
                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: max(1, 9 - store.images.count),
                    matching: .images
                ) {
                    Image(systemName: "photo")
                        .font(.system(size: 22))
                        .foregroundStyle(store.images.count >= 9 ? Color.wl.t3 : Color.wl.t2)
                        .frame(width: 44, height: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选图")
                .disabled(store.images.count >= 9)

                Spacer(minLength: 0)

                if !store.images.isEmpty {
                    Text("\(store.images.count)/9")
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Color.wl.t3)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
        }
        .background(Color.wl.surface)
    }

    // MARK: - 行为

    /// 有内容 → 草稿确认；空稿直接收（spec §17.1）。
    private func cancelTapped() {
        if store.hasContent {
            showDraftDialog = true
        } else {
            store.discardDraft()
            dismiss()
        }
    }

    /// 增量维护 80pt 缩略图缓存：后台解码一次，打字重渲零开销。
    private func syncThumbnails(for datas: [Data]) {
        let valid = Set(datas)
        thumbnails = thumbnails.filter { valid.contains($0.key) }
        let missing = datas.filter { thumbnails[$0] == nil }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            var decoded: [(Data, UIImage)] = []
            for data in missing {
                if let thumb = Self.makeThumbnail(from: data, maxPixel: 240) {
                    decoded.append((data, thumb))
                }
            }
            await MainActor.run {
                for (data, img) in decoded {
                    thumbnails[data] = img
                }
            }
        }
    }

    /// PhotosPicker 多选 → 后台压到 ≤2000px jpeg0.85 再进 store（≤9 张，不卡主线程）。
    private func loadPicked(_ items: [PhotosPickerItem]) async {
        var datas = store.images
        for item in items {
            guard datas.count < 9 else { break }
            guard let raw = try? await item.loadTransferable(type: Data.self) else { continue }
            let compressed = await Task.detached(priority: .userInitiated) {
                Self.jpegData(from: raw) ?? raw
            }.value
            datas.append(compressed)
        }
        store.setImages(datas)
    }

    /// ImageIO 快速缩略图（供九宫格预览，避免全尺寸解码）。
    private nonisolated static func makeThumbnail(from data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }

    /// 压图：>2000px 边长先等比缩，再 jpeg 0.85（上传友好；png/heic 归一）。
    private nonisolated static func jpegData(from raw: Data) -> Data? {
        guard let image = UIImage(data: raw), image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        let maxSide: CGFloat = 2000
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let target = CGSize(width: image.size.width * scale,
                            height: image.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let scaled = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return scaled.jpegData(compressionQuality: 0.85)
    }
}

#Preview {
    ComposeView(store: ComposerStore())
}
