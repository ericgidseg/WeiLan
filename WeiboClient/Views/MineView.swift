import SwiftUI

// MARK: - 我的（屏 18，spec v1.8a §2：取消齿轮弹层，设置六组平铺）

/// v1.8a 结构（自上而下固定 9 段）：
/// ① 透明底头卡（右端轻 chevron 提示进主页）→ ② 消息/关注与粉丝入口组
/// → ③ 外观 → ④ 浏览与播放 → ⑤ 阅读 → ⑥ 数据 → ⑦ 关于
/// → ⑧ 独立居中红字「退出登录」组 → ⑨ Made with AirBuild 页脚。
///
/// - 原 SettingsSheet 六组一行不丢搬进来（复制诊断/反馈问题保留在关于组）；
///   齿轮与独立设置弹层取消，导航栏右侧留空。
/// - 未登录进不到这屏（根态是引导页），不画未登录态，也不重复第二份账号卡。
struct MineView: View {
    /// 消息中心未读数（入口行尾角标）——与首页 tray 角标同源一个实例。
    @ObservedObject var notifications: NotificationStore
    @ObservedObject private var session = SessionStore.shared
    @Environment(\.openURL) private var openURL

    // 外观三选（root 用同名 key 应用 .preferredColorScheme）
    @AppStorage("wl.appearance") private var appearance = "system"
    // 浏览与播放（spec §11/文案 copy.md §10）：只出 UI + 持久化，行为接线在消费方
    @AppStorage("wl.autoplayVideo") private var autoplayVideo = false
    @AppStorage("wl.mutedPlayback") private var mutedPlayback = true
    @AppStorage("wl.dataSaver") private var dataSaver = false
    // 阅读
    @AppStorage("wl.fontSize") private var fontSize = "standard"
    @AppStorage("wl.autoRefresh") private var autoRefresh = true
    @AppStorage("wl.restorePosition") private var restorePosition = false
    @AppStorage(WLRefreshPosition.storageKey)
    private var refreshPositionRaw: String = WLRefreshPosition.defaultValue.rawValue

    private var refreshPosition: WLRefreshPosition {
        WLRefreshPosition(rawValue: refreshPositionRaw) ?? WLRefreshPosition.defaultValue
    }

    @State private var showSignOutConfirm = false
    /// 反馈问题（spec §21）→ AirFeedback 表单
    @State private var showFeedback = false
    /// 数据组两行副行「共占 xx MB」的数字部分，算不出显「—」
    @State private var imageCacheMB = "—"
    @State private var weiboCacheMB = "—"

    var body: some View {
        List {
            // ① 透明底头卡（spec v1.8a §2.2）：.id(uid) 让 uid 迟到/换号时整卡重建
            Section {
                MineHeaderCard(uid: session.uid ?? "")
                    .id(session.uid ?? "")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))

            // ② 个人入口组：消息（未读角标）/ 关注与粉丝
            Section {
                NavigationLink {
                    MessageCenterView(notifications: notifications)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "tray.full")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.wl.t2)
                            .frame(width: 24, alignment: .center)
                            .accessibilityHidden(true)
                        Text("消息")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.wl.t1)
                        Spacer(minLength: 8)
                        UnreadBadge(count: notifications.counts.navBadge)
                    }
                    .padding(.vertical, 8) // 行高 48+
                }
                .accessibilityValue(
                    notifications.counts.navBadge > 0
                        ? "\(notifications.counts.navBadge) 条新消息" : ""
                )

                NavigationLink {
                    UserListView(uid: session.uid ?? "",
                                 kind: .following, title: "关注与粉丝", showSegment: true)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.2")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.wl.t2)
                            .frame(width: 24, alignment: .center)
                            .accessibilityHidden(true)
                        Text("关注/粉丝")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.wl.t1)
                        Spacer(minLength: 8)
                    }
                    .padding(.vertical, 8)
                }
            }

            // ③ 外观组：分段三选（@AppStorage wl.appearance，默认跟随系统）
            Section("外观") {
                VStack(alignment: .leading, spacing: 8) {
                    WLSettingsRowLabel(icon: "circle.lefthalf.filled", title: "外观")
                    Picker("外观", selection: $appearance) {
                        Text("深色").tag("dark")
                        Text("浅色").tag("light")
                        Text("跟随系统").tag("system")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.vertical, 4)
            }

            // ④ 浏览与播放组（v1.7 行一行不丢；自动播放副行随总开关显隐）
            Section("浏览与播放") {
                Toggle(isOn: $autoplayVideo) {
                    WLSettingsRowLabel(
                        icon: "play.circle",
                        title: "自动播放视频",
                        subtitle: autoplayVideo ? "只在 Wi-Fi 下自动播放" : nil
                    )
                }
                Toggle(isOn: $mutedPlayback) {
                    WLSettingsRowLabel(
                        icon: "speaker.slash",
                        title: "静音播放",
                        subtitle: "视频先静音，点一下出声"
                    )
                }
                Toggle(isOn: $dataSaver) {
                    WLSettingsRowLabel(
                        icon: "antenna.radiowaves.left.and.right",
                        title: "省流量模式",
                        subtitle: "用流量时图片先加载小图，点开再看大图"
                    )
                }
            }

            // ⑤ 阅读组：字号行补 textformat.size 标题行（v1.8a §2.2——去掉弹窗
            // 语义后单独一排分段缺主语）；自动刷新/回上次位置照旧
            Section("阅读") {
                VStack(alignment: .leading, spacing: 8) {
                    WLSettingsRowLabel(icon: "textformat.size", title: "字号")
                    Picker("字号", selection: $fontSize) {
                        Text("小").tag("small")
                        Text("标准").tag("standard")
                        Text("大").tag("large")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.vertical, 4)

                Toggle(isOn: $autoRefresh) {
                    WLSettingsRowLabel(
                        icon: "arrow.clockwise",
                        title: "打开时自动刷新",
                        subtitle: "每次打开微澜，首页自动刷到最新"
                    )
                }
                Toggle(isOn: $restorePosition) {
                    WLSettingsRowLabel(
                        icon: "bookmark",
                        title: "回到上次的位置",
                        subtitle: "下次打开接着上次看到的地方"
                    )
                }

                NavigationLink {
                    RefreshPositionSettingsView()
                        .wlHideTabBarInPushedPage()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.up.to.line")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.wl.t2)
                            .frame(width: 24, alignment: .center)
                            .accessibilityHidden(true)
                        Text("首页刷新后的位置")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.wl.t1)
                        Spacer(minLength: 8)
                        Text(refreshPosition.title)
                            .font(.system(size: 14))
                            .foregroundStyle(Color.wl.t3)
                    }
                    .padding(.vertical, 8)
                }
            }

            // ⑥ 数据组：副行「共占 xx MB」替实际数字，清除 toast 统一「清好了」
            Section("数据") {
                Button {
                    WeiboImageLoader.shared.clearDiskCache()
                    WLToastCenter.shared.show("清好了")
                    Task { await refreshCacheUsage() }
                } label: {
                    WLSettingsRowLabel(
                        icon: "trash",
                        title: "清除图片缓存",
                        subtitle: "共占 \(imageCacheMB) MB，图片会重新下载"
                    )
                }
                .buttonStyle(.plain)

                Button {
                    CacheStore.shared.clearAll()
                    // 副行承诺「微博和浏览位置会清掉」——滚动锚点一并清
                    UserDefaults.standard.removeObject(forKey: "wl.feedScrollAnchor")
                    WLToastCenter.shared.show("清好了")
                    Task { await refreshCacheUsage() }
                } label: {
                    WLSettingsRowLabel(
                        icon: "trash",
                        title: "清除微博缓存",
                        subtitle: "共占 \(weiboCacheMB) MB，微博和浏览位置会清掉"
                    )
                }
                .buttonStyle(.plain)
            }

            // ⑦ 关于组：品牌区（全产品唯一产品名位置，copy.md §2）+ 版本/打开/
            // 复制诊断/反馈问题四行
            Section {
                VStack(spacing: 6) {
                    WLRippleMark(size: 32)
                        .padding(.bottom, 2)
                    Text("微澜")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.wl.t1)
                    Text("微波之间，静观世界")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .listRowInsets(EdgeInsets())

                HStack(spacing: 12) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.wl.t2)
                        .frame(width: 24, alignment: .center)
                    Text("版本")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.wl.t1)
                    Spacer()
                    Text(appVersion)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(Color.wl.t3)
                }
                .padding(.vertical, 8)

                Button {
                    if let url = URL(string: "https://m.weibo.cn") { openURL(url) }
                } label: {
                    WLSettingsRowLabel(icon: "safari", title: "在浏览器打开 m.weibo.cn")
                }
                .buttonStyle(.plain)

                // 会话诊断：登录态事件链 + 第一个被拒请求原文，票据只名不值。
                Button {
                    Task {
                        let text = await SessionDiagnostics.shared.report()
                        UIPasteboard.general.string = text
                        WLToastCenter.shared.show("已复制，直接贴过来就行")
                    }
                } label: {
                    WLSettingsRowLabel(icon: "doc.on.doc", title: "复制诊断信息")
                }
                .buttonStyle(.plain)

                Button {
                    showFeedback = true
                } label: {
                    WLSettingsRowLabel(icon: "exclamationmark.bubble", title: "反馈问题")
                }
                .buttonStyle(.plain)
            }

            // ⑧ 独立危险操作组：居中红字退出登录（不塞头卡防误触、不重复账号卡）
            Section {
                Button {
                    showSignOutConfirm = true
                } label: {
                    Text("退出登录")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.wl.danger)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }

            // ⑨ 页脚：Made with AirBuild 透明底居中
            Section {
                MadeWithAirBuild()
                    .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.wl.bg)
        .tint(Color.wl.accent)
        .navigationTitle("我的")
        // v1.8a：导航栏右侧留空——齿轮与独立设置弹层取消
        .sheet(isPresented: $showFeedback) {
            FeedbackView()
        }
        .confirmationDialog(
            "退出微澜？",
            isPresented: $showSignOutConfirm,
            titleVisibility: .visible
        ) {
            Button("退出", role: .destructive) { session.signOut() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会清掉这台设备上的登录状态，微博账号不受影响。")
        }
        // v1.8a §2.3：进页同步刷未读 + 两项缓存用量（store 内部有 60s 合并闸）
        .task { await notifications.refreshCounts() }
        .task { await refreshCacheUsage() }
    }

    /// 数据组两行用量：扫目录取大小都丢后台，主线程只写回文案。
    private func refreshCacheUsage() async {
        async let imageBytes = Task.detached { WeiboImageLoader.shared.diskUsage() }.value
        async let weiboBytes = Task.detached { WLCacheUsage.weiboStoreBytes() }.value
        imageCacheMB = WLCacheUsage.mbText(await imageBytes)
        weiboCacheMB = WLCacheUsage.mbText(await weiboBytes)
    }

    /// 「x.x (build)」（spec §11：排查要它）；infoDictionary 缺键退回「1.0」
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String,
              let build = info?["CFBundleVersion"] as? String
        else { return "1.0" }
        return "\(short) (\(build))"
    }
}

// MARK: - 头卡（spec v1.8a §2.2 ①：透明底不卡片化，右端轻 chevron）

/// [64 圆头像] 用户名 20 Semibold + 认证标 / 简介一行 15 t2 截断，
/// 右端 chevron.right（13pt t3 与头像名称垂直居中，v1.8a 新增——合并设置后
/// 下方全是设置项，箭头明确传达「点顶部头卡进自己的主页」）；
/// 下行统计「微博 N · 关注 N · 粉丝 N」（数字 17 Semibold t1、词 13 t2、
/// 千分位；关注/粉丝两段内层按钮优先命中 → 屏 11，不穿透）。
/// 点头卡任意处 → 屏 10 自己的主页（uid 为空时点不动）。
private struct MineHeaderCard: View {
    let uid: String
    @StateObject private var store: ProfileStore
    @Environment(\.wlNavigate) private var navigate
    /// 昵称/头像缓存——与原 SettingsSheet 账号行同一份 AppStorage。
    @AppStorage("wl.userName") private var cachedName = ""
    @AppStorage("wl.userAvatar") private var cachedAvatar = ""

    init(uid: String) {
        self.uid = uid
        _store = StateObject(wrappedValue: ProfileStore(uid: uid))
    }

    /// 名/头像降级链：接口真数据 → 本地缓存 → 「—」/灰圈占位。
    private var user: WeiboUser? { store.user }
    private var name: String {
        user?.screenName ?? (cachedName.isEmpty ? "—" : cachedName)
    }
    private var avatarURL: URL? {
        (user?.avatar ?? cachedAvatar).flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                avatar
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(name)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.wl.t1)
                            .lineLimit(1)
                        if user?.verified == true {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.wl.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    if let bio = user?.description, !bio.isEmpty {
                        Text(bio)
                            .font(.system(size: 15))
                            .foregroundStyle(Color.wl.t2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                // v1.8a：右端轻 chevron 提示头卡可进主页（13pt t3）
                Image(systemName: "chevron.right")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t3)
                    .accessibilityHidden(true)
            }

            statsRow
        }
        .padding(.horizontal, 16) // insetGrouped 行盒左右内边对齐下方分组
        // 整卡可点 → 屏 10（spec「点头卡任意处」）；统计行关注/粉丝内层按钮
        // 命中区域更深优先吃掉点击，不会穿透成进主页。
        .contentShape(.rect)
        .onTapGesture {
            guard !uid.isEmpty else { return }
            navigate(UserLink(uid: uid))
        }
        // v1.8a §2.4 VoiceOver：整卡一个可点元素 + 主页动作
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(name)，个人主页，微博 \(user?.statusesCount ?? 0)，关注 \(user?.friendsCount ?? 0)，粉丝 \(user?.followersCount ?? 0)"
        )
        .accessibilityAction(named: "查看个人主页") {
            guard !uid.isEmpty else { return }
            navigate(UserLink(uid: uid))
        }
        .task {
            guard !uid.isEmpty else { return }
            await store.refreshProfile()
        }
        // 拉到真数据后回写缓存，与下次冷启头卡同源。
        .onChange(of: store.user?.id) { _, _ in
            guard let user = store.user else { return }
            cachedName = user.screenName
            cachedAvatar = user.avatar ?? ""
        }
    }

    @ViewBuilder
    private var avatar: some View {
        if let avatarURL {
            RemoteImage(url: avatarURL, aspect: 1, bucket: .avatar)
                .frame(width: 64, height: 64)
                .clipShape(Circle())
        } else {
            // 接口/缓存都没有头像时的中性占位——RemoteImage(nil) 会亮错误块
            Circle()
                .fill(Color.wl.surface2)
                .frame(width: 64, height: 64)
        }
    }

    /// 「微博 N · 关注 N · 粉丝 N」：关注/粉丝两段内层按钮 → 屏 11
    /// （标题「关注」/「粉丝」）。数字 nil → `—`（spec §20）。
    private var statsRow: some View {
        HStack(spacing: 8) {
            stat(word: "微博", count: user?.statusesCount)
            dot
            Button {
                guard !uid.isEmpty else { return }
                navigate(RelationLink(uid: uid, kind: .following, title: "关注"))
            } label: {
                stat(word: "关注", count: user?.friendsCount)
                    .frame(minHeight: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            dot
            Button {
                guard !uid.isEmpty else { return }
                navigate(RelationLink(uid: uid, kind: .followers, title: "粉丝"))
            } label: {
                stat(word: "粉丝", count: user?.followersCount)
                    .frame(minHeight: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
    }

    private var dot: some View {
        Text("·")
            .font(.system(size: 13))
            .foregroundStyle(Color.wl.t3)
    }

    /// 千分位数字 17 Semibold t1 + 词 13 t2（spec §20 同 §16.3 统计行规格）。
    private func stat(word: String, count: Int?) -> some View {
        HStack(spacing: 4) {
            Text(count?.formatted(.number) ?? "—")
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.wl.t1)
            Text(word)
                .font(.system(size: 13))
                .foregroundStyle(Color.wl.t2)
        }
    }
}
