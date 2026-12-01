#if XDIAL_STORE
import Darwin
import Foundation
import Libbox
import Network
import SystemConfiguration

/// Captures the pre-takeover system Underlay snapshot inside `XDialStoreProxy`
/// when macOS launches the extension via On-Demand (`startProxy(options: nil)`).
/// Mirrors `HostUnderlayCapture` so On-Demand starts receive the exact same
/// default interface, interface inventory, and scoped system DNS facts.
final class ProviderUnderlayCapture {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(
        label: "\(XDialBuildIdentity.queueLabelPrefix).provider-underlay-capture"
    )
    private let completion: (Result<InterfaceSnapshot, Error>) -> Void
    private var resolved = false

    private enum CaptureError: Error {
        case unavailable
    }

    private init(
        completion: @escaping (Result<InterfaceSnapshot, Error>) -> Void
    ) {
        self.completion = completion
    }

    static func start(
        timeout: TimeInterval = 3,
        completion: @escaping (Result<InterfaceSnapshot, Error>) -> Void
    ) {
        let capture = ProviderUnderlayCapture(completion: completion)
        capture.begin(timeout: timeout)
    }

    private func begin(timeout: TimeInterval) {
        monitor.pathUpdateHandler = { [self] path in
            self.consume(path)
        }
        monitor.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            self.finish(.failure(CaptureError.unavailable))
        }
    }

    private func consume(_ path: Network.NWPath) {
        guard path.status == .satisfied else { return }
        var routeError: NSError?
        let routeInterfaceName = LibboxDetectUnderlayInterface(&routeError)
        guard routeError == nil, !routeInterfaceName.isEmpty else { return }

        var seenNames = Set<String>()
        let interfaces = path.availableInterfaces.compactMap {
            networkInterface -> PathInterfaceSnapshot? in
            guard seenNames.insert(networkInterface.name).inserted else {
                return nil
            }
            let index = Int(if_nametoindex(networkInterface.name))
            guard index > 0 else { return nil }
            return PathInterfaceSnapshot(
                name: networkInterface.name,
                index: index,
                type: Self.networkTypeName(networkInterface.type)
            )
        }
        guard
            let defaultInterface = interfaces.first(where: {
                $0.name == routeInterfaceName
            }),
            let data = try? JSONEncoder().encode(interfaces),
            let interfacesJSON = String(data: data, encoding: .utf8),
            let systemDNSJSON = Self.captureSystemDNSJSON(
                interfaceName: defaultInterface.name
            )
        else {
            return
        }
        finish(
            .success(
                InterfaceSnapshot(
                    defaultInterface: defaultInterface,
                    interfacesJSON: interfacesJSON,
                    systemDNSJSON: systemDNSJSON
                )
            )
        )
    }

    private func finish(_ result: Result<InterfaceSnapshot, Error>) {
        guard !resolved else { return }
        resolved = true
        monitor.pathUpdateHandler = nil
        monitor.cancel()
        completion(result)
    }

    private static func networkTypeName(
        _ type: Network.NWInterface.InterfaceType
    ) -> String {
        switch type {
        case .wifi: "wifi"
        case .cellular: "cellular"
        case .wiredEthernet: "ethernet"
        default: "other"
        }
    }

    private static func captureSystemDNSJSON(
        interfaceName: String
    ) -> String? {
        let globalIPv4 = SCDynamicStoreCopyValue(
            nil,
            "State:/Network/Global/IPv4" as CFString
        ) as? [String: Any]
        let primaryService =
            globalIPv4?[kSCDynamicStorePropNetPrimaryService as String]
                as? String
        guard
            let rawAddresses = UnderlayResolverSelection.serverAddresses(
                interfaceName: interfaceName,
                primaryInterface:
                    globalIPv4?[
                        kSCDynamicStorePropNetPrimaryInterface as String
                    ] as? String,
                primaryService: primaryService,
                scopedAddresses: primaryService.flatMap {
                    dnsServerAddresses(
                        atKey: "State:/Network/Service/\($0)/DNS"
                    )
                },
                globalAddresses: dnsServerAddresses(
                    atKey: "State:/Network/Global/DNS"
                )
            )
        else {
            return nil
        }
        var seen = Set<String>()
        var addresses: [String] = []
        for rawAddress in rawAddresses {
            let address = rawAddress.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            guard isNumericIPAddress(address) else { return nil }
            if seen.insert(address).inserted {
                addresses.append(address)
            }
        }
        guard
            !addresses.isEmpty,
            let data = try? JSONEncoder().encode(addresses),
            let json = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return json
    }

    private static func dnsServerAddresses(atKey key: String) -> [String]? {
        guard
            let state = SCDynamicStoreCopyValue(nil, key as CFString)
                as? [String: Any],
            let addresses =
                state[kSCPropNetDNSServerAddresses as String] as? [String],
            !addresses.isEmpty
        else {
            return nil
        }
        return addresses
    }

    private static func isNumericIPAddress(_ address: String) -> Bool {
        var ipv4 = in_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return true
        }
        var ipv6 = in6_addr()
        return address.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1
    }
}
#endif
