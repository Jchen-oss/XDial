import SwiftUI
import XCTest
@testable import XDial

/// Renders the lock-screen Live Activity banner at real banner widths, in both
/// languages, at default and large text sizes, with and without live speeds.
/// Images go to TEST_RUNNER_XDIAL_SNAPSHOT_DIR when set, for visual review.
@MainActor
final class ConnectionActivityLayoutTests: XCTestCase {
    private struct Case {
        let name: String
        let width: CGFloat
        let chinese: Bool
        let size: DynamicTypeSize
        let hasDetail: Bool
        let state: XDialConnectionAttributes.ContentState
    }

    private func state(
        chinese: Bool,
        degraded: Bool,
        scenario: String,
        connected: Bool = true,
        down: Double? = nil,
        up: Double? = nil
    ) -> XDialConnectionAttributes.ContentState {
        .init(
            phase: !connected ? .working : (degraded ? .attention : .connected),
            title: !connected
                ? (chinese ? "正在连接…" : "Connecting…")
                : (chinese ? "已连接" : "Connected"),
            scenarioName: scenario,
            connectedAt: connected ? Date().addingTimeInterval(-102) : nil,
            downloadBytesPerSecond: down,
            uploadBytesPerSecond: up,
            detail: degraded ? (chinese ? "自检未通过，正在重新检测" : "Route check failed · rechecking") : nil
        )
    }

    private var cases: [Case] {
        var result: [Case] = []
        // 300 pt: narrowest phones / folded Duo; 345: mini; 365: standard; 412: Max.
        for width: CGFloat in [300, 345, 365, 412] {
            for chinese in [false, true] {
                for (sizeName, size) in [("default", DynamicTypeSize.large), ("xxl", .xxLarge), ("ax3", .accessibility3)] {
                    let label = "\(Int(width))-\(chinese ? "zh" : "en")-\(sizeName)"
                    result.append(Case(name: label + "-degraded-mid", width: width, chinese: chinese, size: size,
                                       hasDetail: true,
                                       state: state(chinese: chinese, degraded: true, scenario: "在国外",
                                                    down: 28_000, up: 181_000)))
                    result.append(Case(name: label + "-ok-high", width: width, chinese: chinese, size: size,
                                       hasDetail: false,
                                       state: state(chinese: chinese, degraded: false,
                                                    scenario: "Company network outside mainland",
                                                    down: 245_600_000, up: 9_870_000)))
                    result.append(Case(name: label + "-ok-extreme", width: width, chinese: chinese, size: size,
                                       hasDetail: false,
                                       state: state(chinese: chinese, degraded: false, scenario: "在国内",
                                                    down: 987_600_000, up: 876_500_000)))
                    result.append(Case(name: label + "-ok-nospeed", width: width, chinese: chinese, size: size,
                                       hasDetail: false,
                                       state: state(chinese: chinese, degraded: false, scenario: "在国外")))
                    result.append(Case(name: label + "-connecting", width: width, chinese: chinese, size: size,
                                       hasDetail: false,
                                       state: state(chinese: chinese, degraded: false, scenario: "在国外", connected: false)))
                    result.append(Case(name: label + "-action-required", width: width, chinese: chinese, size: size,
                                       hasDetail: false,
                                       state: .init(
                                           phase: .attention,
                                           title: chinese ? "需要登录 Tailscale" : "Sign-in Required",
                                           scenarioName: "在国外",
                                           connectedAt: Date().addingTimeInterval(-102)
                                       )))
                }
            }
        }
        return result
    }

    private func render(_ item: Case) throws -> UIImage {
        let tint: Color = switch item.state.phase {
        case .working: Color(red: 0.64, green: 0.70, blue: 0.74)
        case .connected: Color(red: 0.44, green: 0.80, blue: 0.61)
        case .attention: Color(red: 0.88, green: 0.70, blue: 0.40)
        }
        let view = XDialActivityLockScreenView(state: item.state, tint: tint)
            .frame(width: item.width)
            .background(Color(white: 0.12))
            .environment(\.dynamicTypeSize, item.size)
            .environment(\.locale, Locale(identifier: item.chinese ? "zh-Hans" : "en"))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try XCTUnwrap(renderer.uiImage, item.name)
    }

    func testLockScreenBannerKeepsEveryLineCompactAndIntact() throws {
        let outputDirectory = ProcessInfo.processInfo.environment["XDIAL_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let outputDirectory {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        }
        for item in cases {
            let image = try render(item)
            // Compact layout puts scenario and speeds on the same row:
            // 2 rows normally, 3 rows only when an attention detail is shown.
            let maxHeight: CGFloat = switch (item.hasDetail, item.size == .large) {
            case (false, true): 70
            case (false, false): 86
            case (true, true): 90
            case (true, false): 110
            }
            XCTAssertLessThan(image.size.height, maxHeight, "\(item.name) height \(image.size.height)pt exceeded \(maxHeight)pt")
            if let outputDirectory, let data = image.pngData() {
                try data.write(to: outputDirectory.appendingPathComponent(item.name + ".png"))
            }
        }
    }

    func testShowingOrHidingSpeedsDoesNotChangeBannerHeight() throws {
        for item in cases where item.name.hasSuffix("-ok-nospeed") {
            for scenario in [item.state.scenarioName, ""] {
                try assertStableBannerHeight(item, scenario: scenario)
            }
        }
    }

    private func assertStableBannerHeight(_ item: Case, scenario: String) throws {
        var sample = item.state
        sample.scenarioName = scenario
        sample.downloadBytesPerSecond = 28_000
        sample.uploadBytesPerSecond = 181_000
        sample.speedSampledAt = Date()
        let withSpeed = Case(name: item.name, width: item.width, chinese: item.chinese,
                             size: item.size, hasDetail: false, state: sample)
        let stale = Case(name: item.name, width: item.width, chinese: item.chinese,
                         size: item.size, hasDetail: false, state: sample.displayed(isStale: true))
        let withHeight = try render(withSpeed).size.height
        let staleHeight = try render(stale).size.height
        XCTAssertEqual(withHeight, staleHeight, accuracy: 2, "\(item.name), scenario '\(scenario)'")
    }

    func testExpandedControlsFitNarrowWidths() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("Interactive Live Activities require iOS 18") }
        for title in ["Disconnect", "断开"] {
            for size in [DynamicTypeSize.large, .xxLarge, .accessibility3] {
                for width: CGFloat in [160, 250, 300, 365] {
                    let measured = try expandedControlsSize(title: title, size: size, width: width)
                    XCTAssertLessThanOrEqual(measured.width, width, "\(title), \(size), \(width)pt")
                }
            }
        }

        let narrow = try expandedControlsSize(title: "Disconnect", size: .accessibility3, width: 160)
        let wide = try expandedControlsSize(title: "Disconnect", size: .accessibility3, width: 365)
        XCTAssertGreaterThan(narrow.height, wide.height)
    }

    @available(iOS 18.0, *)
    private func expandedControlsSize(title: String, size: DynamicTypeSize, width: CGFloat) throws -> CGSize {
        let controls = XDialActivityExpandedControls(
            state: state(chinese: false, degraded: false, scenario: "", down: 987_600_000, up: 876_500_000),
            tint: .green,
            disconnectTitle: title
        )
        .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: controls)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        return try XCTUnwrap(renderer.uiImage).size
    }

    func testSpeedValueAndUnitAreOneUnit() {
        for value: Double in [0, 999, 28_000, 181_000, 9_870_000, 245_600_000, 1_200_000_000] {
            let label = XDialSpeedLabel(symbol: "arrow.down", value: value)
                .environment(\.dynamicTypeSize, .accessibility3)
            let renderer = ImageRenderer(content: label)
            let height = renderer.uiImage?.size.height ?? 0
            let oneLine = ImageRenderer(content: Text("8").font(.system(.caption, design: .rounded))
                .environment(\.dynamicTypeSize, .accessibility3)).uiImage?.size.height ?? 0
            XCTAssertLessThanOrEqual(height, oneLine * 1.6, "\(XDialSpeedFormat.full(value)) wrapped")
        }
    }
}
