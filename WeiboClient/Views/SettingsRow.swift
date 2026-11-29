import SwiftUI

// MARK: - 设置行件（spec §11 行规格：图标 20pt t2 左侧、标题 16 t1、副行 13 t3、行高 48+）

/// 图标 + 标题/副行纵排。开关行套进 `Toggle` 的 label、点按行套进
/// `Button` 的 label 用——开关/点按的系统无障碍（「开关，已打开/已关闭」，
/// copy.md §10 无障碍补充）由原声控件保留，不另外拼。
struct WLSettingsRowLabel: View {
    let icon: String
    let title: String
    /// nil = 不出副行（如「自动播放视频」总开关关掉时副行隐藏，spec §11）
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(Color.wl.t2)
                .frame(width: 24, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16))
                    .foregroundStyle(Color.wl.t1)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.wl.t3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 行高 48+（spec §11）：无副行 ≈48，有副行自然更高
        .padding(.vertical, 8)
    }
}

// MARK: - 数据组用量统计（spec §11：副行内「共占 xx MB」）

enum WLCacheUsage {
    /// 微博缓存字节数：CacheStore 用 SwiftData 默认配置落盘
    /// （Library/Application Support/default.store 三件套，CachedPost 是
    /// 全 app 唯一模型，整库都是微博缓存）。读不出/还没有库 → nil（显「—」）。
    nonisolated static func weiboStoreBytes() -> Int? {
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let files = try? fm.contentsOfDirectory(
                  at: support, includingPropertiesForKeys: [.fileSizeKey]
              )
        else { return nil }
        let storeFiles = files.filter { $0.lastPathComponent.hasPrefix("default.store") }
        guard !storeFiles.isEmpty else { return nil }
        return storeFiles.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// 「xx MB」的数字部分：0 字节显「0」，其余一位小数；nil（算不出）显「—」。
    nonisolated static func mbText(_ bytes: Int?) -> String {
        guard let bytes else { return "—" }
        if bytes <= 0 { return "0" }
        return String(format: "%.1f", Double(bytes) / 1_048_576)
    }

    nonisolated static func mbText(_ bytes: Int) -> String {
        mbText(Optional(bytes))
    }
}
