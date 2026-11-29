import SwiftUI

// MARK: - 读侧六屏导航 payload（spec §4/§16）

/// 个人主页。NavigationLink(value:) 或 `path.append(UserLink(uid:))` 进屏 10。
struct UserLink: Hashable {
    let uid: String
}

/// 关注/粉丝列表（屏 11）。`title` 直接作导航标题（「关注」/「粉丝」）。
struct RelationLink: Hashable {
    let uid: String
    let kind: WeiboApi.RelationKind
    let title: String
}

/// 转发链（屏 12）。
struct RepostChainLink: Hashable {
    let post: WeiboPost
}

/// 详情带「打开就聚焦评论条」标记（spec §6：卡操作条评论 → 详情+弹键盘）。
/// 点卡走 WeiboPost 普通进详情；点操作条「评论」走这里。
struct DetailLink: Hashable {
    let post: WeiboPost
    var focusComment = false
}

/// 趋势屏点榜词进搜索：在当前标签（趋势）导航栈内 push 搜索并预填词直出结果。
struct TermSearchLink: Hashable {
    let term: String
}

/// 任意层 view 往根导航栈推屏的通道——卡片在 NavigationLink 里没法再嵌
/// 链，深链之外的 push（如操作条「评论」→ DetailLink）走这个闭包。
/// 包一层 Sendable struct：Swift 6 下裸闭包环境值不是 Sendable。
struct WLNavigate: Sendable {
    private let push: @Sendable (AnyHashable) -> Void
    init(_ push: @escaping @Sendable (AnyHashable) -> Void) {
        self.push = push
    }
    func callAsFunction(_ value: AnyHashable) {
        push(value)
    }
}

enum WLNavigateKey: EnvironmentKey {
    static let defaultValue = WLNavigate { _ in }
}

/// 跨标签切换通道（spec v1.7 §22：搜索内热搜行 → 切趋势标签；
/// 趋势点词 → 切时间线标签）。ContentView 在 TabView 上注入一次，
/// 任意深度视图可切。Sendable 闭包包装同 WLNavigate。
struct WLSelectTab: Sendable {
    private let select: @Sendable (Int) -> Void
    init(_ select: @escaping @Sendable (Int) -> Void) { self.select = select }
    /// 0=时间线 1=趋势 2=我的（与 WLTab 声明序一致）
    func callAsFunction(_ tab: Int) { select(tab) }
}

enum WLSelectTabKey: EnvironmentKey {
    static let defaultValue = WLSelectTab { _ in }
}

extension EnvironmentValues {
    var wlNavigate: WLNavigate {
        get { self[WLNavigateKey.self] }
        set { self[WLNavigateKey.self] = newValue }
    }
    var wlSelectTab: WLSelectTab {
        get { self[WLSelectTabKey.self] }
        set { self[WLSelectTabKey.self] = newValue }
    }
}

/// 正文 `@昵称` 落点——昵称要先换 uid，走 MentionProfileView 搜人。
struct MentionLink: Hashable {
    let name: String
}

// MARK: - 私信三屏 payload（spec §18）

/// 私信会话列表（屏 15）。
struct DMListLink: Hashable {}

/// 聊天页（屏 16）：单聊 `uid`，群聊 `gid`，二选一。
/// `scheme` 存会话行带来的 sinaweibo 跳转，菜单「在微博上打开对话」用。
struct DMChatLink: Hashable {
    let uid: String?
    let gid: String?
    let scheme: String?

    /// 会话行开聊天：群聊取 `gid`，单聊取 `id`（=对方 uid）。
    init(conversation: DMConversation) {
        uid = conversation.gid == nil ? conversation.id : nil
        gid = conversation.gid
        scheme = conversation.scheme
    }

    init(uid: String) {
        self.uid = uid
        self.gid = nil
        self.scheme = nil
    }
}

/// `weilan://uid/{id}`（直进主页）与 `weilan://user/{name}`（昵称解主页）。
/// 卡内头像/名/富文本 @ 链统一走 `openURL`，由 ContentView 的 OpenURLAction
/// 翻译成 path.append——不用在 NavigationLink label 里再嵌 NavigationLink。
enum WLDeepLink {
    enum Target {
        case uid(String)
        case mention(String)
        case topic(String)
    }

    static func uidURL(_ uid: String) -> URL {
        URL(string: "weilan://uid")!.appendingPathComponent(uid)
    }

    static func mentionURL(_ name: String) -> URL {
        URL(string: "weilan://user")!.appendingPathComponent(name)
    }

    /// v1.8c：#话题# 深链，落点是应用内搜索预填直出（TermSearchLink）。
    static func topicURL(_ term: String) -> URL {
        URL(string: "weilan://topic")!.appendingPathComponent(term)
    }

    /// 非 weilan:// 或没带名字的 URL 返回 nil，交回系统打开。
    static func target(of url: URL) -> Target? {
        guard url.scheme == "weilan" else { return nil }
        let name = String(url.path(percentEncoded: false).dropFirst())
        guard !name.isEmpty else { return nil }
        switch url.host {
        case "uid": return .uid(name)
        case "user": return .mention(name)
        case "topic": return .topic(name)
        default: return nil
        }
    }
}

// MARK: - 胶囊分段（spec §16.1「微博|用户」/ §16.2 榜单 / §7 评论排序）

/// surface2 底、选中项 accent 底 + accentOn 字。`expands=false` 时按内容
/// 收紧（详情页评论排序用），否则选项等分撑满（搜索/热榜用）。
struct CapsuleSegment<Option: Hashable>: View {
    @Binding var selection: Option
    let options: [(value: Option, title: String)]
    var expands = true

    init(selection: Binding<Option>, options: [(Option, String)], expands: Bool = true) {
        _selection = selection
        self.options = options.map { (value: $0.0, title: $0.1) }
        self.expands = expands
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { index in
                let item = options[index]
                let selected = item.value == selection
                Button {
                    selection = item.value
                } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? Color.wl.accentOn : Color.wl.t2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(maxWidth: expands ? .infinity : nil)
                        .background {
                            if selected { Capsule().fill(Color.wl.accent) }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.wl.surface2, in: Capsule())
        .animation(.easeOut(duration: 0.15), value: selection)
    }
}

// MARK: - 未读胶囊（spec §18.2/§6：会话行未读 + 导航角标共用）

/// accent 底 accentOn 字 11 Semibold，最小 18pt 胶囊；N>99 显 `99+`。
/// `count <= 0` 时画空——外层一般自己判，这里兜底。
struct UnreadBadge: View {
    let count: Int
    /// 导航栏玻璃胶囊内紧凑模式：略矮一点，避免压住图标顶缘。
    var compact: Bool = false

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: compact ? 10 : 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.wl.accentOn)
                .padding(.horizontal, compact ? 4 : 5)
                .frame(minWidth: compact ? 16 : 18, minHeight: compact ? 16 : 18)
                .background(Color.wl.accent, in: Capsule())
                .accessibilityLabel("\(count) 条新消息")
        }
    }
}

// MARK: - UserRow（spec §16.4：屏 11 + 搜索用户结果复用）

/// 40 头像 + 名 15 Semibold + 认证 accent + 简介一行 13 t2 截断；
/// `following` 时右端 `已关注` 12 t3 只读（一期不画关注钮）。行高 60。
/// 行本身不自带跳转——外层包 `NavigationLink(value: UserLink(uid:))`。
struct UserRow: View {
    let user: WeiboUser

    var body: some View {
        HStack(spacing: 10) {
            RemoteImage(url: user.avatar.flatMap(URL.init(string:)), aspect: 1, bucket: .avatar)
                .frame(width: 40, height: 40)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(user.screenName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.wl.t1)
                        .lineLimit(1)
                    if user.verified {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.wl.accent)
                            .accessibilityHidden(true)
                    }
                }
                if let bio = user.description, !bio.isEmpty {
                    Text(bio)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t2)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if user.following {
                Text("已关注")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.wl.t3)
            }
        }
        .frame(minHeight: 60)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(user.screenName)\(user.verified ? "，认证" : "")"
            + (user.description.map { "，\($0)" } ?? "")
        )
    }
}

// MARK: - 列表骨架（spec §16.6：列表屏统一 3 行灰条，不画 shimmer）

struct ListSkeletonRows: View {
    var rowHeight: CGFloat = 60

    var body: some View {
        ForEach(0..<3, id: \.self) { index in
            if index > 0 {
                Rectangle().fill(Color.wl.hairline).frame(height: 0.5)
            }
            HStack(spacing: 10) {
                Circle().fill(Color.wl.surface2).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 6) {
                    bar(width: 110, height: 13)
                    bar(width: 180, height: 10)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: rowHeight)
        }
        .accessibilityHidden(true)
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        Color.wl.surface2
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: height / 2))
    }
}
