import CryptoKit
import Foundation
import UIKit

/// 会话诊断：登录态盲修三轮了，真机没有 log 可看——这里把
/// 登录/票据/拒绝/取消/状态翻转按时间序记成一条事件链，
/// 设置里「复制诊断信息」一键贴出来。安全纪律：
/// - 永不记 Cookie/票据的**值**，只记「名@域」；
/// - 请求/响应原文里 ≥32 位的字母数字串（token 形状）打码；
/// - 响应体只留头 600 字符——够看 HTML 登录墙/JSON 拒因，不够泄数据。
///
/// 线程纪律：所有写入点（网络层 actor、MainActor、后台线程）都把数据
/// 拍平成字符串再进来，本类只持锁、不触任何 actor——report() 因此
/// 可以同步组装；只有头部两行登录态需要 MainActor，由 report() 的
/// async 外层跳一次拿。
final class SessionDiagnostics: @unchecked Sendable {

    static let shared = SessionDiagnostics()

    /// 构建指纹：每次出包同步成版本号 + 标识。
    /// 屏上/报告里第一行就是它——装的到底是哪份包一贴便知。
    static let buildStamp = "v1.7.1+feedfix"

    struct Event {
        let at: Date
        let tag: String
        let detail: String
    }

    private let lock = NSLock()
    private var events: [Event] = []
    /// 第一个真被拒（3xx/432/ok=-100）请求的原文记录，只留第一份——
    /// 第一次拒绝最值钱，后面的都是它的余波。
    private var firstRejection: String?
    private let startedAt = Date()
    private static let maxEvents = 160

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private init() {}

    // MARK: - 记录（任何线程可调，参数必须已拍平）

    /// 通用事件。`tag` 短词：launch/login/mirror/state/reject/cancel/transport/unread/…
    func log(_ tag: String, _ detail: String) {
        let event = Event(at: Date(), tag: tag, detail: redact(detail))
        lock.withLock {
            events.append(event)
            if events.count > Self.maxEvents {
                events.removeFirst(events.count - Self.maxEvents)
            }
        }
    }

    /// 记录第一个真被拒请求的原文（仅此一份，覆盖免谈）。
    func recordFirstRejection(_ verbatim: String) {
        lock.withLock {
            if firstRejection == nil {
                firstRejection = redact(verbatim)
            }
        }
    }

    /// 登录成功后清空「第一个被拒」快照——下一次被拒（若还有）才是
    /// 登录后的真病灶，登录前匿名期的噪声不该占位。
    func resetFirstRejection() {
        lock.withLock { firstRejection = nil }
    }

    // MARK: - 票据名单工具（nonisolated，LoginProbe/报告共用）

    /// 一批 cookie 的会话票名单（「名@域」，不记值）。只认票据名。
    nonisolated static func ticketNames(in cookies: [HTTPCookie]) -> String {
        let names = cookies
            .filter { !$0.wb_expired }
            .sorted { "\($0.name)@\($0.domain)" < "\($1.name)@\($1.domain)" }
            .map { "\($0.name)@\($0.domain)" }
        return names.isEmpty ? "∅" : names.joined(separator: " ")
    }

    /// 值指纹：绝不落值，只记 SHA256 前 8 位十六进制——同一张票跨域
    /// 出现（镜像克隆）还是各自独立签发（SSO 铸票），一对比就现形。
    nonisolated static func fingerprint(of value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// 票据名单带值指纹：「名@域#fp」，镜像与原生立刻可辨。
    nonisolated static func ticketFingerprints(in cookies: [HTTPCookie]) -> String {
        let names = cookies
            .filter { !$0.wb_expired }
            .sorted { "\($0.name)@\($0.domain)" < "\($1.name)@\($1.domain)" }
            .map { "\($0.name)@\($0.domain)#\(fingerprint(of: $0.value))" }
        return names.isEmpty ? "∅" : names.joined(separator: " ")
    }

    /// 一票通吃版：不管是不是票据名，只列「名@域」（登录收割快照用）。
    nonisolated static func allNames(in cookies: [HTTPCookie]) -> String {
        let names = cookies
            .sorted { "\($0.name)@\($0.domain)" < "\($1.name)@\($1.domain)" }
            .map { "\($0.name)@\($0.domain)" }
        return names.isEmpty ? "∅" : names.joined(separator: " ")
    }

    // MARK: - 报告

    /// 复制诊断信息的完整文本，不含任何票据值。
    /// async 仅为头部两行登录态/系统信息跳一次 MainActor，事件链本体同步装配。
    func report() async -> String {
        let jar = SessionStore.shared.cookieStore
        let sessionLines: [String] = await MainActor.run {
            let s = SessionStore.shared
            let stateDesc: String
            switch s.state {
            case .loggedOut: stateDesc = "loggedOut"
            case .loggedIn: stateDesc = "loggedIn"
            case .needsLogin: stateDesc = "needsLogin"
            }
            var out = [
                "系统 iOS \(UIDevice.current.systemVersion) · \(Self.deviceModel())",
                "登录态 \(stateDesc) · uid=\(s.uid ?? "∅")",
            ]
            if let note = s.lastRejection {
                out.append("lastRejection: \(redact(note))")
            }
            return out
        }

        var lines: [String] = []
        lines.append("微澜诊断 \(Self.buildStamp)")
        lines.append(contentsOf: sessionLines)
        lines.append("启动于 \(Self.stampFormatter.string(from: startedAt)) · 上报于 \(Self.stampFormatter.string(from: Date()))")
        lines.append("罐内会话票 [\(jar.sessionCookieDomains.isEmpty ? "∅" : jar.sessionCookieDomains)]")
        lines.append("SUB 在罐: \(jar.isLoggedIn ? "是" : "否")")

        lock.withLock {
            if let first = firstRejection {
                lines.append("")
                lines.append("── 第一个被拒请求原文 ──")
                lines.append(first)
            }
            if !events.isEmpty {
                lines.append("")
                lines.append("── 事件链 ──")
                for event in events {
                    lines.append("\(Self.stampFormatter.string(from: event.at)) [\(event.tag)] \(event.detail)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 打码

    /// ≥32 位且含字母的 [A-Za-z0-9_-] 串是 token 形状（SUB/ALF/st/XSRF
    /// 都长这样），打码成 «tok:N»；纯数字串和短串保留——uid、时间戳、
    /// errno 都要能读。
    private func redact(_ text: String) -> String {
        var out = ""
        var run = ""
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" {
                run.append(ch)
            } else {
                out.append(masked(run) + String(ch))
                run = ""
            }
        }
        out.append(masked(run))
        return out
    }

    private func masked(_ run: String) -> String {
        if run.count >= 32, run.contains(where: \.isLetter) {
            return "«tok:\(run.count)»"
        }
        return run
    }

    private static func deviceModel() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let mirror = Mirror(reflecting: sysinfo.machine)
        return mirror.children.reduce(into: "") { acc, child in
            guard let c = child.value as? Int8, c != 0 else { return }
            acc.append(Character(UnicodeScalar(UInt8(c))))
        }
    }
}

private extension HTTPCookie {
    /// Session cookies (no expiry) count as live.
    var wb_expired: Bool {
        expiresDate.map { $0 <= Date() } ?? false
    }
}
