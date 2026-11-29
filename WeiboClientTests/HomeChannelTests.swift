import Foundation
import Testing
@testable import WeiboClient

@Suite("Customizable Home Channels")
struct HomeChannelTests {

    /// Generates an isolated UserDefaults key per test so parallel tests never collide.
    private static func isolatedKey(_ name: String) -> String {
        "wl.homeChannels.test.\(name).\(UUID().uuidString)"
    }

    private static func makePost(
        id: String,
        text: String = "测试频道微博",
        liked: Bool = false,
        attitudes: Int = 10,
        reposts: Int = 2
    ) throws -> WeiboPost {
        let json = try JSONValue.decode(from: Data("""
        {
            "idstr": "\(id)",
            "mid": "\(id)",
            "text": "\(text)",
            "attitudes_status": \(liked ? 1 : 0),
            "attitudes_count": \(attitudes),
            "reposts_count": \(reposts),
            "comments_count": 1,
            "user": { "idstr": "1001", "screen_name": "测试博主" }
        }
        """.utf8))
        return try #require(WeiboPost(json: json))
    }

    // MARK: - Default Catalog & Store Initialization

    @Test
    @MainActor
    func defaultEnabledChannelsAndBuiltInCatalog() {
        let key = Self.isolatedKey("defaults")
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        defer { defaults.removeObject(forKey: key) }

        let store = HomeChannelStore(userDefaults: defaults, storageKey: key)

        #expect(store.enabledChannels.map(\.id) == ["following", "recommend", "hotBoard", "local"])
        #expect(store.enabledChannels.map(\.title) == ["关注", "推荐", "榜单", "同城"])
        #expect(store.enabledChannels.map(\.kind) == [.following, .recommend, .hotBoard, .channelFeed])

        #expect(HomeChannel.following.isBuiltIn == true)
        #expect(HomeChannel.following.isLocked == true)
        #expect(HomeChannel.recommend.isLocked == false)
        #expect(HomeChannel.recommend.containerID == "102803")
        #expect(HomeChannel.hotBoard.isLocked == false)
        #expect(HomeChannel.local.isLocked == false)
        #expect(HomeChannel.local.containerID == "102803_2222")

        // Built-in catalog should contain defaults + at least 8 extra selectable channels, all unique.
        let catalog = HomeChannel.builtInCatalog
        #expect(catalog.count >= HomeChannel.defaultEnabled.count + 8)
        #expect(Set(catalog.map(\.id)).count == catalog.count)
        #expect(catalog.allSatisfy { $0.isBuiltIn })

        let enabledIDs = Set(store.enabledChannels.map(\.id))
        let availableIDs = Set(store.availableBuiltInChannels.map(\.id))
        #expect(availableIDs.isDisjoint(with: enabledIDs))
        #expect(availableIDs.union(enabledIDs) == Set(catalog.map(\.id)))
        #expect(store.customChannels.isEmpty)
    }

    // MARK: - Enable / Disable & Locked Channel Protection

    @Test
    @MainActor
    func enableDisableBuiltInChannelsAndLockedFollowingCannotBeDisabled() throws {
        let key = Self.isolatedKey("enableDisable")
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        defer { defaults.removeObject(forKey: key) }

        let store = HomeChannelStore(userDefaults: defaults, storageKey: key)

        // Locked `关注` cannot be disabled.
        #expect(store.isEnabled(HomeChannel.following.id))
        store.disable(id: HomeChannel.following.id)
        #expect(store.isEnabled(HomeChannel.following.id))
        #expect(store.enabledChannels.contains(where: { $0.id == HomeChannel.following.id }))

        // Non-locked built-in channels can be disabled and move to availableBuiltInChannels.
        store.disable(id: HomeChannel.local.id)
        #expect(!store.isEnabled(HomeChannel.local.id))
        #expect(store.enabledChannels.map(\.id) == ["following", "recommend", "hotBoard"])
        #expect(store.availableBuiltInChannels.contains(where: { $0.id == HomeChannel.local.id }))

        // Enabling a channel from availableBuiltInChannels appends it and removes it from available list.
        let extra = try #require(store.availableBuiltInChannels.first(where: { $0.id != HomeChannel.local.id }))
        store.enable(extra)
        #expect(store.isEnabled(extra.id))
        #expect(store.enabledChannels.last?.id == extra.id)
        #expect(!store.availableBuiltInChannels.contains(where: { $0.id == extra.id }))

        // Re-enabling an already-enabled channel does not duplicate it.
        let countBefore = store.enabledChannels.count
        store.enable(extra)
        #expect(store.enabledChannels.count == countBefore)

        // Disabling every non-locked channel still retains `.following`.
        for channel in store.enabledChannels where !channel.isLocked {
            store.disable(id: channel.id)
        }
        #expect(store.enabledChannels.map(\.id) == [HomeChannel.following.id])
    }

    // MARK: - Reordering & Persistence

    @Test
    @MainActor
    func moveReordersAndPersistsAcrossStoreInstances() throws {
        let key = Self.isolatedKey("reorderPersist")
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        defer { defaults.removeObject(forKey: key) }

        let store = HomeChannelStore(userDefaults: defaults, storageKey: key)
        // Initial: ["following", "recommend", "hotBoard", "local"]
        store.move(fromOffsets: IndexSet(integer: 3), toOffset: 1)
        #expect(store.enabledChannels.map(\.id) == ["following", "local", "recommend", "hotBoard"])

        let extra = try #require(store.availableBuiltInChannels.first)
        store.enable(extra)
        store.disable(id: HomeChannel.hotBoard.id)

        let expectedIDs = store.enabledChannels.map(\.id)
        #expect(expectedIDs == ["following", "local", "recommend", extra.id])

        // Separate store instance pointing at the same storageKey must restore exact state.
        let reloaded = HomeChannelStore(userDefaults: defaults, storageKey: key)
        #expect(reloaded.enabledChannels.map(\.id) == expectedIDs)
        #expect(!reloaded.isEnabled(HomeChannel.hotBoard.id))
        #expect(reloaded.isEnabled(extra.id))
    }

    // MARK: - Custom Topic Channels

    @Test
    @MainActor
    func customTopicAddRejectDuplicatesAndRemovePersists() throws {
        let key = Self.isolatedKey("customTopics")
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        defer { defaults.removeObject(forKey: key) }

        let store = HomeChannelStore(userDefaults: defaults, storageKey: key)

        // Empty / whitespace-only titles are rejected.
        #expect(store.addCustomTopic(title: "") == nil)
        #expect(store.addCustomTopic(title: "   \n\t  ") == nil)
        #expect(store.customChannels.isEmpty)

        // Valid custom topic trims title and appends to both customChannels and enabledChannels.
        let coffee = try #require(store.addCustomTopic(title: "  上海咖啡  "))
        #expect(coffee.title == "上海咖啡")
        #expect(coffee.effectiveQuery == "上海咖啡")
        #expect(coffee.kind == .customTopic)
        #expect(coffee.isBuiltIn == false)
        #expect(coffee.isLocked == false)
        #expect(store.customChannels.contains(where: { $0.id == coffee.id }))
        #expect(store.isEnabled(coffee.id))

        // Duplicate custom title (including case-insensitive/whitespace variants) or built-in title is rejected.
        #expect(store.addCustomTopic(title: "上海咖啡") == nil)
        #expect(store.addCustomTopic(title: "  上海咖啡 ") == nil)
        #expect(store.addCustomTopic(title: "关注") == nil)
        #expect(store.addCustomTopic(title: " 推荐 ") == nil)

        // Explicit custom query is trimmed and preserved.
        let ai = try #require(store.addCustomTopic(title: "AI前沿", query: "  #AI大模型#  "))
        #expect(ai.title == "AI前沿")
        #expect(ai.query == "#AI大模型#")
        #expect(ai.effectiveQuery == "#AI大模型#")
        #expect(store.addCustomTopic(title: "ai前沿") == nil)

        // Persists across separate store instances.
        let reloaded = HomeChannelStore(userDefaults: defaults, storageKey: key)
        #expect(reloaded.customChannels.map(\.id) == [coffee.id, ai.id])
        #expect(reloaded.isEnabled(coffee.id))
        #expect(reloaded.isEnabled(ai.id))

        // Removing custom topic removes it from both customChannels and enabledChannels and persists.
        reloaded.removeCustomTopic(id: coffee.id)
        #expect(!reloaded.customChannels.contains(where: { $0.id == coffee.id }))
        #expect(!reloaded.isEnabled(coffee.id))
        #expect(reloaded.isEnabled(ai.id))

        let reloadedAfterRemove = HomeChannelStore(userDefaults: defaults, storageKey: key)
        #expect(reloadedAfterRemove.customChannels.map(\.id) == [ai.id])
        #expect(!reloadedAfterRemove.isEnabled(coffee.id))
    }

    // MARK: - Reset To Defaults

    @Test
    @MainActor
    func resetToDefaultsRestoresDefaultEnabledChannelsAndPersists() throws {
        let key = Self.isolatedKey("resetDefaults")
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        defer { defaults.removeObject(forKey: key) }

        let store = HomeChannelStore(userDefaults: defaults, storageKey: key)
        store.disable(id: HomeChannel.recommend.id)
        store.disable(id: HomeChannel.hotBoard.id)
        if let extra = store.availableBuiltInChannels.first(where: {
            $0.id != HomeChannel.recommend.id && $0.id != HomeChannel.hotBoard.id
        }) {
            store.enable(extra)
        }
        let custom = try #require(store.addCustomTopic(title: "露营"))
        store.move(fromOffsets: IndexSet(integer: store.enabledChannels.count - 1), toOffset: 1)

        store.resetToDefaults()

        #expect(store.enabledChannels.map(\.id) == HomeChannel.defaultEnabled.map(\.id))
        #expect(store.enabledChannels.map(\.title) == ["关注", "推荐", "榜单", "同城"])
        // Custom topics remain saved for quick re-enabling.
        #expect(store.customChannels.contains(where: { $0.id == custom.id }))
        #expect(!store.isEnabled(custom.id))

        let reloaded = HomeChannelStore(userDefaults: defaults, storageKey: key)
        #expect(reloaded.enabledChannels.map(\.id) == HomeChannel.defaultEnabled.map(\.id))
        #expect(reloaded.customChannels.contains(where: { $0.id == custom.id }))
    }

    // MARK: - Corrupted UserDefaults Fallback

    @Test
    @MainActor
    func corruptedUserDefaultsFallsBackSafelyAndGuaranteesFollowing() throws {
        let defaults = UserDefaults.standard

        let payloads: [Any] = [
            Data("not-valid-json{{{".utf8),
            Data("{}".utf8),
            Data("[]".utf8),
            "unexpected-string-value",
            12345,
        ]

        for (index, payload) in payloads.enumerated() {
            let key = Self.isolatedKey("corrupted.\(index)")
            defaults.removeObject(forKey: key)
            defer { defaults.removeObject(forKey: key) }

            defaults.set(payload, forKey: key)
            let store = HomeChannelStore(userDefaults: defaults, storageKey: key)

            #expect(store.enabledChannels.contains(where: { $0.id == HomeChannel.following.id }))
            #expect(store.enabledChannels.map(\.id) == HomeChannel.defaultEnabled.map(\.id))
        }

        // Valid JSON structure that omitted `.following` must still re-insert `.following` at index 0.
        struct PartialPersisted: Encodable {
            let enabledChannels: [HomeChannel]
            let customChannels: [HomeChannel]
        }
        let missingFollowingKey = Self.isolatedKey("missingFollowing")
        defaults.removeObject(forKey: missingFollowingKey)
        defer { defaults.removeObject(forKey: missingFollowingKey) }

        let encoded = try JSONEncoder().encode(
            PartialPersisted(enabledChannels: [.recommend, .local], customChannels: [])
        )
        defaults.set(encoded, forKey: missingFollowingKey)

        let recovered = HomeChannelStore(userDefaults: defaults, storageKey: missingFollowingKey)
        #expect(recovered.enabledChannels.first?.id == HomeChannel.following.id)
        #expect(recovered.enabledChannels.map(\.id) == ["following", "recommend", "local"])
    }

    // MARK: - WeiboApi.channelTimelineQuery

    @Test
    func channelTimelineQueryBuildsExpectedParameters() {
        let firstPage = WeiboApi.channelTimelineQuery(containerid: "102803_2222")
        #expect(firstPage["containerid"] == "102803_2222")
        #expect(firstPage["openApp"] == "0")
        #expect(firstPage["since_id"] == nil)

        let emptyCursor = WeiboApi.channelTimelineQuery(containerid: "102803_ctg1_2088_-_ctg1_2088", sinceId: "")
        #expect(emptyCursor["containerid"] == "102803_ctg1_2088_-_ctg1_2088")
        #expect(emptyCursor["openApp"] == "0")
        #expect(emptyCursor["since_id"] == nil)

        let paged = WeiboApi.channelTimelineQuery(containerid: "102803_2222", sinceId: "5120001234")
        #expect(paged["containerid"] == "102803_2222")
        #expect(paged["openApp"] == "0")
        #expect(paged["since_id"] == "5120001234")
    }

    // MARK: - ChannelFeedStore Caching, Pagination, Fallback & Mutations

    @Test
    @MainActor
    func feedStoreCachesPerChannelIDAndResetsCleanly() {
        let key = Self.isolatedKey("feedStoreCache")
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: key)
        defer { defaults.removeObject(forKey: key) }

        let store = HomeChannelStore(userDefaults: defaults, storageKey: key)
        let localStore1 = store.feedStore(for: .local)
        let localStore2 = store.feedStore(for: .local)
        let custom = store.addCustomTopic(title: "胶片") ?? HomeChannel(
            id: "custom.film",
            title: "胶片",
            kind: .customTopic,
            containerID: nil,
            query: "胶片",
            isBuiltIn: false,
            isLocked: false
        )
        let customStore = store.feedStore(for: custom)

        #expect(localStore1 === localStore2)
        #expect(localStore1 !== customStore)
        #expect(localStore1.channel.id == HomeChannel.local.id)

        localStore1.error = .transport("simulated")
        localStore1.reset()
        #expect(localStore1.posts.isEmpty)
        #expect(localStore1.isLoading == false)
        #expect(localStore1.isLoadingMore == false)
        #expect(localStore1.loaded == false)
        #expect(localStore1.reachedEnd == false)
        #expect(localStore1.error == nil)

        store.applyLike(id: "nonexistent", liked: true, attitudes: 99)
        store.applyRepost(id: "nonexistent")
        store.resetFeeds()
        #expect(localStore1.posts.isEmpty)
        #expect(customStore.posts.isEmpty)
    }

    @Test
    @MainActor
    func channelFeedStoreRefreshLoadMoreDedupesAndReset() async throws {
        let p1 = try Self.makePost(id: "101", text: "第一条", liked: false, attitudes: 5, reposts: 1)
        let p2 = try Self.makePost(id: "102", text: "第二条", liked: false, attitudes: 8, reposts: 3)
        let p3 = try Self.makePost(id: "103", text: "第三条", liked: false, attitudes: 12, reposts: 4)

        let feedStore = ChannelFeedStore(
            channel: .local,
            fetchChannel: { containerID, sinceId in
                #expect(containerID == HomeChannel.local.containerID)
                if sinceId == nil {
                    return WeiboApi.Page(payload: [p1, p2], nextCursor: "cursor-2")
                } else {
                    #expect(sinceId == "cursor-2")
                    // Include duplicate p2 to verify deduplication.
                    return WeiboApi.Page(payload: [p2, p3], nextCursor: nil)
                }
            }
        )

        #expect(feedStore.posts.isEmpty)
        #expect(!feedStore.loaded)

        await feedStore.refresh()
        #expect(feedStore.loaded == true)
        #expect(feedStore.posts.map(\.id) == ["101", "102"])
        #expect(feedStore.hasNextCursor == true)
        #expect(feedStore.reachedEnd == false)
        #expect(feedStore.error == nil)

        await feedStore.loadMore()
        #expect(feedStore.posts.map(\.id) == ["101", "102", "103"])
        #expect(feedStore.hasNextCursor == false)
        #expect(feedStore.reachedEnd == true)

        // Direct external write-back mutations
        feedStore.applyLike(id: "101", liked: true, attitudes: 42)
        #expect(feedStore.posts[0].liked == true)
        #expect(feedStore.posts[0].attitudesCount == 42)

        feedStore.applyRepost(id: "102")
        #expect(feedStore.posts[1].repostsCount == 4)

        // Reset clears all loaded state
        feedStore.reset()
        #expect(feedStore.posts.isEmpty)
        #expect(feedStore.loaded == false)
        #expect(feedStore.reachedEnd == false)
        #expect(feedStore.hasNextCursor == false)
        #expect(feedStore.error == nil)
    }

    @Test
    @MainActor
    func channelFeedStoreFallsBackToSearchAndHandlesCustomTopic() async throws {
        let fallbackPost = try Self.makePost(id: "201", text: "同城搜索兜底内容")
        let fallbackStore = ChannelFeedStore(
            channel: .local,
            fetchChannel: { _, _ in
                throw WeiboError.shape("empty container")
            },
            fetchSearch: { query, page in
                #expect(query == "同城")
                #expect(page == 1)
                return WeiboApi.Page(payload: [fallbackPost], nextCursor: nil)
            }
        )

        await fallbackStore.refresh()
        #expect(fallbackStore.loaded == true)
        #expect(fallbackStore.posts.map(\.id) == ["201"])
        #expect(fallbackStore.error == nil)
        #expect(fallbackStore.reachedEnd == true)

        let topic = HomeChannel(
            id: "custom-coffee",
            title: "咖啡",
            kind: .customTopic,
            containerID: nil,
            query: "#手冲咖啡#",
            isBuiltIn: false,
            isLocked: false
        )
        let topicPost = try Self.makePost(id: "301", text: "手冲咖啡笔记")
        let topicStore = ChannelFeedStore(
            channel: topic,
            fetchChannel: { _, _ in
                Issue.record("customTopic should route to fetchSearch, not fetchChannel")
                return WeiboApi.Page(payload: [], nextCursor: nil)
            },
            fetchSearch: { query, page in
                #expect(query == "#手冲咖啡#")
                #expect(page == 1)
                return WeiboApi.Page(payload: [topicPost], nextCursor: nil)
            }
        )

        await topicStore.refresh()
        #expect(topicStore.loaded == true)
        #expect(topicStore.posts.map(\.id) == ["301"])
        #expect(topicStore.error == nil)
    }

    @Test
    @MainActor
    func channelFeedStoreToggleLikeRollbackAndRepost() async throws {
        let post = try Self.makePost(id: "401", liked: false, attitudes: 10, reposts: 2)

        // Failing like should roll back optimistic update without setting list error.
        let failingLikeStore = ChannelFeedStore(
            channel: .tech,
            fetchChannel: { _, _ in WeiboApi.Page(payload: [post], nextCursor: nil) },
            likeAction: { _, _ in throw WeiboError.api(errno: 100001, message: "like failed") },
            repostAction: { _, _ in }
        )
        await failingLikeStore.refresh()
        let likedOK = await failingLikeStore.toggleLike(failingLikeStore.posts[0])
        #expect(likedOK == false)
        #expect(failingLikeStore.posts[0].liked == false)
        #expect(failingLikeStore.posts[0].attitudesCount == 10)
        #expect(failingLikeStore.error == nil)

        // Successful repost increments count.
        let repostOK = await failingLikeStore.repost(failingLikeStore.posts[0])
        #expect(repostOK == true)
        #expect(failingLikeStore.posts[0].repostsCount == 3)
    }
}
