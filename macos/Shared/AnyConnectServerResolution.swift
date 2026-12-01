import Foundation
import Network

/// Translates Go's structured `ResolveVPNServer` result into a validated IPv4
/// socket target or a `ConnectionRuntimeFailure` whose code preserves Go's
/// transient/terminal classification across gomobile's `NSError` boundary.
enum AnyConnectServerResolution {
    static let transientCode = "line-readiness-transient"
    static let terminalCode = "line-readiness-terminal"
    static let fallbackErrorMessage = "server IPv4 lookup failed"

    static func resolve(
        value: String,
        message: String,
        retryable: Bool,
        taskID: String
    ) throws -> String {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMessage = message.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if trimmedMessage.isEmpty, IPv4Address(trimmedValue) != nil {
            return trimmedValue
        }
        let code = retryable && !trimmedMessage.isEmpty
            ? transientCode
            : terminalCode
        throw ConnectionRuntimeFailure(
            code: code,
            message: trimmedMessage.isEmpty
                ? fallbackErrorMessage
                : trimmedMessage,
            taskID: taskID,
            evidence: nil
        )
    }
}
