import Network
import XCTest

final class TransparentProxyBoundLinkLocalPolicyTests: XCTestCase {
    private func endpoint(_ host: String, port: UInt16 = 54321) -> Network.NWEndpoint {
        .hostPort(
            host: Network.NWEndpoint.Host(host),
            port: Network.NWEndpoint.Port(rawValue: port)!
        )
    }

    private func classifications(_ addresses: [String])
        -> [TransparentProxyBoundLinkLocalPolicy.LocalAddressClassification]
    {
        addresses.map { address in
            TransparentProxyBoundLinkLocalPolicy.classifyNumericAddress(address)!
        }
    }

    func testUnboundFlowNeverBypassesEvenWithLinkLocalHints() {
        var queriedInterface = false
        let bypass = TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
            isBound: false,
            flow: .udp(localEndpoint: endpoint("169.254.49.51")),
            boundInterfaceName: "en15",
            interfaceAddresses: { _ in
                queriedInterface = true
                return self.classifications(["169.254.49.51", "fe80::1"])
            }
        )

        XCTAssertFalse(bypass)
        XCTAssertFalse(queriedInterface)
    }

    func testBoundUDPLocalEndpointIPv4LinkLocalRangeAndBoundaries() {
        for linkLocal in ["169.254.0.0", "169.254.49.51", "169.254.255.255"] {
            var queriedInterface = false
            let bypass = TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .udp(localEndpoint: endpoint(linkLocal)),
                boundInterfaceName: "en1",
                interfaceAddresses: { _ in
                    queriedInterface = true
                    return self.classifications(["192.168.68.59", "fe80::1"])
                }
            )
            XCTAssertTrue(bypass, "Expected bypass for \(linkLocal)")
            XCTAssertFalse(queriedInterface)
        }

        for nonLinkLocal in [
            "169.253.255.255",
            "169.255.0.0",
            "192.168.68.59",
            "10.0.0.5",
            "172.16.0.5",
            "100.64.0.1",
            "100.82.251.65",
            "127.0.0.1",
            "203.0.113.10",
        ] {
            var queriedInterface = false
            let bypass = TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .udp(localEndpoint: endpoint(nonLinkLocal)),
                boundInterfaceName: "en15",
                interfaceAddresses: { _ in
                    queriedInterface = true
                    return self.classifications(["169.254.49.51"])
                }
            )
            XCTAssertFalse(bypass, "Must not bypass for \(nonLinkLocal)")
            XCTAssertFalse(
                queriedInterface,
                "Concrete non-link-local localEndpoint should short-circuit"
            )
        }
    }

    func testBoundUDPLocalEndpointIPv6LinkLocalRangeAndBoundaries() {
        for linkLocal in [
            "fe80::",
            "fe80::1",
            "fe80::18a8:8a37:43dd:e769",
            "febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
            "::ffff:169.254.49.51",
        ] {
            XCTAssertTrue(
                TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                    isBound: true,
                    flow: .udp(localEndpoint: endpoint(linkLocal)),
                    boundInterfaceName: "en1",
                    interfaceAddresses: { _ in
                        self.classifications(["192.168.68.59", "fe80::1"])
                    }
                ),
                "Expected bypass for \(linkLocal)"
            )
        }

        // Zone-qualified string host (for example when constructed as .name).
        XCTAssertTrue(
            TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .udp(localEndpoint: .hostPort(
                    host: .name("fe80::1%en15", nil),
                    port: Network.NWEndpoint.Port(rawValue: 54321)!
                )),
                boundInterfaceName: "en1",
                interfaceAddresses: { _ in
                    self.classifications(["192.168.68.59", "fe80::1"])
                }
            )
        )

        for nonLinkLocal in [
            "fe7f:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
            "fec0::1",
            "fc00::1",
            "fd7a:115c:a1e0::1",
            "fdf2:4b99:c795:cb20::1",
            "2001:db8::1",
            "::1",
            "::ffff:192.168.68.59",
            "::ffff:100.64.0.1",
        ] {
            XCTAssertFalse(
                TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                    isBound: true,
                    flow: .udp(localEndpoint: endpoint(nonLinkLocal)),
                    boundInterfaceName: "en15",
                    interfaceAddresses: { _ in
                        self.classifications(["169.254.49.51"])
                    }
                ),
                "Must not bypass for \(nonLinkLocal)"
            )
        }
    }

    func testBoundTCPChecksInterfaceAddresses() {
        let linkLocalOnlySets = [
            ["169.254.49.51"],
            ["fe80::18a8:8a37:43dd:e769"],
            ["fe80:35::18a8:8a37:43dd:e769"], // Darwin KAME embedded scope ID
            ["169.254.182.221", "fe80::18a8:8a37:43dd:e769"],
        ]

        for addressSet in linkLocalOnlySets {
            XCTAssertTrue(
                TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                    isBound: true,
                    flow: .tcp,
                    boundInterfaceName: "en16",
                    interfaceAddresses: { name in
                        XCTAssertEqual(name, "en16")
                        return self.classifications(addressSet)
                    }
                ),
                "Expected bypass for addresses=\(addressSet)"
            )
        }
    }

    func testWildcardOrUnknownUDPSourceStaysCapturedOnLinkLocalOnlyInterface() {
        let endpoints: [Network.NWEndpoint?] = [
            nil,
            endpoint("0.0.0.0", port: 0),
            endpoint("::", port: 0),
            endpoint("::ffff:0.0.0.0", port: 0),
            endpoint("example.com"),
        ]
        for localEndpoint in endpoints {
            XCTAssertFalse(
                TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                    isBound: true,
                    flow: .udp(localEndpoint: localEndpoint),
                    boundInterfaceName: "en16",
                    interfaceAddresses: { _ in
                        XCTFail("A UDP socket must not bypass based on a transient interface snapshot")
                        return self.classifications(["169.254.182.221", "fe80::1"])
                    }
                ),
                "Must stay captured for localEndpoint=\(String(describing: localEndpoint))"
            )
        }
    }

    func testMultiAddressInterfaceWithNonLinkLocalUnicastDoesNotBypass() {
        let nonLinkLocalOnlySets: [(String, [String])] = [
            ("wifi-rfc1918-plus-ll", ["fe80::1", "192.168.68.59"]),
            ("wifi-dual-stack-ula", ["fe80::1", "192.168.68.59", "fdf2:4b99::1"]),
            ("wifi-global-ipv6-plus-ll", ["fe80::1", "2001:db8::42"]),
            ("link-local-ipv4-plus-global-ipv6", ["169.254.1.2", "2001:db8::42"]),
            ("tailnet-cgnat-plus-ll", ["fe80::1", "100.82.251.65", "fd7a:115c:a1e0::1"]),
            ("tailnet-cgnat-only", ["100.64.0.1"]),
            ("loopback", ["127.0.0.1", "::1", "fe80::1"]),
            ("unspecified-address-present", ["169.254.49.51", "0.0.0.0"]),
        ]

        for (label, addressSet) in nonLinkLocalOnlySets {
            XCTAssertFalse(
                TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                    isBound: true,
                    flow: .tcp,
                    boundInterfaceName: "en1",
                    interfaceAddresses: { _ in self.classifications(addressSet) }
                ),
                "Multi-address interface \(label) must stay captured"
            )
        }
    }

    func testMissingEmptyOrFailedInterfaceLookupFailsClosed() {
        XCTAssertFalse(
            TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .tcp,
                boundInterfaceName: nil,
                interfaceAddresses: { _ in self.classifications(["169.254.49.51"]) }
            )
        )
        XCTAssertFalse(
            TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .tcp,
                boundInterfaceName: "",
                interfaceAddresses: { _ in self.classifications(["169.254.49.51"]) }
            )
        )
        XCTAssertFalse(
            TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .tcp,
                boundInterfaceName: "en15",
                interfaceAddresses: { _ in [] }
            )
        )
        XCTAssertFalse(
            TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .tcp,
                boundInterfaceName: "en15",
                interfaceAddresses: { _ in nil }
            )
        )
    }

    func testNumericAddressParserRejectsMalformedInput() {
        for invalid in ["", " ", "example.com", "fe80::1%", " 169.254.1.1", "169.254.1.1 "] {
            XCTAssertNil(
                TransparentProxyBoundLinkLocalPolicy.classifyNumericAddress(invalid),
                "Expected nil for \(invalid)"
            )
        }
    }

    func testLiveInterfaceLookupCoversLoopbackAndUnknownInterfaces() throws {
        let loopback = try XCTUnwrap(
            TransparentProxyBoundLinkLocalPolicy.liveInterfaceAddressClassifications(
                for: "lo0"
            )
        )
        XCTAssertTrue(loopback.contains(.nonLinkLocal))
        XCTAssertFalse(
            TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .tcp,
                boundInterfaceName: "lo0"
            )
        )

        let unknown = try XCTUnwrap(
            TransparentProxyBoundLinkLocalPolicy.liveInterfaceAddressClassifications(
                for: "xdial_missing_if0"
            )
        )
        XCTAssertTrue(unknown.isEmpty)
        XCTAssertFalse(
            TransparentProxyBoundLinkLocalPolicy.shouldLeaveInUnderlay(
                isBound: true,
                flow: .tcp,
                boundInterfaceName: "xdial_missing_if0"
            )
        )
    }
}
