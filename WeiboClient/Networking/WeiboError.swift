import Foundation

/// Failures the data layer surfaces. UI maps these to copy.md states
/// (`needsLogin` →「登录过期了」, `shape` →「微博那头改了格式」).
enum WeiboError: LocalizedError, Sendable, Equatable {
    /// HTTP 432, `ok=-100`, or a redirect onto passport/visitor pages.
    case needsLogin
    /// `ok` non-1 with an errno — message is Weibo's `msg`/`error` field.
    /// `errno == 100006` = st expired (callers refresh `st` and retry once).
    case api(errno: Int, message: String)
    /// Non-2xx/3xx HTTP status that isn't needsLogin.
    case http(status: Int)
    /// Decoding produced no usable payload (response shape drifted).
    case shape(String)
    /// Underlying transport error.
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .needsLogin: return "需要登录"
        case .api(let errno, let message): return "errno=\(errno) \(message)"
        case .http(let status): return "HTTP \(status)"
        case .shape(let detail): return "无法解析响应: \(detail)"
        case .transport(let detail): return detail
        }
    }

    var isSTExpired: Bool {
        if case .api(let errno, _) = self { return errno == 100006 }
        return false
    }
}
