import SwiftUI

// MARK: - 趋势（屏 17，spec v1.8 §19；v1.8d §27：五榜横向翻页容器）

/// 底部标签栏第二枚。固定头栏「趋势」+ 胶囊榜签钉在头栏下（不随内容
/// 滚走），进页直接展示热搜五榜（全站 / 文娱 / 社会 / 生活 / 个性化），
/// 不再包外层「热搜 | 热门」分段（推荐流已迁入首页）。
///
/// v1.8d §27 横滑切榜（用户真机反馈「趋势这里也加上滑动切换」）：
/// - 五个榜进横向分页容器（与首页关注/推荐同一套正交手势路线：外层横向
///   分页 ScrollView 套五个常驻纵向榜列表，竖滑滚动与横扫换榜天然不打架）；
///   每榜一个独立 `HotStore`，五个榜页常驻保活——切来切去列表不重建、
///   滚动位置各自留住。
/// - 顶部胶囊分段选中态跟手连续滑移，松手吸附；点胶囊整页平滑切榜。
/// - 默认落「全站」，相邻榜划到才拉（未拉过先出骨架行）；下拉刷新只刷
///   当前这一榜。
///
/// v1.8e 修两处真机案（yahaha 反馈）：
/// 1. 「下拉刷新后顶部空白」——嵌套横向分页容器把系统大标题导航栏的
///    滚动跟踪搞错乱（大标题/内联双标题同屏、导航栏透明塌空），刷新后
///    顶部留出整块导航栏高度的空白。改固定自绘头栏（同首页 v1.8 结论：
///    系统栏做不到的事自己画），下拉刷新状态与导航栏彻底解耦。
/// 2. 「点击/滑动切榜卡顿」——两个根因：(a) 原 shownBoards 惰性挂载在
///    滑动中途突变 @State，整个 LazyHStack 销毁重建；(b) 分页进度逐帧
///    写入宿主视图的 @State，body 每帧重算连带五个榜页。修法：五页
///    容器常驻不条件渲染（保活语义本来就是规格硬要求，懒加载下沉到
///    数据层预拉），分页状态全部收进独立子视图 `WLTrendPager` 自持，
///    逐帧更新不再外溢。
/// 3. 胶囊榜签从滚动内容里拿出来钉在头栏下（2026-11-27 设计口径
///    修订：「下拉刷新过程顶部结构保持原位不动」）——替代 v1.8d 的
///    「随内容滚走」；横滑照样跟手滑移，交互手感不变。
///
/// - 点任意榜词 → 留在趋势本栈内 push `SearchView(initialTerm:)` 预填直出，
///   返回退回趋势刚才的分榜与滚动位置（不切底栏、不触发整榜重拉）。
/// - 已有榜单时刷新失败原位保留榜单并弹顶部 3s 缓存提示条。
/// - spec §31.2 底栏重选：趋势标签根页重选经 `reselect` 进页——单击/双击
///   首击当前停靠榜回顶（scroll token），400ms 内第二击再补一发该榜重拉
///   （refresh token，与下拉同一条 store.refresh 路径）。
struct TrendingView: View {

    /// 底栏重选中转（spec §31.2）：scroll token 驱回顶、refresh token 驱刷当前榜。
    @ObservedObject var reselect: TabReselectCenter

    /// 点榜词回调（在趋势栈内 push 搜索预填）；nil 时榜行只读。
    var onPickTerm: ((String) -> Void)? = nil

    /// 五榜各持独立 store（顺序即分页顺序）：各自懒加载、各自保活。
    @StateObject private var realtimehotStore = HotStore(board: .realtimehot)
    @StateObject private var funStore = HotStore(board: .fun)
    @StateObject private var socialStore = HotStore(board: .social)
    @StateObject private var lifenavStore = HotStore(board: .lifenav)
    @StateObject private var minebandStore = HotStore(board: .mineband)

    /// 已有榜单时刷新失败的顶部降级条（spec §19：「没刷出来，先看缓存」）。
    @State private var showCachedBanner = false
    @State private var cachedBannerTask: Task<Void, Never>?

    private let boards: [(HotStore.Board, String)] = [
        (.realtimehot, "全站"), (.fun, "文娱"), (.social, "社会"),
        (.lifenav, "生活"), (.mineband, "个性化"),
    ]

    private func store(for board: HotStore.Board) -> HotStore {
        switch board {
        case .realtimehot: realtimehotStore
        case .fun: funStore
        case .social: socialStore
        case .lifenav: lifenavStore
        case .mineband: minebandStore
        }
    }

    var body: some View {
        WLTrendPager(
            boards: boards,
            stores: boards.map { store(for: $0.0) },
            reselect: reselect,
            onPickTerm: onPickTerm
        )
        .background(Color.wl.bg)
        // 固定自绘头栏（v1.8e）：标题 + 胶囊榜签都钉住不动，刷新过程
        // 顶部结构原位保持（设计口径 2026-11-27）。
        .navigationTitle("趋势")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .top) {
            if showCachedBanner {
                WLCachedBanner()
                    .padding(.top, 56) // 落在 54pt 头栏下方，不遮挡「趋势」标题
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.default, value: showCachedBanner)
        .onChange(of: realtimehotStore.error != nil) { _, _ in updateCachedBanner() }
        .onChange(of: funStore.error != nil) { _, _ in updateCachedBanner() }
        .onChange(of: socialStore.error != nil) { _, _ in updateCachedBanner() }
        .onChange(of: lifenavStore.error != nil) { _, _ in updateCachedBanner() }
        .onChange(of: minebandStore.error != nil) { _, _ in updateCachedBanner() }
    }

    /// 任意榜「有旧内容时刷新失败」→ 顶部 3s 缓存提示（spec §19 同款降级）。
    private func updateCachedBanner() {
        for board in boards.map(\.0) {
            let store = store(for: board)
            if store.error != nil, !store.items.isEmpty {
                showCachedBanner = true
                cachedBannerTask?.cancel()
                cachedBannerTask = Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    showCachedBanner = false
                }
                return
            }
        }
    }
}

// MARK: - 五榜横向分页容器（v1.8e 独立子视图：逐帧分页状态不外溢）

/// 横向分页 ScrollView + 固定头栏 + 钉顶胶囊榜签。分页进度、停靠页、
/// ScrollViewProxy 全部自持——宿主 `TrendingView` 不因逐帧滚动重算。
private struct WLTrendPager: View {

    let boards: [(HotStore.Board, String)]
    let stores: [HotStore]
    /// 底栏重选中转（spec §31.2）：scroll token 驱停靠榜回顶、refresh token 驱重拉。
    @ObservedObject var reselect: TabReselectCenter
    var onPickTerm: ((String) -> Void)? = nil

    /// 停靠榜次（过半翻转，与分页 settling 一致）——胶囊选中态读取它。
    @State private var settledBoard: HotStore.Board = .realtimehot
    /// 分页归一化进度 0…count-1（隔离在 WLPagerProgress 里：拖动只重绘胶囊滑块，不重算五个榜页）。
    @StateObject private var pagerProgress = WLPagerProgress()
    /// 分页容器的 ScrollViewProxy——点胶囊切榜经这里 scrollTo。
    @State private var pagerProxy: ScrollViewProxy?

    /// 各榜滚动位置记忆（榜词名次 id 锚点）——切榜保活语义（spec §27）：
    /// LazyHStack materialize 过的页不销毁，但纵向 ScrollView 离屏
    /// 仍可能丢偏移，逐榜锚点绑定做双保险，切回时原位保留。
    @State private var scrollAnchors: [HotStore.Board: Int?] = [:]

    private func store(for board: HotStore.Board) -> HotStore {
        guard let index = boards.firstIndex(where: { $0.0 == board }) else {
            return stores[0]
        }
        return stores[index]
    }

    var body: some View {
        VStack(spacing: 0) {
            // 固定头栏：标题居中 + .bar 材质向上越出安全区遮住状态栏底色，
            // 滚动内容从材质下穿过的观感与系统玻璃栏一致（同首页做法）。
            Text("趋势")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.wl.t1)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(alignment: .top) {
                    Rectangle()
                        .fill(.bar)
                        .ignoresSafeArea(.container, edges: .top)
                }
                .allowsHitTesting(false)

            // 钉顶胶囊榜签（2026-11-27 设计口径：刷新过程顶部结构原位
            // 不动）——跟手滑移由 pagerProgress 驱动，拖动中不重算下方五榜列表。
            WLHotBoardSegment(
                boards: boards,
                progress: pagerProgress,
                onPick: { target in
                    withAnimation(.easeOut(duration: 0.25)) {
                        pagerProxy?.scrollTo(target, anchor: .center)
                    }
                }
            )
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 10)

            Rectangle()
                .fill(Color.wl.hairline.opacity(0.6))
                .frame(height: 0.5)

            pager
        }
    }

    private var pager: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(boards, id: \.0) { board, _ in
                        boardPage(board)
                            .id(board)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            // 不挂 scrollPosition(id:) 双向绑定（v1.8e 修点签弹回）：
            // 初值即首榜不用恢复，追踪全靠下面几何回调；双向绑定在
            // scrollTo 动画中途会把旧停靠值回灌，掐断动画弹回原榜。
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                // 归一化分页进度：0 = 全站停稳，4 = 个性化停稳，拖动中连续。
                let travel = geo.contentSize.width - geo.containerSize.width
                guard travel > 0 else { return 0 }
                return geo.contentOffset.x / travel * CGFloat(boards.count - 1)
            } action: { _, newFraction in
                pagerProgress.fraction = newFraction
                // 过半即算切榜意图成立。
                let index = Int((newFraction + 0.5).rounded(.down))
                    .clamped(to: 0...(boards.count - 1))
                let settled = boards[index].0
                if settled != settledBoard {
                    settledBoard = settled
                    prefetch(settled)
                }
                // 划过一丁点也预拉相邻榜（骨架先行）——纯数据层操作，
                // 不碰任何视图状态，滑动中途绝不重建分页容器。
                if newFraction > 0.01 {
                    prefetch(boards[min(index + 1, boards.count - 1)].0)
                }
                if newFraction < Double(boards.count - 1) - 0.01, index > 0 {
                    prefetch(boards[index - 1].0)
                }
            }
            .onAppear { pagerProxy = proxy }
        }
        // spec §31.2 底栏双击成交：当前停靠榜延迟补一发重拉（回顶动画先起步，
        // 列表换新不撞动画）；刷成交瞬间停靠的那一榜，refresh 与下拉同一条
        // 路径，isLoading 护栏 + 「刷新中连击不叠加」。回顶本身由各榜页
        // 自己的 ScrollViewReader 监听 scroll token 落地（见 boardPage）。
        .onChange(of: reselect.trendingRefreshToken) { _, _ in
            let boardAtDeal = settledBoard
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                await store(for: boardAtDeal).refresh()
            }
        }
    }

    /// 相邻榜划到才拉（懒加载语义）：纯数据预拉，不碰视图状态。
    private func prefetch(_ board: HotStore.Board) {
        let store = store(for: board)
        if !store.loaded {
            Task { await store.refresh() }
        }
    }

    /// 单榜页：榜单内容纵向滚动（胶囊榜签已上钉，页内不再带分段）。
    /// spec §31.2 回顶走 scrollPosition 锚点赋值而不是 ScrollViewReader.scrollTo：
    /// LazyVStack 是 lazy 容器，滚深之后首行已回收，scrollTo 找不到目标直接
    /// 哑火；锚点绑定是滚动视图的 authoritative 位置描述，目标行实例化与否
    /// 都能到达。只有当前停靠榜动手，其余榜页原地不动（未拉过的页 guard 自挡）。
    private func boardPage(_ board: HotStore.Board) -> some View {
        let store = store(for: board)
        return ScrollView {
            LazyVStack(spacing: 0) {
                HotBoardRows(store: store, onPick: onPickTerm)
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: Binding(
            get: { scrollAnchors[board] ?? nil },
            set: { scrollAnchors[board] = $0 }
        ), anchor: .top)
        .refreshable { await store.refresh() }
        .onChange(of: reselect.trendingScrollToken) { _, _ in
            // 根页重选一律回顶（单击也在内）；榜词 id 即名次
            // （WeiboHotItem.id = rank），首行恒为 1。
            guard board == settledBoard, let firstID = store.items.first?.id else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                scrollAnchors[board] = firstID
            }
        }
    }
}
