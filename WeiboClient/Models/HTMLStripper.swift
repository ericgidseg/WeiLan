import Foundation

/// m.weibo.cn post bodies are HTML fragments: `<a href=…>text</a>`,
/// `<br />`, `<img alt="[doge]" …>` emoji, plus entities like `&amp;`.
/// This scanner produces displayable plain text — link text and emoji alt
/// text are preserved, tags vanish, `<br>` becomes a newline.
enum HTMLStripper {

    static func strip(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        // Fast path: plain text without tags or entities needs zero scanning/allocations.
        guard html.contains("<") || html.contains("&") else { return html }

        var out = String()
        out.reserveCapacity(html.count)

        var index = html.startIndex
        while index < html.endIndex {
            let ch = html[index]
            if ch == "<", let tagEnd = html[index...].firstIndex(of: ">") {
                let rawTag = html[html.index(after: index)..<tagEnd]
                let trimmed = rawTag.drop(while: { $0 == "/" || $0 == " " })
                let tagName = trimmed.prefix(while: { $0.isLetter })
                if tagName.count == 2, tagName.caseInsensitiveCompare("br") == .orderedSame {
                    out.append("\n")
                } else if tagName.count == 3,
                          tagName.caseInsensitiveCompare("img") == .orderedSame,
                          !rawTag.hasPrefix("/"),
                          let alt = extractAlt(from: rawTag) {
                    out.append(alt)
                }
                index = html.index(after: tagEnd)
            } else if ch == "&" {
                if let (decoded, next) = decodeEntity(in: html, from: index) {
                    out.append(decoded)
                    index = next
                } else {
                    out.append("&")
                    index = html.index(after: index)
                }
            } else {
                var end = html.index(after: index)
                while end < html.endIndex, html[end] != "<", html[end] != "&" {
                    end = html.index(after: end)
                }
                out.append(contentsOf: html[index..<end])
                index = end
            }
        }
        return out
    }

    // MARK: - Internals

    /// alt="…" / alt='…' from an `<img>` tag body.
    private static func extractAlt(from tagBody: Substring) -> String? {
        for marker in ["alt=\"", "alt='", "ALT=\"", "ALT='"] {
            if let start = tagBody.range(of: marker) {
                let quote = marker.last!
                let rest = tagBody[start.upperBound...]
                if let end = rest.firstIndex(of: quote) {
                    return String(rest[..<end])
                }
            }
        }
        return nil
    }

    /// Decodes `&name;`, `&#123;`, `&#x1F600;` starting at `amp` (which must
    /// point at `&`). Returns nil when it isn't a valid entity — the `&` is
    /// then emitted literally.
    private static func decodeEntity(
        in s: String, from amp: String.Index
    ) -> (String, String.Index)? {
        var cursor = s.index(after: amp)
        var code = ""
        while cursor < s.endIndex, code.count <= 10 {
            let ch = s[cursor]
            if ch == ";" {
                guard !code.isEmpty, let decoded = lookup(code) else { return nil }
                return (decoded, s.index(after: cursor))
            }
            guard ch.isLetter || ch.isNumber || ch == "#" else { return nil }
            code.append(ch)
            cursor = s.index(after: cursor)
        }
        return nil
    }

    private static func lookup(_ code: String) -> String? {
        if code.hasPrefix("#x") || code.hasPrefix("#X"),
           let v = UInt32(code.dropFirst(2), radix: 16) {
            return UnicodeScalar(v).map { String(Character($0)) }
        }
        if code.hasPrefix("#"), let v = UInt32(code.dropFirst()) {
            return UnicodeScalar(v).map { String(Character($0)) }
        }
        return entities[code.lowercased()]
    }

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "hellip": "…", "mdash": "—", "ndash": "–",
        "middot": "·", "laquo": "«", "raquo": "»", "ldquo": "“",
        "rdquo": "”", "lsquo": "‘", "rsquo": "’", "times": "×",
        "divide": "÷", "copy": "©", "reg": "®", "trade": "™",
        "hearts": "♥", "spades": "♠", "clubs": "♣", "diams": "♦",
    ]
}
