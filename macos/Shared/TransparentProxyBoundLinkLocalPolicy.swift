import Darwin
import Foundation
import Network

/// Decides whether a macOS Transparent Proxy flow is explicitly bound to a
/// link-local source address or a link-local-only interface and therefore
/// belongs in the kernel Underlay rather than inside sing-box.
///
/// Apple's `NETransparentProxyNetworkSettings` requires every `NENetworkRule`
/// to keep `localNetworkEndpoint == nil`, so remote exclusions alone
/// (`169.254.0.0/16`, `fe80::/10`) cannot keep locally link-local-bound flows
/// aimed at routable destinations (for example WebRTC STUN/TURN probes bound
/// to an unroutable virtual USB NIC) out of the proxy. Passing those flows
/// into sing-box lets a non-Direct proxy Line discard `XDialBoundInterface`
/// and bridge a link-local interface onto the public network.
///
/// The decision is strictly fail-closed:
/// - Unbound flows (`isBound == false`) never bypass.
/// - Bound flows with a concrete non-link-local local endpoint never bypass.
/// - Bound flows whose interface carries any non-link-local IPv4/IPv6 address,
///   no IP addresses, or whose addresses cannot be queried never bypass.
/// - Tailnet (`100.64.0.0/10`), RFC1918, IPv6 ULA, loopback, and global
///   unicast addresses are never treated as link-local.
enum TransparentProxyBoundLinkLocalPolicy {
    enum LocalAddressClassification: Equatable, Sendable {
        case linkLocal
        case unspecified
        case nonLinkLocal
    }

    static func shouldLeaveInUnderlay(
        isBound: Bool,
        localEndpoint: Network.NWEndpoint?,
        boundInterfaceName: String?,
        interfaceAddresses: (String) -> [LocalAddressClassification]? =
            liveInterfaceAddressClassifications(for:)
    ) -> Bool {
        guard isBound else {
            return false
        }
        if let localClassification = classify(localEndpoint: localEndpoint) {
            switch localClassification {
            case .linkLocal:
                return true
            case .nonLinkLocal:
                return false
            case .unspecified:
                break
            }
        }
        guard let interfaceName = boundInterfaceName, !interfaceName.isEmpty
        else {
            return false
        }
        guard let addresses = interfaceAddresses(interfaceName) else {
            return false
        }
        return isLinkLocalOnly(addresses)
    }

    static func isLinkLocalOnly(
        _ classifications: [LocalAddressClassification]
    ) -> Bool {
        guard !classifications.isEmpty else {
            return false
        }
        var sawLinkLocal = false
        for classification in classifications {
            switch classification {
            case .linkLocal:
                sawLinkLocal = true
            case .unspecified, .nonLinkLocal:
                return false
            }
        }
        return sawLinkLocal
    }

    static func classify(
        localEndpoint: Network.NWEndpoint?
    ) -> LocalAddressClassification? {
        guard let localEndpoint else {
            return nil
        }
        guard case let .hostPort(host, _) = localEndpoint else {
            return nil
        }
        switch host {
        case let .ipv4(address):
            return address.rawValue.withUnsafeBytes {
                classifyIPv4(bytes: $0)
            }
        case let .ipv6(address):
            return address.rawValue.withUnsafeBytes {
                classifyIPv6(bytes: $0)
            }
        case let .name(rawHost, _):
            return classifyNumericAddress(rawHost)
        @unknown default:
            return nil
        }
    }

    static func classifyNumericAddress(
        _ rawAddress: String
    ) -> LocalAddressClassification? {
        guard
            !rawAddress.isEmpty,
            rawAddress.utf8.allSatisfy({ $0 > 32 && $0 < 127 })
        else {
            return nil
        }

        if let zoneSeparator = rawAddress.firstIndex(of: "%") {
            let addressPart = String(rawAddress[..<zoneSeparator])
            let zonePart = rawAddress[rawAddress.index(after: zoneSeparator)...]
            guard !addressPart.isEmpty, !zonePart.isEmpty else {
                return nil
            }
            var addr6 = in6_addr()
            guard addressPart.withCString({
                inet_pton(AF_INET6, $0, &addr6)
            }) == 1 else {
                return nil
            }
            return withUnsafeBytes(of: &addr6) { classifyIPv6(bytes: $0) }
        }

        var addr4 = in_addr()
        if rawAddress.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            return withUnsafeBytes(of: &addr4) { classifyIPv4(bytes: $0) }
        }

        var addr6 = in6_addr()
        if rawAddress.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            return withUnsafeBytes(of: &addr6) { classifyIPv6(bytes: $0) }
        }

        return nil
    }

    /// Queries the live kernel address list for `interfaceName` via
    /// `getifaddrs`. Returns `nil` when the lookup fails or the name is empty
    /// so callers fail closed.
    static func liveInterfaceAddressClassifications(
        for interfaceName: String
    ) -> [LocalAddressClassification]? {
        guard !interfaceName.isEmpty else {
            return nil
        }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else {
            return nil
        }
        guard let first = head else {
            return []
        }
        defer { freeifaddrs(head) }

        return interfaceName.withCString { targetName in
            var classifications: [LocalAddressClassification] = []
            var cursor: UnsafeMutablePointer<ifaddrs>? = first
            while let entry = cursor {
                defer { cursor = entry.pointee.ifa_next }
                guard
                    let rawName = entry.pointee.ifa_name,
                    strcmp(rawName, targetName) == 0,
                    let socketAddress = entry.pointee.ifa_addr
                else {
                    continue
                }
                switch Int32(socketAddress.pointee.sa_family) {
                case AF_INET:
                    guard Int(socketAddress.pointee.sa_len)
                        >= MemoryLayout<sockaddr_in>.size
                    else {
                        classifications.append(.nonLinkLocal)
                        continue
                    }
                    let classification = socketAddress.withMemoryRebound(
                        to: sockaddr_in.self,
                        capacity: 1
                    ) { pointer -> LocalAddressClassification in
                        var address = pointer.pointee.sin_addr
                        return withUnsafeBytes(of: &address) { rawBytes in
                            classifyIPv4(bytes: rawBytes) ?? .nonLinkLocal
                        }
                    }
                    classifications.append(classification)
                case AF_INET6:
                    guard Int(socketAddress.pointee.sa_len)
                        >= MemoryLayout<sockaddr_in6>.size
                    else {
                        classifications.append(.nonLinkLocal)
                        continue
                    }
                    let classification = socketAddress.withMemoryRebound(
                        to: sockaddr_in6.self,
                        capacity: 1
                    ) { pointer -> LocalAddressClassification in
                        var address = pointer.pointee.sin6_addr
                        return withUnsafeBytes(of: &address) { rawBytes in
                            classifyIPv6(bytes: rawBytes) ?? .nonLinkLocal
                        }
                    }
                    classifications.append(classification)
                default:
                    continue
                }
            }
            return classifications
        }
    }

    private static func classifyIPv4(
        bytes: UnsafeRawBufferPointer
    ) -> LocalAddressClassification? {
        guard bytes.count == 4 else {
            return nil
        }
        if bytes[0] == 0 && bytes[1] == 0 && bytes[2] == 0 && bytes[3] == 0 {
            return .unspecified
        }
        if bytes[0] == 169 && bytes[1] == 254 {
            return .linkLocal
        }
        return .nonLinkLocal
    }

    private static func classifyIPv6(
        bytes: UnsafeRawBufferPointer
    ) -> LocalAddressClassification? {
        guard bytes.count == 16 else {
            return nil
        }
        var allZero = true
        for index in 0 ..< 16 where bytes[index] != 0 {
            allZero = false
            break
        }
        if allZero {
            return .unspecified
        }
        // IPv4-mapped IPv6 (`::ffff:0:0/96`): classify by its embedded IPv4.
        var isIPv4Mapped = bytes[10] == 0xFF && bytes[11] == 0xFF
        if isIPv4Mapped {
            for index in 0 ..< 10 where bytes[index] != 0 {
                isIPv4Mapped = false
                break
            }
        }
        if isIPv4Mapped {
            let b0 = bytes[12]
            let b1 = bytes[13]
            let b2 = bytes[14]
            let b3 = bytes[15]
            if b0 == 0 && b1 == 0 && b2 == 0 && b3 == 0 {
                return .unspecified
            }
            if b0 == 169 && b1 == 254 {
                return .linkLocal
            }
            return .nonLinkLocal
        }
        // RFC 4291 `fe80::/10` (`fe80::` .. `febf:ffff:...`). On Darwin,
        // `getifaddrs` embeds the KAME scope ID in bytes 2..3 while keeping
        // the `fe80::/10` prefix in bytes 0..1 intact.
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 {
            return .linkLocal
        }
        return .nonLinkLocal
    }
}
