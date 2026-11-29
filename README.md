<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/showcase/hero-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/showcase/hero-light.png">
  <img alt="微澜 · Weilan — 安静克制的原生 iOS 微博客户端" src="docs/showcase/hero-light.png" width="100%">
</picture>

<br/>

<h1>微澜 · Weilan</h1>

<p>
  <strong>微波之间，静观世界</strong><br/>
  为 iOS 26 原生 Liquid Glass 与克制阅读体验打造的第三方微博客户端
</p>

<p>
  <img src="https://img.shields.io/badge/Platform-iOS%2026.0%2B-1F7FBB?style=flat-square&logo=apple&logoColor=white" alt="Platform iOS 26.0+">
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20Liquid%20Glass-0A84FF?style=flat-square" alt="SwiftUI + Liquid Glass">
  <img src="https://img.shields.io/badge/Version-v1.8.6-24292F?style=flat-square" alt="Version v1.8.6">
  <img src="https://img.shields.io/badge/Tests-110%20Passing-2DA44E?style=flat-square" alt="Tests 110 Passing">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-Personal%20Use%20Only-D97706?style=flat-square" alt="License Personal Use Only"></a>
</p>

<p>
  <a href="#demo">动态演示</a> &nbsp;·&nbsp;
  <a href="#features">功能亮点</a> &nbsp;·&nbsp;
  <a href="#preview">界面预览</a> &nbsp;·&nbsp;
  <a href="#design">设计理念</a> &nbsp;·&nbsp;
  <a href="#architecture">技术架构</a> &nbsp;·&nbsp;
  <a href="#quickstart">快速运行</a> &nbsp;·&nbsp;
  <a href="#license">许可协议</a>
</p>

</div>

---

<br/>

> **为什么做「微澜」？**
>
> 没有开屏广告、没有营销弹窗、没有喧宾夺主的红点与推荐噪音。**微澜**用冷调克制的「微澜蓝」作唯一主色，围绕 iOS 26 原生 Liquid Glass 质感、统一的三层视觉深度与细粒度原生手势，把刷微博还给「安静读内容、顺手做互动」本身。

<br/>

<a id="demo"></a>

## ✦ 动态演示 · Live Preview

<div align="center">

<img src="docs/showcase/demo.gif" alt="微澜 · Weilan 动态演示" width="840">

<br/><br/>

<table>
  <tr>
    <td align="center" width="25%"><strong>首页双栏与频道</strong><br/><sub>关注 / 推荐 / 榜单 / 同城 + 右上发博</sub></td>
    <td align="center" width="25%"><strong>内嵌转发景深</strong><br/><sub>纯白画布 · 轻灰描边引用卡 · 九宫格</sub></td>
    <td align="center" width="25%"><strong>通透详情与评论</strong><br/><sub>悬浮玻璃顶栏 · 热/时切换 · 收起底栏</sub></td>
    <td align="center" width="25%"><strong>浅深无缝过渡</strong><br/><sub>原生深色逐级抬升 · 消息中心联动</sub></td>
  </tr>
</table>

</div>

<br/>

<a id="features"></a>
<a id="preview"></a>

## ✦ 核心体验与界面预览 · Feature Showcase

### 01 · 沉浸信息流与自由频道

<div align="center">
  <img src="docs/showcase/showcase-feed.png" alt="首页信息流浅色与深色对比" width="100%">
</div>

<br/>

<table width="100%">
  <tr>
    <td width="50%" valign="top">
      <h4>可自定义首页频道</h4>
      默认内置<strong>关注、推荐、榜单、同城</strong>四大核心栏目，另提供科技、数码、娱乐、体育、美食、旅游、电影、游戏、搞笑、财经、摄影、社会共 12 个垂直频道，并支持自由添加任意<strong>自定义关键词 / 话题频道</strong>、拖拽排序与一键显隐。
    </td>
    <td width="50%" valign="top">
      <h4>顶栏 Liquid Glass 与释放底视野</h4>
      发布入口收进右上角独立 Liquid Glass 圆形按钮（<code>square.and.pencil</code>），与搜索/消息双钮玻璃胶囊自然并排（<code>99+</code> 未读角标独立留白），彻底移除遮挡阅读的右下角悬浮球。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h4>经典双列缩进与自适应媒体排版</h4>
      40pt 圆形头像钉顶左列，右列齐平对齐作者名、暖橙认证 V 标、正文（超长截断带 <code>...全文</code>）、<code>WLMediaLayout</code> 比例单图 / 视频 / 紧缝 <code>2.5pt</code> 九宫格（含长图顶裁徽章、视频时长胶囊），以及带独立右端星标收藏的操作条。
    </td>
    <td width="50%" valign="top">
      <h4>不打断阅读的刷新位置策略</h4>
      支持在设置中切换「<strong>保持当前阅读位置</strong>（新内容插在上方并弹出新增条数提示，轻点直达顶部）」与「<strong>刷新后回到顶部</strong>」，配合「回到上次位置」选项兼顾追新与深读。
    </td>
  </tr>
</table>

<br/>

### 02 · 通透详情与克制评论交互

<div align="center">
  <img src="docs/showcase/showcase-detail.png" alt="微博详情与评论区浅色与深色对比" width="100%">
</div>

<br/>

<table width="100%">
  <tr>
    <td width="50%" valign="top">
      <h4>悬浮 Liquid Glass 导航与边缘柔雾</h4>
      左侧圆形玻璃返回钮、右侧合体式「收藏星标 + 更多菜单」玻璃胶囊，配合 iOS 26 <code>.scrollEdgeEffectStyle(.soft, for: .top)</code>，正文与配图平滑滚透状态栏；全栈保留左缘右滑返回手势。
    </td>
    <td width="50%" valign="top">
      <h4>一体化互动分段与热 / 时排序</h4>
      轻分隔带下方紧接左对齐 <strong>评论 N · 赞 N · 转发 N</strong> 标签栏：评论段内联热度/最新切换图标与平滑短下划线指示器，赞与转发分段均接入真实列表分页与空/错态恢复。
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h4>舒朗双列评论、IP 属地与粉丝牌</h4>
      35pt 圆头像搭配柔和次深色昵称、按数据呈现的铁粉/金粉/钻粉徽章、行内官方表情、同基线排布的 <code>日期 · 来自 属地</code> + <code>回复</code> + 右下角心形赞，以及二级内嵌楼中楼回复块。
    </td>
    <td width="50%" valign="top">
      <h4>绝不自动抢屏的浮层输入底栏</h4>
      进入详情<strong>永不自动弹键盘</strong>——默认以悬浮玻璃「写评论...」胶囊 + 转发/点赞双圆钮收起呈现，完整留出阅读视口；仅在主动点击输入胶囊或评论「回复」时展开输入框。
    </td>
  </tr>
</table>

<br/>

### 03 · 完整微博阅读与互动链路

<div align="center">
  <img src="docs/showcase/showcase-ecosystem.png" alt="热搜五榜、消息中心与个人主页多屏联动" width="100%">
</div>

<br/>

<table width="100%">
  <tr>
    <td width="33%" valign="top">
      <h4>热搜五榜与全站搜索</h4>
      支持<strong>全站 / 文娱 / 社会 / 生活 / 个性化</strong>五榜热搜，精准识别置顶与热/新/沸/爆角标及万制热度；搜索支持微博/用户双段、本地历史单删与联想建议词。
    </td>
    <td width="33%" valign="top">
      <h4>消息中心与私信聊天</h4>
      覆盖<strong>评论 / 提到我的 / 赞 / 通知</strong>四段列表（内嵌 Level 1 引用原评论/原博上下文卡），进段自动清零未读并同步角标；私信支持单聊/群聊、历史游标加载与鉴权原图发送查看。
    </td>
    <td width="33%" valign="top">
      <h4>个人主页、转发链与发微博</h4>
      个人资料与关注/粉丝分页、任意转发原文无限下钻与转发链页；发微博面板支持 2000 字计数、最多 9 图九宫格上传与自动草稿保护。
    </td>
  </tr>
</table>

<br/>

<a id="design"></a>

## ✦ 设计理念与细节打磨 · Design & Craft

### 三层视觉深度体系（杜绝「灰白主底嵌纯白卡」反转）

整套色彩系统在 `Theme.swift` 中以动态语义 Token 统一定义，浅色模式坚持**纯白主画布 → 逐级微沉中性灰**，深色模式坚持**沉静墨底 → 逐级轻抬升**，全应用所有微博阅读与互动页面零割裂：

| 层级 | 语义 Token | 浅色模式 (Light) | 深色模式 (Dark) | 适用场景 |
| :--- | :--- | :---: | :---: | :--- |
| **Level 0** | `Color.wl.canvas` | `#FFFFFF` | `#0C0C0E` | 首页、详情、个人主页、搜索、转发链、消息中心主画布与顶栏 |
| **Level 1** | `cardSurface` / `cardBorder` | `#F7F7F9` / `#E8E8EC` | `#161619` / `#2B2B30` | 引用转发微博卡、消息中心引用原博/原评上下文卡 |
| **Level 2** | `nestedSurface` / `nestedBorder` | `#EFEFF3` / `#E2E2E8` | `#202025` / `#32323A` | 详情楼中楼回复块、引用卡内已删占位 / 兜底卡 / 媒体占位 |
| **分隔带** | `Color.wl.dividerBand` | `#F4F4F6` | `#141417` | 详情正文与评论区、主页头区与微博流的轻过渡带 |
| **分组底** | `Color.wl.bg` | `#F5F5F7` | `#0C0C0E` | 仅用于 iOS 系统分组表单（「我的」、设置、频道管理） |

### 高频手势与工程细节

<table width="100%">
  <tr>
    <td width="50%" valign="top">
      <ul>
        <li><strong>大图自然下滑退出</strong>：自研 <code>ViewerDismissGestureRecognizer</code> 状态机，9pt 方向锁定，竖拖跟手关闭、横滑翻页与双指缩放互不干扰。</li>
        <li><strong>底栏单击回顶 / 双击刷新</strong>：窗口级被动观察器 <code>TabTapSpy</code> 适配原生 SwiftUI <code>TabView</code>，单击返回顶/根页，400ms 双击平滑回顶并刷新当前频道。</li>
        <li><strong>全栈左缘右滑返回</strong>：<code>EdgeSwipeBack</code> 恢复隐藏系统导航栏与自定义顶栏页面的原生交互式侧滑返回手感。</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <ul>
        <li><strong>内置 375 枚官方表情</strong>：打包 <code>weilan-emotions-bundled.json</code> 离线秒渲染，后台静默刷新 <code>/api/emotions</code>，未知表情优雅回退文本。</li>
        <li><strong>字形级富文本路由</strong>：UIKit 底座 <code>WLRichText</code> 精确区分点击字形——<code>@用户</code> 进主页、<code>#话题#</code> 进站内搜索、<code>sinaimg</code> 进大图、<code>t.cn</code> 异步展开防 403。</li>
        <li><strong>省流与阅读偏好</strong>：四档 <code>ImageIO</code> 下采样（头像 240px / 缩略 600px / 信息流 1200px / 原图 4096px）、蜂窝自动 <code>mw690 → orj360</code> 降档、Wi-Fi 限定自动播放、三档正文字号即时生效。</li>
      </ul>
    </td>
  </tr>
</table>

<br/>

<a id="architecture"></a>

## ✦ 技术架构与测试覆盖 · Architecture

核心界面、网络层、Cookie 会话与 XSRF 轮换、HTML/富文本解析、三级图片缓存与原生手势全部以 **Swift 6 + SwiftUI / UIKit / WebKit / AVKit / SwiftData** 原生自研（无任何 UI 或网络第三方框架；工程仅通过 Swift Package Manager 引入单个轻量匿名统计依赖 `posthog-ios`，且未配置密钥时默认静默关闭）：

```text
WeiboClient/
├── Views/          # SwiftUI 界面 + UIKit 精调件（StatusCard, StatusDetailView, FeedView,
│                   # WLRichText, WLMediaLayout, ViewerDismissGesture, EdgeSwipeBack, TabTapSpy）
├── Stores/         # @MainActor 状态层（FeedStore, HotFeedStore, ChannelFeedStore, DetailStore,
│                   # HomeChannelStore, EmotionStore, CacheStore(SwiftData), DMStore, NotificationStore…）
├── Networking/     # WeiboApi（m.weibo.cn + weibo.com/ajax + rm.api.weibo.com）, CookieStore,
│                   # SessionStore, WebBridge（WKWebView 桥接自愈）, LinkResolver
├── Models/         # 容错 JSONValue 树、WeiboPost / WeiboComment / WeiboFanBadge / WeiboAttitude,
│                   # HomeChannel, HTMLStripper, WeiboDateParser
├── Media/          # WeiboImageLoader（64MB 内存 + 150MB LRU 磁盘 + 四档下采样）, NetworkCostMonitor
├── Auth/           # LoginView（官方 passport.weibo.cn WKWebView 壳，不经手密码）
├── Debug/          # DebugFixtures（#if DEBUG 限定：全屏零登录离线假数据预览层）
└── Theme.swift     # Level 0 / 1 / 2 动态色彩体系与共享组件（WLVerifiedBadge 等）

WeiboClientTests/   # 110 项单元测试 · 13 个测试套件（Swift Testing + XCTest）
```

<details>
<summary><strong>查看 13 个测试套件详情（110 项全通过）</strong></summary>

<br/>

- **`ModelParsingTests`**（含 `HotFeed & Recommend Data Layer`、`Comments Data Layer`、`Performance & Caching Optimizations`、`Following Feed Refresh Position`、`Detail & Comment Metadata Parsing`）：卡片树与多形态图片解析、缩略升档与省流降档、评论热门/时序分页与游标终态、热搜置顶与万制热度、收藏/IP 属地/粉丝牌/点赞列表解析、刷新保位合并算法。
- **`HomeChannelTests`**：自定义首页频道的增删、排序、持久化与关键词频道构建。
- **`MediaLayoutTests`**：单图、视频、长图、全景图与多图宫格在信息流/详情/转发/评论四场景下的自适应比例计算。
- **`EmotionConversionTests` & `EmotionTableTests`**：375 枚官方表情表装载、行内图替换与未知表情兜底。
- **`LinkRoutingTests` & `WLRichTextTests`**：`@提及`、`#话题#`、`sinaimg` 与短链解析分发及字形命中。
- **`ViewerDismissTests`**：大图下滑退出手势的 9pt 方向仲裁、放大锁止与双指捏合弃权。

</details>

<br/>

<a id="quickstart"></a>

## ✦ 快速构建与体验 · Quick Start

### 环境要求

- **Xcode**（支持 **iOS 26.0 SDK** 与 **Swift 6.0**）
- **macOS** + iOS 26.0+ Simulator 或真机

### 1. 克隆并打开工程

```bash
git clone https://github.com/ericgidseg/WeiLan.git
cd WeiLan
open WeiboClient.xcodeproj
```

### 2. 零登录离线预览模式（推荐，无需微博账号）

微澜内置了完整的 `DEBUG` 离线假数据层（`DebugFixtures`，Release 构建自动剔除），无需登录真实微博账号即可在模拟器中体验完整信息流、详情评论、消息、热搜与自定义频道。

**方式 A · Xcode 运行配置**

打开 **Product → Scheme → Edit Scheme… → Run → Arguments → Environment Variables**，添加：

| 环境变量 | 值 | 说明 |
| :--- | :--- | :--- |
| `WEILAN_FIXTURES` | `1` | 开启零登录全量假数据预览模式（自动进入已登录主界面） |
| `WEILAN_SCREEN` | `<页面键>`（可选） | 启动后直接推入指定页面：`detail` · `messages` · `dm` · `chat` · `profile` · `relation` · `repost` · `search` · `hot` · `compose` · `customizeTabs` · `mine` · `refreshPosition` · `video` |
| `WEILAN_NOAUTOSEARCH` | `1`（可选） | 配合 `WEILAN_SCREEN=search` 使用，停留在搜索历史与热搜入口态 |

**方式 B · 终端启动已安装的模拟器应用**

```bash
# 零登录打开首页信息流
SIMCTL_CHILD_WEILAN_FIXTURES=1 xcrun simctl launch booted com.yahaha.weiboclient-k3q9

# 零登录直达微博详情与评论页
SIMCTL_CHILD_WEILAN_FIXTURES=1 SIMCTL_CHILD_WEILAN_SCREEN=detail \
  xcrun simctl launch booted com.yahaha.weiboclient-k3q9
```

### 3. 真实微博账号登录

不设置 `WEILAN_FIXTURES` 直接运行应用，点击「**登录微博**」在内置 `WKWebView` 的微博官方登录页（`passport.weibo.cn`）完成登录即可开始使用。微澜不触碰、不存储用户密码，仅在本地管理会话 Cookie。

### 4. 运行单元测试

```bash
# 先查看本机可用模拟器名称：xcrun simctl list devices available
xcodebuild test \
  -project WeiboClient.xcodeproj \
  -scheme WeiboClient \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

*(如使用更新版本模拟器，请将 `iPhone 16 Pro` 替换为本机 `xcrun simctl list devices available` 列出的 iPhone 型号。)*

<br/>

<a id="disclaimer"></a>

## ✦ 免责声明与隐私说明 · Disclaimer

- **非官方客户端**：本项目为个人学习、SwiftUI / Liquid Glass 界面探索与客户端架构实践作品，与新浪微博官方无任何隶属、授权或商业合作关系。
- **隐私与账号安全**：所有登录流程均在微博官方网页内完成，应用本身不收集、不接触也不保存账号密码。
- **合理使用**：请遵守微博平台服务条款，控制合理的访问频率，仅限个人学习与交流用途。

<br/>

<a id="license"></a>

## ✦ 开源许可与使用条款 · License

本项目采用 **源码可见与个人学习许可协议（保留所有权利 / All Rights Reserved）**，完整条款请查阅 [LICENSE](./LICENSE)：

- ✅ **允许**：阅读与研究源代码、架构设计与文档；在个人设备上本地克隆并自行编译运行，用于非商业学习与体验；出于个人学习或向本仓库提交 Issue / Pull Request 之目的在 GitHub Fork。
- ❌ **禁止再分发**：禁止向任何第三方转发、镜像或分发源代码、修改版源码或编译产物（`.ipa` / `.app` / 安装包）。
- ❌ **禁止上架与公开分发**：禁止打包、换皮或提交至 Apple App Store、公开 TestFlight、企业签名平台或任何第三方应用商店。
- ❌ **禁止商用与倒卖**：禁止出售、倒卖、付费代签、变现或将本项目代码与视觉资源（含 `docs/showcase/*` 与应用图标）用于任何商业产品或服务。
- ❌ **禁止移除版权声明**：请保留原有版权声明与 [LICENSE](./LICENSE) 文件；超出上述范围的用途请先通过 GitHub Issues 联系作者取得书面授权。

---

<div align="center">
  <sub><strong>微澜 · Weilan</strong> — 微波之间，静观世界 · Copyright © 2026 ericgidseg. All rights reserved.</sub>
</div>
