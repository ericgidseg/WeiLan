import Foundation
import UIKit

/// 微博表情映射表：[phrase 去括号] → 图片 URL 字符串（v1.8c 任务三，
/// v1.8e 内置兜底表 + 递归解析加固）。
///
/// 表情表几乎静态，三层叠加装载：**内置兜底 → 磁盘缓存 → 服务端**，
/// 后一层覆盖同名键，上一层缺省的词不会被下层丢掉——
/// 内置表（`weilan-emotions-bundled.json`，375 词，v1.8f 由 api.weibo.com
/// /2/emotions 官方全量重建——[流鼻血] 等 2022 快照后新词在册）
/// 登录无关，所以没登录/服务端拒答也永远有表情出图；磁盘长缓存
/// `Library/Caches/weibo-emotions.json`；服务端 `/api/emotions`
/// （登录态，`WeiboApi.get`）回来了盖最新词上来。
///
/// - `image(for:)` / `hasPhrase(_:)`：同步、非 MainActor（锁 + NSCache），
///   供 WLRichTextConversion 转换层直接调。
/// - `enqueue(phrases:)`：批量去重后台加载，复用 WeiboImageLoader（自带
///   内存+磁盘缓存与 Referer）。inFlight 清空时主线程 post 一次
///   `didUpdateNotification`——view 收到后重新转换，灰字变图。
/// - 加载中/加载失败都**不留白洞**：转换层只对有图的词换附件，
///   其余保持 `[名字]` 灰字占位（规格）。
final class EmotionStore: @unchecked Sendable {
    static let shared = EmotionStore()
    static let didUpdateNotification = Notification.Name("weilan.emotionsDidUpdate")

    private let lock = NSLock()
    /// phrase（不含括号）→ 图片 URL 字符串
    private var table: [String: String] = [:]
    /// phrase → 已加载图片（NSCache 自管淘汰）
    private let images = NSCache<NSString, UIImage>()
    /// 加载中的 phrase 去重集
    private var inFlight = Set<String>()
    /// 词表/图片每有变更即递增：WLRichText 据此 O(1) 判定缓存是否仍有效。
    private var _version: Int = 0
    private var loadTableTask: Task<Void, Never>?
    private var loadedFromDisk = false

    private let cacheFile: URL

    /// 当前词表与图缓存版本号（线程安全）。
    var version: Int {
        lock.withLock { _version }
    }

    private init() {
        cacheFile = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { $0.appendingPathComponent("weibo-emotions.json") }
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("weibo-emotions.json")

        // 启动首帧即装入内置兜底表（~25KB，<1ms）：确保冷启首屏正文不会因
        // 异步 Task 尚未落盘而把合法表情误判为未知词剥括号。
        if let bundled = Self.loadBundledTable() {
            table = bundled
        }
        #if DEBUG
        if DebugFixtures.enabled {
            seedFixtureEmotionsSync()
        }
        #endif
    }

    // MARK: - 转换层同步接口（任意线程）

    /// 已加载的表情图；phrase 传**不含括号**的名字。无图（未加载/失败/无此词）返回 nil。
    func image(for phrase: String) -> UIImage? {
        images.object(forKey: phrase as NSString)
    }

    /// 表里有这个词（不管图加载没加载）——有词无图时转换层留灰字占位并入队加载。
    func hasPhrase(_ phrase: String) -> Bool {
        lock.withLock { table[phrase] != nil }
    }

    // MARK: - 批量加载

    /// 批量去重并发加载：表里有 URL、内存无图、不在途的词才发任务。
    /// 并发上限 6，避免串行逐张排队拖慢首屏表情出图；inFlight 清空时主线程发一次通知。
    func enqueue(phrases: [String]) {
        var urls: [(phrase: String, url: URL)] = []
        lock.withLock {
            var seen = inFlight
            for phrase in phrases {
                guard !seen.contains(phrase),
                      images.object(forKey: phrase as NSString) == nil,
                      let raw = table[phrase],
                      let url = Self.normalizedURL(raw) else { continue }
                seen.insert(phrase)
                inFlight.insert(phrase)
                urls.append((phrase, url))
            }
        }
        guard !urls.isEmpty else { return }
        Task.detached(priority: .utility) {
            var loadedAny = false
            await withTaskGroup(of: (String, UIImage?).self) { group in
                let maxConcurrent = 6
                var nextIndex = 0
                while nextIndex < min(maxConcurrent, urls.count) {
                    let item = urls[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let img = await WeiboImageLoader.shared.image(for: item.url, bucket: .avatar)
                        return (item.phrase, img)
                    }
                }
                for await (phrase, image) in group {
                    if let image {
                        self.images.setObject(image, forKey: phrase as NSString)
                        loadedAny = true
                    }
                    self.lock.withLock { _ = self.inFlight.remove(phrase) }
                    if nextIndex < urls.count {
                        let item = urls[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let img = await WeiboImageLoader.shared.image(for: item.url, bucket: .avatar)
                            return (item.phrase, img)
                        }
                    }
                }
            }
            let shouldNotify = self.lock.withLock { () -> Bool in
                if loadedAny { self._version += 1 }
                return loadedAny && self.inFlight.isEmpty
            }
            if shouldNotify {
                await MainActor.run {
                    NotificationCenter.default.post(
                        name: EmotionStore.didUpdateNotification, object: nil)
                }
            }
        }
    }

    // MARK: - 表情表装载

    /// 启动时调一次：三层叠加装载（内置兜底 → 磁盘缓存 → 服务端）。
    /// 失败静默——内置表登录无关，兜底永不缺席；服务端拒答也只剩新词差分，
    /// 有图出图、无图回退灰字占位（规格）。
    func loadTableIfNeeded() async {
        let already = lock.withLock { () -> Bool in
            if loadTableTask != nil { return true }
            loadTableTask = Task { await self.loadTable() }
            return false
        }
        if !already {
            await loadTableTask?.value
        }
    }

    private func loadTable() async {
        #if DEBUG
        // 假数据复核模式：模拟器上没有登录会话拉不到真表，本地程序化
        // 种子顶替——黄脸[允悲]、绿脸[doge]、粉脸[憧憬]、橙脸[馋嘴]，
        // 肉眼可辨，验证渲染管线即可。此模式整体顶替三层（fixture 表只认种子）。
        if DebugFixtures.enabled {
            seedFixtureEmotions()
            return
        }
        #endif
        // 第一层：内置兜底表（init 已同步载入，若为空则补一次）。
        let needsBundled = lock.withLock { table.isEmpty }
        if needsBundled {
            if let bundled = Self.loadBundledTable() {
                lock.withLock {
                    table = Self.merge(table, with: bundled)
                    _version += 1
                }
            } else {
                SessionDiagnostics.shared.log("emotions", "内置兜底表缺失或损坏（weilan-emotions-bundled.json）")
            }
        }
        // 第二层：磁盘旧表覆盖上岗（launch 到接口回来之间表情就能出图）。
        if !loadedFromDisk, let disk = readDiskTable(), !disk.isEmpty {
            lock.withLock {
                table = Self.merge(table, with: disk)
                loadedFromDisk = true
                _version += 1
            }
            await MainActor.run {
                NotificationCenter.default.post(
                    name: EmotionStore.didUpdateNotification, object: nil)
            }
        }
        // 第三层：服务端回来覆盖同名键；服务端缺省的词**不下架**——
        // 表情表几乎静态，空挂 URL 兜底远好过跌回灰字。
        do {
            let data = try await WeiboApi.shared.get("/api/emotions")
            let parsed = Self.scanEmotionEntries(in: data)
            if parsed.isEmpty {
                // 递归扫描解空：形状要么真外星、要么接口拒答。把结构键名/类型
                // （不含值）记进诊断，真机上看到 /api/emotions 的真实形状后再调。
                SessionDiagnostics.shared.log(
                    "emotions",
                    "递归扫描解空 shape=\(Self.shapeDescription(data).prefix(300))")
                return
            }
            SessionDiagnostics.shared.log("emotions", "server表 \(parsed.count) 词")
            let mergedSize = lock.withLock { () -> Int in
                table = Self.merge(table, with: parsed)
                _version += 1
                return table.count
            }
            if parsed.count * 2 < mergedSize {
                SessionDiagnostics.shared.log(
                    "emotions",
                    "server覆盖 \(parsed.count)/合并 \(mergedSize) 词，覆盖率过低（<50%）——服务端形状疑似漂移或局部拒答，已按合并保留旧词")
            }
            writeDiskTable(parsed)
            await MainActor.run {
                NotificationCenter.default.post(
                    name: EmotionStore.didUpdateNotification, object: nil)
            }
        } catch {
            // 静默失败：内置/磁盘旧表（若有）继续服役。
        }
    }

    /// 下层表 overlay 上层表：overlay 同名键覆盖 base，base 独有键保留。
    /// 剥离出来纯函数化，单测直接验合并语义（server 覆盖、缺省存活）。
    static func merge(_ base: [String: String], with overlay: [String: String]) -> [String: String] {
        base.merging(overlay) { _, new in new }
    }

    // MARK: - 内置兜底表（Bundle.main/weilan-emotions-bundled.json，登录无关）

    /// 读内置兜底表（{"v":1,"phrases":{词:url}}）。文件缺失/损坏/键值非法返回 nil；
    /// URL 不进 http(s) 白名单的条目逐条丢弃。生产与测试共用同一加载路径。
    static func loadBundledTable() -> [String: String]? {
        guard let url = Bundle.main.url(forResource: "weilan-emotions-bundled", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let phrases = root["phrases"] as? [String: String] else { return nil }
        var out: [String: String] = [:]
        for (phrase, raw) in phrases where !phrase.isEmpty && normalizedURL(raw) != nil {
            out[phrase] = raw
        }
        return out.isEmpty ? nil : out
    }

    // MARK: - 递归扫描（服务端 data 形状未亲测，通用全树遍历）

    /// 全树递归扫描：任何 object 节点同时持有 `phrase` 字符串键和能正规化成
    /// http(s) URL 的 `url` 字符串键，就采 stripBrackets(phrase)→url。
    /// 数组-in-data、字典分类、嵌套 group 数组、任意包装形状通吃；
    /// 重复词先到先得（v1.8c 防御解析同款语义）。
    static func scanEmotionEntries(in data: JSONValue) -> [String: String] {
        var out: [String: String] = [:]
        collectEmotionEntries(data, into: &out)
        return out
    }

    private static func collectEmotionEntries(_ value: JSONValue, into out: inout [String: String]) {
        switch value {
        case .object(let dict):
            if let rawPhrase = dict["phrase"]?.stringValue,
               let rawURL = dict["url"]?.stringValue,
               normalizedURL(rawURL) != nil {
                let phrase = stripBrackets(rawPhrase)
                if !phrase.isEmpty, out[phrase] == nil {
                    out[phrase] = rawURL
                }
            }
            for child in dict.values {
                collectEmotionEntries(child, into: &out)
            }
        case .array(let items):
            for item in items {
                collectEmotionEntries(item, into: &out)
            }
        default:
            break
        }
    }

    /// `"[允悲]"` → `"允悲"`；不带括号的原样。
    static func stripBrackets(_ raw: String) -> String {
        var s = raw
        if s.hasPrefix("[") { s.removeFirst() }
        if s.hasSuffix("]") { s.removeLast() }
        return s
    }

    /// 协议相对 `//wx2…` 补 https:；http(s) 之外的 URL 拒收（返回 nil）。
    static func normalizedURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("//") { s = "https:" + s }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    /// 结构形状描述（键名/类型，不含值——诊断安全）。
    static func shapeDescription(_ value: JSONValue) -> String {
        switch value {
        case .object(let dict):
            let keys = dict.keys.sorted().map { key in
                "\(key):\(shapeTypeName(dict[key] ?? .null))"
            }
            return "{\(keys.joined(separator: ","))}"
        case .array(let items):
            let types = Set(items.prefix(5).map { shapeTypeName($0) }).sorted()
            return "[\(types.joined(separator: "|"))×\(items.count)]"
        default:
            return shapeTypeName(value)
        }
    }

    private static func shapeTypeName(_ value: JSONValue) -> String {
        switch value {
        case .object: return "object"
        case .array: return "array"
        case .string: return "string"
        case .int: return "int"
        case .double: return "double"
        case .bool: return "bool"
        case .null: return "null"
        }
    }

    // MARK: - 磁盘长缓存（{"v":1,"phrases":{…}}）

    private func readDiskTable() -> [String: String]? {
        guard let data = try? Data(contentsOf: cacheFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let phrases = root["phrases"] as? [String: String] else { return nil }
        return phrases
    }

    private func writeDiskTable(_ table: [String: String]) {
        let root: [String: Any] = ["v": 1, "phrases": table]
        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root) else { return }
        try? data.write(to: cacheFile, options: .atomic)
    }

    #if DEBUG
    /// fixture 种子正典（seed 与测试共用同一来源）：(phrase, 底色)。
    /// [允悲]黄、[doge]绿、[憧憬]粉、[馋嘴]橙——后两个是线上漏报的词，
    /// 颜色肉眼可辨即可，眼睛/嘴巴形状不必区分。
    static func fixtureSeedEntries() -> [(String, UIColor)] {
        [
            ("允悲", .systemYellow),
            ("doge", .systemGreen),
            ("憧憬", .systemPink),
            ("馋嘴", .systemOrange),
        ]
    }

    /// 假数据模式表情种子：内置兜底表照样装载（v1.8f——模拟器覆盖验证从此
    /// 和生产同一张词表，不再只有四词正典），四张 programmatically 画的可辨
    /// 小圆脸进图缓存覆盖加载环节——转换层看到「有词有图」直接出行内图，
    /// 其余词走真实图片加载链路（fixture 下出不出图不影响词表覆盖验证）。
    private func seedFixtureEmotionsSync() {
        let entries = Self.fixtureSeedEntries()
        lock.withLock {
            if table.isEmpty, let bundled = Self.loadBundledTable() {
                table = Self.merge(table, with: bundled)
            }
            for (phrase, _) in entries {
                table[phrase] = "fixture://emotion/\(phrase)"
            }
            _version += 1
        }
        for (phrase, color) in entries {
            images.setObject(Self.fixtureFace(color: color), forKey: phrase as NSString)
        }
    }

    private func seedFixtureEmotions() {
        seedFixtureEmotionsSync()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
        }
    }

    /// 64×64 圆脸：底色圆 + 两点眼睛，足够肉眼分辨「这是张表情图」。
    private static func fixtureFace(color: UIColor) -> UIImage {
        let size = CGSize(width: 64, height: 64)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            color.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2))
            UIColor.black.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 18, y: 22, width: 8, height: 8))
            ctx.cgContext.fillEllipse(in: CGRect(x: 38, y: 22, width: 8, height: 8))
            ctx.cgContext.fillEllipse(in: CGRect(x: 24, y: 40, width: 16, height: 6))
        }
    }
    #endif

    // MARK: - 测试钩子（internal，测试直接调）

    /// 注册测试表情：phrase 进表（无图时挂一个必然加载失败的占位 URL），
    /// image 非 nil 时同时进图缓存。三态表达：不调 = 无此词；image nil = 有词无图；
    /// image 非 nil = 有词有图。
    func _testInject(phrase: String, image: UIImage?) {
        lock.withLock {
            table[phrase] = "https://example.invalid/emotions/\(phrase).png"
            _version += 1
        }
        if let image {
            images.setObject(image, forKey: phrase as NSString)
        }
    }

    /// 清空表/图/在途，复原到「无表情」状态，防测试互染。
    func _testReset() {
        lock.withLock {
            table = [:]
            inFlight = []
            _version += 1
        }
        images.removeAllObjects()
    }
}
