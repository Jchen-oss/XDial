import Foundation
import Network

enum UnderlayCountryLookup {
    /// Where a region code came from, for diagnostics.
    struct Evidence: Equatable, Sendable {
        var code: String?
        var failure: String?
        /// `apple-gcc` or `cloudflare-trace`; nil when neither answered.
        var endpoint: String?
        /// "service:outcome" for each attempt that failed before the answer.
        var attempts: [String] = []
        var ms: Int = 0
    }

    enum Service: String, Sendable {
        case apple = "apple-gcc"
        case cloudflare = "cloudflare-trace"
    }

    static let defaultTimeout: TimeInterval = 8.0
    static let defaultStagger: TimeInterval = 1.5

    static func lookup() async -> (code: String?, failure: String?) {
        let evidence = await lookupWithEvidence()
        return (code: evidence.code, failure: evidence.failure)
    }

    /// Apple's region service first, then Cloudflare's trace after a short stagger
    /// (or immediately if Apple fails early), both bound to the physical interface.
    /// Each gets the remaining overall budget so high-latency links are not cut off
    /// prematurely. A failure never yields a region.
    static func lookupWithEvidence() async -> Evidence {
        await lookupWithEvidence(timeout: defaultTimeout, stagger: defaultStagger) { service, remaining in
            switch service {
            case .apple:
                return await DirectHTTPSProbe(host: "gspe1-ssl.ls.apple.com", path: "/pep/gcc")
                    .run(timeout: remaining)
            case .cloudflare:
                return await DirectHTTPSProbe(host: "www.cloudflare.com", path: "/cdn-cgi/trace")
                    .run(timeout: remaining)
            }
        }
    }

    static func lookupWithEvidence(
        timeout: TimeInterval,
        stagger: TimeInterval,
        fetch: @escaping @Sendable (Service, TimeInterval) async -> String?
    ) async -> Evidence {
        let started = Date()
        let boundedTimeout = max(0.1, timeout)
        let deadline = started.addingTimeInterval(boundedTimeout)
        func elapsed() -> Int { Int((Date().timeIntervalSince(started) * 1000).rounded()) }
        func remaining() -> TimeInterval { max(0.05, deadline.timeIntervalSinceNow) }

        enum Event: Sendable {
            case reply(Service, String?)
            case staggerFired
            case staggerCancelled
        }

        return await withTaskGroup(of: Event.self) { group in
            let initialBudget = remaining()
            group.addTask {
                .reply(.apple, await fetch(.apple, initialBudget))
            }
            let effectiveStagger = min(max(0, stagger), boundedTimeout / 3)
            var cloudflareStarted = false
            var staggerPending = true
            group.addTask {
                if effectiveStagger > 0 {
                    do {
                        try await Task.sleep(for: .seconds(effectiveStagger))
                    } catch {
                        return .staggerCancelled
                    }
                }
                return .staggerFired
            }

            func startCloudflareIfNeeded() {
                guard !cloudflareStarted, !Task.isCancelled else { return }
                cloudflareStarted = true
                let budget = remaining()
                group.addTask {
                    .reply(.cloudflare, await fetch(.cloudflare, budget))
                }
            }

            var appleReply: String?
            var appleDone = false
            var cloudflareReply: String?
            var cloudflareDone = false
            var attempts: [String] = []

            while let event = await group.next() {
                switch event {
                case .staggerCancelled:
                    staggerPending = false
                case .staggerFired:
                    staggerPending = false
                    if !appleDone {
                        startCloudflareIfNeeded()
                    }
                case .reply(.apple, let reply):
                    appleDone = true
                    appleReply = reply
                    if let code = reply.flatMap(countryCode(inAppleReply:)) {
                        group.cancelAll()
                        return Evidence(
                            code: code, endpoint: Service.apple.rawValue,
                            attempts: attempts, ms: elapsed()
                        )
                    }
                    attempts.append(reply == nil ? "apple-gcc:no-reply" : "apple-gcc:invalid")
                    startCloudflareIfNeeded()
                case .reply(.cloudflare, let reply):
                    cloudflareDone = true
                    cloudflareReply = reply
                    if let code = reply.flatMap(countryCode(inCloudflareTrace:)) {
                        group.cancelAll()
                        return Evidence(
                            code: code, endpoint: Service.cloudflare.rawValue,
                            attempts: attempts, ms: elapsed()
                        )
                    }
                    attempts.append(reply == nil ? "cloudflare-trace:no-reply" : "cloudflare-trace:invalid")
                }
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if appleDone && cloudflareDone {
                    if staggerPending { group.cancelAll() }
                    break
                }
            }

            return Evidence(
                failure: localFailure(apple: appleReply, cloudflare: cloudflareReply),
                attempts: attempts,
                ms: elapsed()
            )
        }
    }

    /// 例如「Apple 无回应；Cloudflare 回复无效」。只说结果类别，不带回复内容。
    static func localFailure(apple: String?, cloudflare: String?) -> String {
        func describe(_ reply: String?) -> String { reply == nil ? "无回应" : "回复无效" }
        return "Apple \(describe(apple))；Cloudflare \(describe(cloudflare))"
    }

    /// 苹果的回复正文就是两位地区代码。
    static func countryCode(inAppleReply text: String) -> String? {
        guard text.hasPrefix("HTTP/1.1 200") || text.hasPrefix("HTTP/1.0 200"),
              let bodyStart = text.range(of: "\r\n\r\n") else { return nil }
        return text[bodyStart.upperBound...]
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isUppercase } }
    }

    /// Cloudflare 的回复里有一行 loc=XX。
    static func countryCode(inCloudflareTrace text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("loc=") {
            let code = line.dropFirst(4).trimmingCharacters(in: .whitespaces).uppercased()
            // XX、T1 是 Cloudflare 表示「不知道」的占位值。
            if code.count == 2, code != "XX", code != "T1", code.allSatisfy(\.isLetter) { return code }
        }
        return nil
    }

}

/// 一次最简单的 HTTPS GET，连接禁止走虚拟网卡（VPN 隧道），只能从 Wi-Fi 或蜂窝网络直接出去。
private final class DirectHTTPSProbe: @unchecked Sendable {
    // 所有可变状态都只在 queue 上读写。
    private let queue = DispatchQueue(label: "xdial.direct-https-probe")
    private let connection: NWConnection
    private let request: Data
    private var buffer = Data()
    private var continuation: CheckedContinuation<String?, Never>?
    private var cancelled = false

    init(host: String, path: String) {
        let parameters = NWParameters.tls
        #if os(iOS)
        parameters.prohibitedInterfaceTypes = [.other, .loopback]
        #endif
        connection = NWConnection(host: NWEndpoint.Host(host), port: 443, using: parameters)
        request = Data(
            "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nUser-Agent: XDial\r\nAccept: */*\r\nConnection: close\r\n\r\n".utf8
        )
    }

    func run(timeout: TimeInterval = UnderlayCountryLookup.defaultTimeout) async -> String? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !self.cancelled else {
                        continuation.resume(returning: nil)
                        return
                    }
                    self.continuation = continuation
                    self.connection.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            self.send()
                        case .failed, .cancelled:
                            self.finish()
                        default:
                            break
                        }
                    }
                    self.connection.start(queue: self.queue)
                    self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                        self?.finish()
                    }
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func cancel() {
        queue.async {
            self.cancelled = true
            self.finish(cancelled: true)
        }
    }

    private func send() {
        connection.send(content: request, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil { self.finish() } else { self.receive() }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            if isComplete || error != nil || self.buffer.count > 32_768 {
                self.finish()
            } else {
                self.receive()
            }
        }
    }

    private func finish(cancelled: Bool = false) {
        guard let continuation else { return }
        self.continuation = nil
        connection.cancel()
        continuation.resume(returning: (cancelled || buffer.isEmpty) ? nil : String(decoding: buffer, as: UTF8.self))
    }
}
