import Foundation

/// Parses `created_at` strings without any `DateFormatter` state:
/// "Tue Oct 15 15:02:18 +0800 2024" (posts), plus tolerant fallbacks for
/// comment timestamps like "10-15 15:02" or "昨天 15:02".
enum WeiboDateParser {

    private static let gregorian = Calendar(identifier: .gregorian)
    private static let cstZone = TimeZone(secondsFromGMT: 8 * 3600)

    private static let months: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]

    static func parse(_ raw: String) -> Date? {
        let tokens = raw.split(separator: " ")
        return parseFull(tokens)
            ?? parseMonthDay(tokens)
            ?? parseISOish(tokens)
    }

    /// "Tue Oct 15 15:02:18 +0800 2024" — weekday token ignored.
    private static func parseFull(_ tokens: [Substring]) -> Date? {
        guard tokens.count >= 6,
              let month = months[tokens[1].prefix(3).lowercased()],
              let day = Int(tokens[2]),
              let (h, m, s) = parseHMS(tokens[3]) else { return nil }

        var year: Int?
        var tzSeconds = 8 * 3600 // m.weibo.cn is CST(+8); keep that default
        for token in tokens.dropFirst(4) {
            if token.hasPrefix("+") || token.hasPrefix("-"),
               let tz = parseZone(token) {
                tzSeconds = tz
            } else if let y = Int(token), y > 1900 {
                year = y
            }
        }
        guard let year else { return nil }

        var comps = DateComponents()
        comps.calendar = gregorian
        comps.timeZone = tzSeconds == 8 * 3600 ? cstZone : TimeZone(secondsFromGMT: tzSeconds)
        comps.year = year; comps.month = month; comps.day = day
        comps.hour = h; comps.minute = m; comps.second = s
        return comps.date
    }

    /// "10-15 15:02" / "10月15日 15:02" — no year, assume the current one.
    private static func parseMonthDay(_ tokens: [Substring]) -> Date? {
        guard tokens.count >= 2 else { return nil }

        var month: Int?
        var day: Int?
        let first = tokens[0]
        if first.hasSuffix("日"), first.contains("月") {
            let cleaned = first.replacingOccurrences(of: "月", with: "-")
                .replacingOccurrences(of: "日", with: "")
            let parts = cleaned.split(separator: "-")
            if parts.count == 2 {
                month = Int(parts[0]); day = Int(parts[1])
            }
        } else {
            let parts = first.split(separator: "-")
            if parts.count == 2 {
                month = Int(parts[0]); day = Int(parts[1])
            }
        }
        guard let month, let day, let (h, m, s) = parseHMS(tokens[1]) else { return nil }

        var comps = DateComponents()
        comps.calendar = gregorian
        comps.timeZone = cstZone
        comps.year = Calendar.current.component(.year, from: Date())
        comps.month = month; comps.day = day
        comps.hour = h; comps.minute = m; comps.second = s
        return comps.date
    }

    /// "2024-10-15 15:02:18" style.
    private static func parseISOish(_ tokens: [Substring]) -> Date? {
        guard tokens.count >= 2 else { return nil }
        let ymd = tokens[0].split(separator: "-")
        guard ymd.count == 3, let y = Int(ymd[0]), y > 1900,
              let mo = Int(ymd[1]), let d = Int(ymd[2]),
              let (h, m, s) = parseHMS(tokens[1]) else { return nil }
        var comps = DateComponents()
        comps.calendar = gregorian
        comps.timeZone = cstZone
        comps.year = y; comps.month = mo; comps.day = d
        comps.hour = h; comps.minute = m; comps.second = s
        return comps.date
    }

    private static func parseHMS(_ token: Substring) -> (Int, Int, Int)? {
        let parts = token.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        let s = parts.count > 2 ? (Int(parts[2]) ?? 0) : 0
        return (h, m, s)
    }

    /// "+0800" → 28800 seconds. "-0000" handled too.
    private static func parseZone(_ token: Substring) -> Int? {
        guard token.count == 5, let first = token.first else { return nil }
        let sign = first == "-" ? -1 : 1
        guard let v = Int(token.dropFirst()) else { return nil }
        return sign * ((v / 100) * 3600 + (v % 100) * 60)
    }
}
