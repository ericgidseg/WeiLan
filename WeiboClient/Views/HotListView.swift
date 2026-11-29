import SwiftUI

// MARK: - 热搜榜行（spec §16.2；v1.8d §27 起为趋势屏五榜分页容器内每榜的榜单体）

/// 无导航壳、无滚动容器——放进宿主纵向滚动即渲染：名次行 + 徽标 + 热度，
/// 行高 48 满宽 hairline。点行把词交给 `onPick`；nil 时行不可点。
///
/// v1.8d：榜分段从本层剥离——趋势屏由 `WLHotBoardSegment` 自绘跟手滑块
/// 承担（渲染在各榜页里、随内容滚走不钉顶，spec §27）；行层只管榜单本身。
struct HotBoardRows: View {
    @ObservedObject var store: HotStore

    /// 点词回调。屏 17 注入本栈 push 预填搜索；nil 时行只读。
    var onPick: ((String) -> Void)? = nil

    var body: some View {
        content
            .task {
                // 仅首次未加载时拉取，避免切榜保活期间反复重拉。
                guard !store.loaded else { return }
                await store.refresh()
            }
    }

    @ViewBuilder
    private var content: some View {
        if !store.items.isEmpty {
            ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle().fill(Color.wl.hairline).frame(height: 0.5)
                }
                row(item, isFirst: index == 0)
                    .id(item.id) // scrollPosition 记忆锚点（切榜保活）
            }
        } else if store.isLoading || !store.loaded {
            ListSkeletonRows(rowHeight: 48)
        } else if store.error != nil {
            statePage(title: "榜单没刷出来。", button: "重试") {
                Task { await store.refresh() }
            }
        } else {
            statePage(title: "这会儿没有榜单内容。", button: "刷新") {
                Task { await store.refresh() }
            }
        }
    }

    private func row(_ item: WeiboHotItem, isFirst: Bool) -> some View {
        HStack(spacing: 10) {
            Text("\(item.rank)")
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(item.rank <= 3 ? Color.wl.accent : Color.wl.t2)
                .frame(width: 26, alignment: .leading)

            Text(item.title)
                .font(.system(size: 16))
                .foregroundStyle(Color.wl.t1)
                .lineLimit(1)

            if isFirst, item.isTop {
                badge("置顶")
            }
            if let label = item.label {
                badge(label)
            }

            Spacer(minLength: 8)

            if let heat = item.heat, !heat.isEmpty {
                Text(heat)
                    .font(.system(size: 13))
                    .monospacedDigit()
                    .foregroundStyle(Color.wl.t3)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .contentShape(.rect)
        .onTapGesture {
            guard let onPick else { return }
            onPick(item.title)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(item.rank) 名，\(item.title)")
        .accessibilityHint(onPick == nil ? "" : "双击搜索")
    }

    /// 徽标胶囊：surface2 底、11 Semibold accent（spec §16.2）。
    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.wl.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.wl.surface2, in: Capsule())
    }

    private func statePage(title: String, button: String,
                           action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.wl.t2)
            Button(button, action: action)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.wl.accentOn)
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .background(Color.wl.accent, in: Capsule())
                .buttonStyle(.plain)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }
}

// MARK: - 五榜胶囊分段·跟手滑块（spec §27 v1.8d）

/// 与 `CapsuleSegment` 同款外观（surface2 底、选中 accent 底 + accentOn 字、
/// 选项等分撑满），但选中态不是离散跳变——accent 胶囊由分页归一化进度
/// `fraction`（0 = 全站停稳，N-1 = 末榜停稳，拖动中连续取值）驱动在两枚
/// 选项中心之间连续滑移，松手吸附；文字翻白跟随四舍五入后的停靠项
/// （拖动途中胶囊压到哪枚、哪枚就是白字，观感连续）。点选项回调 `onPick`
/// 做整页平滑切榜。
struct WLHotBoardSegment: View {
    let boards: [(HotStore.Board, String)]
    /// 分页归一化进度观察器 0…count-1（拖动中仅本分段重绘）。
    @ObservedObject var progress: WLPagerProgress
    /// 点选项切榜。
    var onPick: (HotStore.Board) -> Void

    var body: some View {
        let fraction = progress.fraction
        let count = boards.count
        let settled = Int((fraction + 0.5).rounded(.down))
            .clamped(to: 0...max(count - 1, 0))
        HStack(spacing: 4) {
            ForEach(boards.indices, id: \.self) { index in
                let board = boards[index]
                Button {
                    onPick(board.0)
                } label: {
                    Text(board.1)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(index == settled ? Color.wl.accentOn : Color.wl.t2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == settled ? .isSelected : [])
            }
        }
        .padding(3)
        .background {
            GeometryReader { geo in
                let n = CGFloat(count)
                let pad: CGFloat = 3
                let spacing: CGFloat = 4
                let w = (geo.size.width - pad * 2 - spacing * (n - 1)) / max(n, 1)
                let centerX = pad + fraction * (w + spacing) + w / 2
                Capsule()
                    .fill(Color.wl.accent)
                    .frame(width: w)
                    .position(x: centerX, y: geo.size.height / 2)
                    .allowsHitTesting(false)
            }
        }
        .background(Color.wl.surface2, in: Capsule())
    }
}

// MARK: - 屏 9 旧壳（spec v1.7 §22：不再是独立 push 屏，壳仅留过渡兼容）

/// 搜索页未输入态的热搜入口行/复核链路暂时还在 push 这个壳；
/// 对外接口（`HotListView(onPick:)`）不变。点词 = 调 onPick 后 pop 回搜索页。
/// v1.8d：榜分段改本地 @State（HotStore 一榜一实例后不再有可变 board），
/// 切榜重建子视图重拉——本壳只是 DEBUG 复核件，不做保活。
struct HotListView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var board: HotStore.Board = .realtimehot

    /// SearchView 给的回填闭包；nil 时行不可点。
    var onPick: ((String) -> Void)? = nil

    private let boards: [(HotStore.Board, String)] = [
        (.realtimehot, "全站"), (.fun, "文娱"), (.social, "社会"),
        (.lifenav, "生活"), (.mineband, "个性化"),
    ]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                CapsuleSegment(selection: $board, options: boards)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                HotListBoardPage(board: board, onPick: pickAndPop)
                    .id(board) // 切榜重建：store 一榜一实例，随 .id 重建即切数据
            }
        }
        .background(Color.wl.bg)
        .navigationTitle("热搜")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 屏 9 语义：词交回搜索页，自己 pop；nil 保持 nil（行只读，复核用）。
    private var pickAndPop: ((String) -> Void)? {
        guard let onPick else { return nil }
        return { word in
            onPick(word)
            dismiss()
        }
    }
}

/// 旧壳里的单榜内容：持本榜 store 渲染行。
private struct HotListBoardPage: View {
    @StateObject private var store: HotStore
    var onPick: ((String) -> Void)?

    init(board: HotStore.Board, onPick: ((String) -> Void)?) {
        _store = StateObject(wrappedValue: HotStore(board: board))
        self.onPick = onPick
    }

    var body: some View {
        HotBoardRows(store: store, onPick: onPick)
    }
}
