import Foundation
import OSLog
import SwiftData

/// 一条微博的磁盘缓存：原样存 `mblog` 的 JSON 字符串（spec §15：SwiftData
/// 存 mblog）。`order` 保时间线原序（id 字符串不是严格递增）。
@Model
final class CachedPost {
    @Attribute(.unique) var id: String
    var order: Int
    var json: String

    init(id: String, order: Int, json: String) {
        self.id = id
        self.order = order
        self.json = json
    }
}

/// 时间线微缓存。首页刷新成功后整页替换；`FeedStore` 启动时回填，
/// 让「卡原位保留（有缓存）」的状态有东西可显示（spec §12）。
/// 全部操作在 @MainActor 上，调用方直接同步用。
@MainActor
final class CacheStore {
    static let shared = CacheStore()

    private let logger = Logger(subsystem: "com.yahaha.weiboclient", category: "CacheStore")

    /// 只缓存第一页的量——微缓存兜底用，不做全量离线库
    private let maxPosts = 60

    private lazy var container: ModelContainer? = {
        do {
            return try ModelContainer(for: CachedPost.self)
        } catch {
            logger.error("ModelContainer failed: \(error.localizedDescription)")
            return nil
        }
    }()

    private var context: ModelContext? {
        guard let container else { return nil }
        return ModelContext(container)
    }

    private var persistTask: Task<Void, Never>?

    private init() {}

    /// 整页替换缓存（refresh 成功后调用）。序列化与落盘丢后台线程，不阻塞主线程。
    /// - Parameter mblogs: 原始 `mblog` JSONValue，内部序列化后落盘。
    func persist(_ mblogs: [JSONValue]) {
        guard let container else { return }
        let slice = Array(mblogs.prefix(maxPosts))
        persistTask?.cancel()
        persistTask = Task.detached(priority: .utility) {
            var rows: [(id: String, order: Int, json: String)] = []
            rows.reserveCapacity(slice.count)
            for (index, mblog) in slice.enumerated() {
                guard !Task.isCancelled else { return }
                guard let id = mblog["idstr"]?.stringValue
                        ?? mblog["id"]?.stringValue
                        ?? mblog["mid"]?.stringValue,
                      !id.isEmpty,
                      let json = mblog.jsonString else { continue }
                rows.append((id, index, json))
            }
            guard !Task.isCancelled else { return }
            let bgContext = ModelContext(container)
            do {
                try bgContext.delete(model: CachedPost.self)
                for row in rows {
                    bgContext.insert(CachedPost(id: row.id, order: row.order, json: row.json))
                }
                try bgContext.save()
            } catch {
                Logger(subsystem: "com.yahaha.weiboclient", category: "CacheStore")
                    .error("persist failed: \(error.localizedDescription)")
            }
        }
    }

    /// 按原序取回缓存的微博；解析失败/无容器 → 空。
    func posts() -> [WeiboPost] {
        guard let context else { return [] }
        let descriptor = FetchDescriptor<CachedPost>(
            sortBy: [SortDescriptor(\.order)]
        )
        guard let rows = try? context.fetch(descriptor) else { return [] }
        return rows.compactMap { row in
            guard let data = row.json.data(using: .utf8),
                  let value = try? JSONValue.decode(from: data)
            else { return nil }
            return WeiboPost(json: value)
        }
    }

    /// 设置页「清除微博缓存」。
    func clearAll() {
        persistTask?.cancel()
        persistTask = nil
        guard let context else { return }
        do {
            try context.delete(model: CachedPost.self)
            try context.save()
        } catch {
            logger.error("clearAll failed: \(error.localizedDescription)")
        }
    }
}
