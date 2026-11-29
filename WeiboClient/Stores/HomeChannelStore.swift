import Combine
import Foundation

/// 管理首页自定义频道顺序、启用状态、自定义话题与各频道 `ChannelFeedStore` 缓存。
@MainActor
final class HomeChannelStore: ObservableObject {

    private struct PersistedState: Codable {
        let enabledChannels: [HomeChannel]
        let customChannels: [HomeChannel]
    }

    @Published private(set) var enabledChannels: [HomeChannel]
    @Published private(set) var customChannels: [HomeChannel]

    private let userDefaults: UserDefaults
    private let storageKey: String
    private var feedStores: [String: ChannelFeedStore] = [:]

    /// 内置目录中尚未启用的频道，按 `HomeChannel.builtInCatalog` 顺序返回。
    var availableBuiltInChannels: [HomeChannel] {
        let enabledIDs = Set(enabledChannels.map(\.id))
        return HomeChannel.builtInCatalog.filter { !enabledIDs.contains($0.id) }
    }

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = "wl.homeChannels.v1"
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey

        if let loaded = Self.load(from: userDefaults, key: storageKey) {
            self.enabledChannels = loaded.enabledChannels
            self.customChannels = loaded.customChannels
        } else {
            self.enabledChannels = HomeChannel.defaultEnabled
            self.customChannels = []
        }
    }

    func isEnabled(_ id: String) -> Bool {
        enabledChannels.contains(where: { $0.id == id })
    }

    func enable(_ channel: HomeChannel) {
        guard !isEnabled(channel.id) else { return }
        let resolved: HomeChannel
        if channel.isBuiltIn,
           let canonical = HomeChannel.builtInCatalog.first(where: { $0.id == channel.id }) {
            resolved = canonical
        } else {
            resolved = channel
        }
        if resolved.kind == .customTopic,
           !customChannels.contains(where: { $0.id == resolved.id }) {
            customChannels.append(resolved)
        }
        enabledChannels.append(resolved)
        ensureFollowingPresent()
        persist()
    }

    func disable(id: String) {
        guard let idx = enabledChannels.firstIndex(where: { $0.id == id }) else { return }
        let target = enabledChannels[idx]
        guard !target.isLocked, target.id != HomeChannel.following.id, target.kind != .following else {
            return
        }
        enabledChannels.remove(at: idx)
        ensureFollowingPresent()
        persist()
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        let validOffsets = fromOffsets.filter { enabledChannels.indices.contains($0) }.sorted()
        guard !validOffsets.isEmpty else { return }

        let moving = validOffsets.map { enabledChannels[$0] }
        for index in validOffsets.reversed() {
            enabledChannels.remove(at: index)
        }
        let removedBeforeDestination = validOffsets.filter { $0 < toOffset }.count
        let destination = min(max(0, toOffset - removedBeforeDestination), enabledChannels.count)
        enabledChannels.insert(contentsOf: moving, at: destination)
        ensureFollowingPresent()
        persist()
    }

    @discardableResult
    func addCustomTopic(title: String, query: String? = nil) -> HomeChannel? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }

        // 拒绝与已启用频道、已有自定义标签或默认内置核心频道重名。
        let existingTitles = enabledChannels.map(\.title)
            + customChannels.map(\.title)
            + HomeChannel.defaultEnabled.map(\.title)
        let isDuplicate = existingTitles.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(trimmedTitle) == .orderedSame
        }
        guard !isDuplicate else { return nil }

        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedQuery = (trimmedQuery?.isEmpty == false) ? trimmedQuery : trimmedTitle

        let channel = HomeChannel(
            id: "custom-\(UUID().uuidString.lowercased())",
            title: trimmedTitle,
            kind: .customTopic,
            containerID: nil,
            query: resolvedQuery,
            isBuiltIn: false,
            isLocked: false
        )
        customChannels.append(channel)
        enabledChannels.append(channel)
        ensureFollowingPresent()
        persist()
        return channel
    }

    func removeCustomTopic(id: String) {
        let removedCustom = customChannels.contains(where: { $0.id == id })
        let removedEnabled = enabledChannels.contains(where: { $0.id == id && !$0.isLocked })
        guard removedCustom || removedEnabled else { return }

        customChannels.removeAll { $0.id == id }
        enabledChannels.removeAll { $0.id == id && !$0.isLocked }
        feedStores.removeValue(forKey: id)
        ensureFollowingPresent()
        persist()
    }

    /// 恢复默认启用频道（`关注 / 推荐 / 榜单 / 同城`），保留用户创建过的自定义标签供再次一键启用。
    func resetToDefaults() {
        enabledChannels = HomeChannel.defaultEnabled
        ensureFollowingPresent()
        persist()
    }

    /// 按频道 id 懒创建并缓存对应的 `ChannelFeedStore`。
    func feedStore(for channel: HomeChannel) -> ChannelFeedStore {
        if let existing = feedStores[channel.id] {
            return existing
        }
        let store = ChannelFeedStore(channel: channel)
        feedStores[channel.id] = store
        return store
    }

    func applyLike(id: String, liked: Bool, attitudes: Int) {
        for store in feedStores.values {
            store.applyLike(id: id, liked: liked, attitudes: attitudes)
        }
    }

    func applyRepost(id: String) {
        for store in feedStores.values {
            store.applyRepost(id: id)
        }
    }

    func resetFeeds() {
        for store in feedStores.values {
            store.reset()
        }
    }

    // MARK: - Persistence & Sanitization

    private func ensureFollowingPresent() {
        if !enabledChannels.contains(where: { $0.id == HomeChannel.following.id }) {
            enabledChannels.insert(.following, at: 0)
        }
    }

    private func persist() {
        let state = PersistedState(
            enabledChannels: enabledChannels,
            customChannels: customChannels
        )
        guard let data = try? JSONEncoder().encode(state) else { return }
        userDefaults.set(data, forKey: storageKey)
    }

    private static func load(from defaults: UserDefaults, key: String) -> PersistedState? {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return nil
        }

        let catalogByID = Dictionary(
            uniqueKeysWithValues: HomeChannel.builtInCatalog.map { ($0.id, $0) }
        )

        var seenCustom = Set<String>()
        var sanitizedCustom: [HomeChannel] = []
        for channel in decoded.customChannels where channel.kind == .customTopic {
            let trimmedTitle = channel.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !channel.id.isEmpty, !trimmedTitle.isEmpty,
                  seenCustom.insert(channel.id).inserted else {
                continue
            }
            var clean = channel
            clean.title = trimmedTitle
            clean.isBuiltIn = false
            clean.isLocked = false
            sanitizedCustom.append(clean)
        }

        var seenEnabled = Set<String>()
        var sanitizedEnabled: [HomeChannel] = []
        for channel in decoded.enabledChannels {
            guard !channel.id.isEmpty, seenEnabled.insert(channel.id).inserted else { continue }
            if let canonical = catalogByID[channel.id] {
                sanitizedEnabled.append(canonical)
            } else if channel.kind == .customTopic {
                let trimmedTitle = channel.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedTitle.isEmpty else { continue }
                var clean = channel
                clean.title = trimmedTitle
                clean.isBuiltIn = false
                clean.isLocked = false
                sanitizedEnabled.append(clean)
                if seenCustom.insert(clean.id).inserted {
                    sanitizedCustom.append(clean)
                }
            }
        }

        guard !sanitizedEnabled.isEmpty else { return nil }

        if !sanitizedEnabled.contains(where: { $0.id == HomeChannel.following.id }) {
            sanitizedEnabled.insert(.following, at: 0)
        }

        return PersistedState(
            enabledChannels: sanitizedEnabled,
            customChannels: sanitizedCustom
        )
    }
}
