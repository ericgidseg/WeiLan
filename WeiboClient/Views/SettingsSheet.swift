import SwiftUI

// MARK: - 设置（spec §11）

/// `.sheet`（.medium + .large），分组 List 六组（组序固定，spec §11 / copy.md §10）：
/// 账号 / 外观 / 浏览与播放 / 阅读 / 数据 / 关于（品牌区「微澜 + 微波之间，
/// 静观世界」——全产品唯一出现产品名的地方，copy.md §2）。
struct SettingsSheet: View {
    @ObservedObject private var session = SessionStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    /// 外观三选（root 用同名 key 应用 .preferredColorScheme）
    @AppStorage("wl.appearance") private var appearance = "system"
    /// 账号区昵称/头像缓存——接口拿不到时也不留空行
    @AppStorage("wl.userName") private var cachedName = ""
    @AppStorage("wl.userAvatar") private var cachedAvatar = ""

    // 浏览与播放（v1.7，spec §11）：这里只出 UI + 持久化，行为接线在消费方
    /// 自动播放视频：默认关；副行只在开关打开时出现
    @AppStorage("wl.autoplayVideo") private var autoplayVideo = false
    /// 静音播放：默认开
    @AppStorage("wl.mutedPlayback") private var mutedPlayback = true
    /// 省流量模式：默认关
    @AppStorage("wl.dataSaver") private var dataSaver = false

    // 阅读（v1.7，spec §11）
    /// 字号三选 small/standard/large：只改微博正文 14/16/18，界面文字不动
    @AppStorage("wl.fontSize") private var fontSize = "standard"
    /// 打开时自动刷新：默认开
    @AppStorage("wl.autoRefresh") private var autoRefresh = true
    /// 回到上次的位置：默认关
    @AppStorage("wl.restorePosition") private var restorePosition = false
    /// 首页刷新后的位置：默认保留阅读位置
    @AppStorage(WLRefreshPosition.storageKey)
    private var refreshPositionRaw: String = WLRefreshPosition.defaultValue.rawValue

    private var refreshPosition: WLRefreshPosition {
        WLRefreshPosition(rawValue: refreshPositionRaw) ?? WLRefreshPosition.defaultValue
    }

    @State private var showLogin = false
    @State private var showSignOutConfirm = false
    /// 反馈问题（spec §21）→ AirFeedback 表单
    @State private var showFeedback = false
    /// 数据组两行副行里「共占 xx MB」的数字部分，算不出显「—」
    @State private var imageCacheMB = "—"
    @State private var weiboCacheMB = "—"

    var body: some View {
        NavigationStack {
            List {
                accountSection
                appearanceSection
                playbackSection
                readingSection
                dataSection
                aboutSection
                Section {
                    MadeWithAirBuild()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.wl.t3)
                    }
                    .accessibilityLabel("关闭")
                }
            }
            // sheet 里的 toast 要在 sheet 自己的 overlay 再铺一份（WLToast.swift 注）
            .overlay(alignment: .bottom) { WLToastOverlay() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .tint(Color.wl.accent)
        .fullScreenCover(isPresented: $showLogin) {
            LoginView(isPresented: $showLogin)
        }
        // 反馈问题（spec §11/§21）：AirFeedback 表单，表单词已随 copy.md 本地化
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
        .task { await fetchProfileIfNeeded() }
        .task { await refreshCacheUsage() }
    }

    // MARK: - 账号

    @ViewBuilder
    private var accountSection: some View {
        Section("账号") {
            if session.isLoggedIn {
                HStack(spacing: 12) {
                    if !cachedAvatar.isEmpty {
                        RemoteImage(url: URL(string: cachedAvatar), aspect: 1, bucket: .avatar)
                            .frame(width: 40, height: 40)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 40))
                            .foregroundStyle(Color.wl.t3)
                    }
                    Text(cachedName.isEmpty ? "已登录微博" : cachedName)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.wl.t1)
                    Spacer()
                    Button("退出登录") { showSignOutConfirm = true }
                        .font(.system(size: 15))
                        .foregroundStyle(Color.wl.danger)
                }
            } else {
                Button {
                    showLogin = true
                } label: {
                    Label("登录微博", systemImage: "person.crop.circle.badge.plus")
                        .foregroundStyle(Color.wl.accent)
                }
            }
        }
    }

    /// 拿当前用户昵称/头像：m.weibo.cn 个人主页容器的 userInfo。
    /// 失败静默——账号行退回「已登录微博」。
    private func fetchProfileIfNeeded() async {
        guard session.isLoggedIn, let uid = session.uid, !uid.isEmpty else { return }
        if !cachedName.isEmpty { return }
        guard let data = try? await WeiboApi.shared.getIndex(
            containerid: "100505\(uid)"
        ), let user = WeiboUser(json: data["userInfo"] ?? data["user"]) else { return }
        cachedName = user.screenName
        cachedAvatar = user.avatar ?? ""
    }

    // MARK: - 外观

    private var appearanceSection: some View {
        Section("外观") {
            Picker("外观", selection: $appearance) {
                Text("深色").tag("dark")
                Text("浅色").tag("light")
                Text("跟随系统").tag("system")
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - 浏览与播放（v1.7 新增，spec §11；文案全按 copy.md §10）

    private var playbackSection: some View {
        Section("浏览与播放") {
            // 自动播放默认关：总开关关掉时副行不出现（行本身保留）——
            // Wi-Fi 限定这个行为连同它的说明一起隐藏（spec §11/copy.md §10）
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
    }

    // MARK: - 阅读（v1.7 新增；组名就叫「阅读」不带刷新，copy.md §10）

    private var readingSection: some View {
        Section("阅读") {
            // 字号三选照外观组分段三选的模式；只改微博正文 14/16/18，
            // 界面文字不动——正文消费侧接线不归这里，此处只管持久化
            Picker("字号", selection: $fontSize) {
                Text("小").tag("small")
                Text("标准").tag("standard")
                Text("大").tag("large")
            }
            .pickerStyle(.segmented)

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
    }

    // MARK: - 数据

    private var dataSection: some View {
        Section("数据") {
            // 用量进副行（Camo 定稿 spec §11）：「共占 xx MB，…」，算不出显「—」；
            // 清除 toast 统一「清好了」（copy.md v1.7，原「已清理 N MB」作废）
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
                // 副行承诺「微博和浏览位置会清掉」——滚动锚点一并清。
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
    }

    /// 数据组两行的用量：图片缓存放 Library/Caches/weibo-img，文件多，
    /// 扫目录取大小都丢后台，主线程只负责写回文案。
    private func refreshCacheUsage() async {
        async let imageBytes = Task.detached { WeiboImageLoader.shared.diskUsage() }.value
        async let weiboBytes = Task.detached { WLCacheUsage.weiboStoreBytes() }.value
        imageCacheMB = WLCacheUsage.mbText(await imageBytes)
        weiboCacheMB = WLCacheUsage.mbText(await weiboBytes)
    }

    // MARK: - 关于（品牌区全产品唯一：copy.md §2）

    private var aboutSection: some View {
        Section {
            VStack(spacing: 4) {
                Text("微澜")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.wl.t1)
                Text("微波之间，静观世界")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.wl.t2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowInsets(EdgeInsets())

            // 版本行尾带 build 号小字 13 t3（spec §11：排查要它）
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
                    .foregroundStyle(Color.wl.t3)
            }
            .padding(.vertical, 8) // 行高 48+（spec §11）

            Button {
                if let url = URL(string: "https://m.weibo.cn") { openURL(url) }
            } label: {
                WLSettingsRowLabel(icon: "safari", title: "在浏览器打开 m.weibo.cn")
            }
            .buttonStyle(.plain)

            // 会话诊断（build diag1）：登录态事件链 + 第一个被拒请求
            // 原文，票据只名不值。真机没有 log 可看，复制出来就是打点。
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

            // 反馈问题（v1.7 spec §11/§21）→ AirFeedback 表单
            Button {
                showFeedback = true
            } label: {
                WLSettingsRowLabel(icon: "exclamationmark.bubble", title: "反馈问题")
            }
            .buttonStyle(.plain)
        }
    }

    /// 「x.x (build)」（spec §11）；infoDictionary 缺键退回「1.0」
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String,
              let build = info?["CFBundleVersion"] as? String
        else { return "1.0" }
        return "\(short) (\(build))"
    }
}
