import Foundation

/// A type-erased JSON tree.
///
/// m.weibo.cn returns loosely-shaped envelopes (`cards`, `card_group`,
/// `page_info`, sometimes top-level arrays) so the model layer walks a
/// `JSONValue` tree defensively instead of trusting rigid `Codable` shapes.
enum JSONValue: Sendable, Equatable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.stringValue = "\(intValue)"; self.intValue = intValue }
}

extension JSONValue: Decodable {
    init(from decoder: any Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: DynamicCodingKey.self) {
            var object: [String: JSONValue] = [:]
            object.reserveCapacity(keyed.allKeys.count)
            for key in keyed.allKeys {
                object[key.stringValue] = try keyed.decode(JSONValue.self, forKey: key)
            }
            self = .object(object)
            return
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            var array: [JSONValue] = []
            while !unkeyed.isAtEnd {
                array.append(try unkeyed.decode(JSONValue.self))
            }
            self = .array(array)
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { self = .null; return }
        if let b = try? single.decode(Bool.self) { self = .bool(b); return }
        if let i = try? single.decode(Int.self) { self = .int(i); return }
        if let d = try? single.decode(Double.self) { self = .double(d); return }
        if let s = try? single.decode(String.self) { self = .string(s); return }
        throw DecodingError.dataCorruptedError(
            in: single, debugDescription: "Unsupported JSON value")
    }
}

// MARK: - Encoding

extension JSONValue {
    /// Fast zero-throw decoder backed by `JSONSerialization` (avoids thousands of
    /// speculative `DecodingError` throws per feed page from `Codable` backtracking).
    static func decode(from data: Data) throws -> JSONValue {
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return fromFoundation(obj)
    }

    private static func fromFoundation(_ raw: Any) -> JSONValue {
        switch raw {
        case let dict as [String: Any]:
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = fromFoundation(v)
            }
            return .object(out)
        case let array as [Any]:
            return .array(array.map(fromFoundation))
        case let str as String:
            return .string(str)
        case let num as NSNumber:
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let objCType = num.objCType.pointee
            if objCType == Int8(UnicodeScalar("d").value) || objCType == Int8(UnicodeScalar("f").value) {
                let d = num.doubleValue
                return .double(d)
            }
            return .int(num.intValue)
        case is NSNull:
            return .null
        default:
            return .null
        }
    }

    /// Re-serialize a decoded tree (used by CacheStore to persist raw
    /// `mblog` objects). Returns nil when the payload can't round-trip
    /// (shouldn't happen — the tree came from JSONSerialization-legal input).
    var jsonString: String? {
        let foundation = toFoundation()
        guard JSONSerialization.isValidJSONObject(foundation),
              let data = try? JSONSerialization.data(withJSONObject: foundation) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// 诊断用压缩预览：重序列化后截到 limit 字符。值里的长 token 由
    /// SessionDiagnostics 的 redact 兜，这里只管长度。
    func rawPreview(_ limit: Int) -> String {
        guard let s = jsonString else { return "<unserializable>" }
        return s.count <= limit ? s : String(s.prefix(limit)) + "…"
    }

    private func toFoundation() -> Any {
        switch self {
        case .object(let object):
            var out: [String: Any] = [:]
            out.reserveCapacity(object.count)
            for (key, value) in object { out[key] = value.toFoundation() }
            return out
        case .array(let array):
            return array.map { $0.toFoundation() }
        case .string(let s): return s
        case .int(let i): return i
        case .double(let d): return d
        case .bool(let b): return b
        case .null: return NSNull()
        }
    }
}

// MARK: - Accessors

extension JSONValue {
    var object: [String: JSONValue]? {
        if case .object(let object) = self { return object }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let array) = self { return array }
        return nil
    }

    subscript(key: String) -> JSONValue? {
        object?[key]
    }

    subscript(index: Int) -> JSONValue? {
        guard let array, array.indices.contains(index) else { return nil }
        return array[index]
    }

    /// String coercion tolerant of the API's int-or-string ids.
    var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return d.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(d)) : String(d)
        case .bool(let b): return b ? "true" : "false"
        case .object, .array, .null: return nil
        }
    }

    /// Int coercion tolerant of stringified numbers and abbreviated counts
    /// like "1.2万" / "3亿" (seen in `followers_count` and like counts).
    var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(d)
        case .bool(let b): return b ? 1 : 0
        case .string(let s): return JSONValue.parseCount(s)
        case .object, .array, .null: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .string(let s):
            switch s.lowercased() {
            case "1", "true": return true
            case "0", "false": return false
            default: return nil
            }
        case .double, .object, .array, .null: return nil
        }
    }

    private static func parseCount(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if let i = Int(text) { return i }
        if text.hasSuffix("万"), let d = Double(text.dropLast()) { return Int(d * 10_000) }
        if text.hasSuffix("亿"), let d = Double(text.dropLast()) { return Int(d * 100_000_000) }
        return Double(text).map(Int.init)
    }
}

// MARK: - Tree walkers

extension JSONValue {
    /// Depth-first collection of every `mblog` object under this value, in
    /// document order. Cards may carry `mblog` directly or nest items inside
    /// `card_group`; `/feed/friends` returns a `statuses` array whose items
    /// are post objects directly (no `mblog` wrapper). Collected post objects
    /// are not recursed into, so a `retweeted_status` never becomes its own
    /// top-level post.
    func collectMblogs(into output: inout [JSONValue]) {
        switch self {
        case .object(let dict):
            if let statuses = dict["statuses"]?.array {
                for item in statuses {
                    if let wrapped = item["mblog"], wrapped.object != nil {
                        output.append(wrapped)
                    } else if item.object != nil {
                        output.append(item)
                    }
                }
            }
            for (key, value) in dict where key != "statuses" {
                if key == "mblog", value.object != nil {
                    output.append(value)
                } else {
                    value.collectMblogs(into: &output)
                }
            }
        case .array(let array):
            for value in array {
                value.collectMblogs(into: &output)
            }
        default:
            break
        }
    }

    var mblogObjects: [JSONValue] {
        var output: [JSONValue] = []
        collectMblogs(into: &output)
        return output
    }

    /// Depth-first: first string value found for any of `keys` (document
    /// order). 用于形状漂移的宽容打捞（uid 之类到处挪窝的字段）。
    func firstString(forKeys keys: [String]) -> String? {
        switch self {
        case .object(let dict):
            for (key, value) in dict where keys.contains(key) {
                if let s = value.stringValue, !s.isEmpty { return s }
            }
            for (key, value) in dict where !keys.contains(key) {
                if let found = value.firstString(forKeys: keys) { return found }
            }
            return nil
        case .array(let array):
            for value in array {
                if let found = value.firstString(forKeys: keys) { return found }
            }
            return nil
        default:
            return nil
        }
    }

    /// First `next_cursor` found depth-first (top level preferred, string form
    /// preferred to preserve 64-bit IDs). `0` and `"0"` mean "no more pages"
    /// and yield nil.
    func firstNextCursor() -> String? {
        switch self {
        case .object(let dict):
            if let cursor = dict["next_cursor_str"] ?? dict["next_cursor"],
               let s = cursor.stringValue,
               !s.isEmpty, s != "0" {
                return s
            }
            for value in dict.values {
                if let found = value.firstNextCursor() { return found }
            }
            return nil
        case .array(let array):
            for value in array {
                if let found = value.firstNextCursor() { return found }
            }
            return nil
        default:
            return nil
        }
    }
}
