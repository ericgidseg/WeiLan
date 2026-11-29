import Combine
import Foundation
import OSLog

/// 发博页（屏 13）：草稿 + 图片上传 + 发布。
///
/// - `images` 存本地 `Data`（view 显示缩略图）；`send` 时逐张上传拿
///   `pic_id` 再发布——顺序上传，风控友好。
/// - `phase` 给 view 驱动按钮态/进度；`sent` 置 true 后 view 关页。
/// - 失败保留草稿：`sendFailed` 弹一句，内容不清。
@MainActor
final class ComposerStore: ObservableObject {

    enum Phase: Sendable {
        case idle
        case uploading(done: Int, total: Int)
        case publishing
    }

    /// 可见范围（visible=0/1/6/10）；一期默认公开，UI 后续再挂选择器。
    enum Visibility: Int, CaseIterable, Sendable {
        case `public` = 0
        case onlyMe = 1
        case friendCircle = 6
        case fansOnly = 10
    }

    @Published var text = ""
    @Published var visibility: Visibility = .public
    /// 待上传的图片（本地数据）；上限 9。
    @Published private(set) var images: [Data] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var sent = false
    @Published var sendFailed = false
    /// 图片上传失败/发布失败的具体文案（view 可显示，可只弹 toast）。
    @Published private(set) var failureMessage: String?

    private let api: WeiboApi
    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "ComposerStore")

    init(api: WeiboApi = .shared) {
        self.api = api
    }

    var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    /// 上传中/发布中（view 拿它禁用发布钮、锁下拉关闭）。
    var isSending: Bool {
        if case .idle = phase { return false }
        return true
    }

    /// 有内容才弹「保存草稿」确认（取消时下拉关闭走它）。
    var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    func addImage(_ data: Data) {
        guard images.count < 9 else { return }
        images.append(data)
    }

    /// 批量选图回填（PhotosPicker 多选），总数 ≤9。
    func setImages(_ datas: [Data]) {
        images = Array(datas.prefix(9))
    }

    func removeImage(at index: Int) {
        guard images.indices.contains(index) else { return }
        images.remove(at: index)
    }

    // MARK: - 草稿（spec §17.1：文本元数据存 UserDefaults，图片二进制落盘避免撑爆 plist）

    private let draftKey = "weilan.composerDraft"
    /// 草稿有效期 7 天，过期读到当没有。
    private let draftTTL: TimeInterval = 7 * 24 * 3600

    private static var draftImageDir: URL {
        let base = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("weilan-composer-draft", isDirectory: true)
    }

    /// 关闭时选「保存草稿」落盘一份（文本进 UserDefaults，图片文件进独立缓存目录）。
    func saveDraft() {
        guard hasContent else {
            discardDraft()
            return
        }
        let dir = Self.draftImageDir
        let snapshotImages = images
        let filenames = snapshotImages.indices.map { "img-\($0).jpg" }
        let payload: [String: Any] = [
            "text": text,
            "savedAt": Date().timeIntervalSince1970,
            "imageFiles": filenames,
        ]
        UserDefaults.standard.set(payload, forKey: draftKey)
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            try? fm.removeItem(at: dir)
            guard !snapshotImages.isEmpty else { return }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for (index, data) in snapshotImages.enumerated() {
                try? data.write(to: dir.appendingPathComponent("img-\(index).jpg"), options: .atomic)
            }
        }
    }

    /// 「不保存」/发送成功后清掉。
    func discardDraft() {
        UserDefaults.standard.removeObject(forKey: draftKey)
        let dir = Self.draftImageDir
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// 打开 sheet 时幂等恢复——只有空稿才回填，防 view 重放覆盖正在写的内容。
    func restoreDraftIfNeeded() {
        guard !hasContent,
              let payload = UserDefaults.standard.dictionary(forKey: draftKey),
              let savedAt = payload["savedAt"] as? TimeInterval,
              Date().timeIntervalSince1970 - savedAt < draftTTL else {
            return
        }
        text = payload["text"] as? String ?? ""
        if let files = payload["imageFiles"] as? [String], !files.isEmpty {
            let dir = Self.draftImageDir
            let datas = files.compactMap { try? Data(contentsOf: dir.appendingPathComponent($0)) }
            setImages(datas)
        } else if let legacy = payload["images"] as? [String], !legacy.isEmpty {
            // 兼容旧版 base64 草稿
            let datas = legacy.compactMap { Data(base64Encoded: $0) }
            setImages(datas)
        }
    }

    #if DEBUG
    /// WEILAN_COMPOSE_TEXT 复核用：注入预填文案（有内容/草稿时不覆盖）。
    func debugSeed(_ seed: String) {
        guard DebugFixtures.enabled, !hasContent else { return }
        text = seed
    }
    #endif

    /// 发布：先逐张传图拿 pic_id 逗号串，再 `statuses/update`。
    /// 发送中防重入；结束后 `sent=true`（view dismiss）。
    func send() async {
        guard canSend else { return }
        if case .idle = phase {} else { return }
        sendFailed = false
        failureMessage = nil
        #if DEBUG
        if DebugFixtures.enabled {
            // 假数据复核：不碰网络，走一遍相位让「发布」转圈可截。
            phase = .uploading(done: images.count, total: images.count)
            try? await Task.sleep(for: .milliseconds(400))
            phase = .publishing
            try? await Task.sleep(for: .milliseconds(400))
            sent = true
            return
        }
        #endif
        do {
            var picIDs: [String] = []
            for (i, data) in images.enumerated() {
                phase = .uploading(done: i, total: images.count)
                picIDs.append(try await api.uploadPic(data: data, filename: "photo\(i + 1).jpg"))
            }
            phase = .publishing
            try await api.publish(
                content: text.trimmingCharacters(in: .whitespacesAndNewlines),
                picIDs: picIDs,
                visible: visibility.rawValue
            )
            sent = true
        } catch let e as WeiboError {
            logger.error("publish failed: \(e.errorDescription ?? "?")")
            sendFailed = true
            failureMessage = e.errorDescription
            if case .needsLogin = e {
                SessionStore.shared.handleNeedsLogin()
            }
        } catch {
            sendFailed = true
            failureMessage = error.localizedDescription
        }
        if !sent { phase = .idle }
    }
}
