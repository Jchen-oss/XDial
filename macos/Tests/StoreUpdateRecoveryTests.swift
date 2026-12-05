import Foundation
import XCTest

final class StoreUpdateRecoveryTests: XCTestCase {
    private func makeTempBundle(
        shortVersion: String = "0.1.0",
        buildVersion: String = "106",
        sourceRevision: String = "rev-old",
        executableData: Data = Data("binary-v1".utf8),
        modDate: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xdial-store-recovery-\(UUID().uuidString)", isDirectory: true)
        let bundleURL = root.appendingPathComponent("XDial.app", isDirectory: true)
        let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleExecutable": "XDial",
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": buildVersion,
            "XDialSourceRevision": sourceRevision,
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let execURL = macOSURL.appendingPathComponent("XDial")
        try executableData.write(to: execURL)
        try FileManager.default.setAttributes(
            [.modificationDate: modDate],
            ofItemAtPath: execURL.path
        )
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return bundleURL
    }

    func testFingerprintReadsOnDiskChangesWithoutBundleCache() throws {
        let bundleURL = try makeTempBundle(buildVersion: "106", sourceRevision: "aaa")
        let first = try XCTUnwrap(StoreBundleFingerprint.compute(bundleURL: bundleURL))

        let infoURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        let updatedPlist: [String: Any] = [
            "CFBundleExecutable": "XDial",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "108",
            "XDialSourceRevision": "bbb",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: updatedPlist,
            format: .xml,
            options: 0
        )
        try data.write(to: infoURL)

        let second = try XCTUnwrap(StoreBundleFingerprint.compute(bundleURL: bundleURL))
        XCTAssertNotEqual(first, second)
    }

    func testAgentRelaunchesImmediatelyWhenBundleChangedWhileConnected() {
        let state = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            activeScenarioID: "work",
            hostBundleFingerprint: "v=0.1.0|b=106|r=aaa|m=1|s=10",
            hostPID: 90291
        )
        let updated = "v=0.1.0|b=108|r=bbb|m=2|s=12"

        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: state,
                onDiskFingerprint: updated,
                hostIsRunning: false
            ),
            .relaunchNow(targetFingerprint: updated)
        )
    }

    func testAgentDoesNotLoopIfUpdatedBundleAlreadyRecoveredOnce() {
        let updated = "v=0.1.0|b=108|r=bbb|m=2|s=12"
        let state = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            activeScenarioID: "work",
            hostBundleFingerprint: "v=0.1.0|b=106|r=aaa|m=1|s=10",
            hostPID: 90291,
            lastRecoveredFingerprint: updated,
            lastRecoveryAttemptAt: Date()
        )

        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: state,
                onDiskFingerprint: updated,
                hostIsRunning: false
            ),
            .none
        )
    }

    func testAgentRetriesWhenBundleFingerprintIsTemporarilyUnreadable() {
        let state = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            hostBundleFingerprint: "v=0.1.0|b=106",
            hostPID: 90291
        )
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: state,
                onDiskFingerprint: nil,
                hostIsRunning: false
            ),
            .waitForBundle
        )
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: state,
                onDiskFingerprint: "",
                hostIsRunning: false
            ),
            .waitForBundle
        )

        var cleanQuit = state
        cleanQuit.cleanQuit = true
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: cleanQuit,
                onDiskFingerprint: nil,
                hostIsRunning: false
            ),
            .none
        )
    }

    func testAgentWaitsAndRetriesWhileBundleSwapInFlightThenRespectsCooldown() {
        let current = "v=0.1.0|b=106|r=aaa|m=1|s=10"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let state = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            activeScenarioID: "work",
            hostBundleFingerprint: current,
            hostPID: 90291
        )

        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: state,
                onDiskFingerprint: current,
                hostIsRunning: false,
                now: now
            ),
            .waitAndRetry(targetFingerprint: current)
        )

        var recentlyRecovered = state
        recentlyRecovered.lastRecoveredFingerprint = current
        recentlyRecovered.lastRecoveryAttemptAt = now.addingTimeInterval(-30)
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: recentlyRecovered,
                onDiskFingerprint: current,
                hostIsRunning: false,
                now: now
            ),
            .none
        )
    }

    func testAgentDoesNothingAfterCleanQuitOrDisconnectOrWhileHostRunning() {
        let oldFP = "v=0.1.0|b=106|r=aaa|m=1|s=10"
        let newFP = "v=0.1.0|b=108|r=bbb|m=2|s=12"

        let cleanQuit = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: true,
            hostBundleFingerprint: oldFP,
            hostPID: 100
        )
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: cleanQuit,
                onDiskFingerprint: newFP,
                hostIsRunning: false
            ),
            .none
        )

        let disconnected = StoreUpdateRecoveryState(
            wantsConnection: false,
            cleanQuit: false,
            hostBundleFingerprint: oldFP,
            hostPID: 100
        )
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: disconnected,
                onDiskFingerprint: newFP,
                hostIsRunning: false
            ),
            .none
        )

        let running = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            hostBundleFingerprint: oldFP,
            hostPID: 100
        )
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateAgent(
                state: running,
                onDiskFingerprint: newFP,
                hostIsRunning: true
            ),
            .none
        )
    }

    func testHostLaunchReconnectsAfterBundleUpdateOrAgentRelaunch() {
        let oldFP = "v=0.1.0|b=106|r=aaa|m=1|s=10"
        let newFP = "v=0.1.0|b=108|r=bbb|m=2|s=12"

        let updatedState = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            activeScenarioID: "office",
            hostBundleFingerprint: oldFP,
            hostPID: 100
        )
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateHostLaunch(
                state: updatedState,
                currentFingerprint: newFP
            ),
            StoreUpdateRecoveryPolicy.HostLaunchReconnect(
                scenarioID: "office",
                bundleUpdated: true
            )
        )

        // Same fingerprint without agent relaunch does not auto-reconnect.
        XCTAssertNil(
            StoreUpdateRecoveryPolicy.evaluateHostLaunch(
                state: updatedState,
                currentFingerprint: oldFP
            )
        )

        // Same fingerprint WITH agent relaunch does auto-reconnect.
        var agentRelaunched = updatedState
        agentRelaunched.lastRecoveredFingerprint = oldFP
        XCTAssertEqual(
            StoreUpdateRecoveryPolicy.evaluateHostLaunch(
                state: agentRelaunched,
                currentFingerprint: oldFP
            ),
            StoreUpdateRecoveryPolicy.HostLaunchReconnect(
                scenarioID: "office",
                bundleUpdated: false
            )
        )

        // Clean quit never reconnects.
        var quitState = updatedState
        quitState.cleanQuit = true
        XCTAssertNil(
            StoreUpdateRecoveryPolicy.evaluateHostLaunch(
                state: quitState,
                currentFingerprint: newFP
            )
        )
    }

    func testStoreRoundTripAndRejectsUnknownSchemaVersion() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("xdial-store-recovery-store-\(UUID().uuidString)", isDirectory: true)
        let fileURL = dir.appendingPathComponent(StoreUpdateRecoveryStore.fileName)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }

        let state = StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            activeScenarioID: "work",
            hostBundleFingerprint: "v=0.1.0|b=106",
            hostPID: 42,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertTrue(StoreUpdateRecoveryStore.save(state, to: fileURL))
        XCTAssertEqual(StoreUpdateRecoveryStore.load(from: fileURL), state)

        let unknownSchema = StoreUpdateRecoveryState(
            schemaVersion: 99,
            wantsConnection: true,
            cleanQuit: false,
            hostBundleFingerprint: "v=0.1.0|b=106",
            hostPID: 42
        )
        XCTAssertTrue(StoreUpdateRecoveryStore.save(unknownSchema, to: fileURL))
        XCTAssertNil(StoreUpdateRecoveryStore.load(from: fileURL))

        StoreUpdateRecoveryStore.clear(at: fileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testAgentRegistrationReplacesOnlyEnabledOutdatedOrLegacyJobs() {
        func action(
            _ status: StoreUpdateRecoveryPolicy.LaunchAgentRegistrationStatus,
            current: String = "new", registered: String? = nil
        ) -> StoreUpdateRecoveryPolicy.LaunchAgentRegistrationAction {
            StoreUpdateRecoveryPolicy.launchAgentRegistrationAction(
                status: status, currentFingerprint: current, registeredFingerprint: registered
            )
        }
        XCTAssertEqual(action(.notRegistered), .register)
        XCTAssertEqual(action(.notFound), .register)
        XCTAssertEqual(action(.enabled), .replaceEnabled)
        XCTAssertEqual(action(.enabled, registered: "old"), .replaceEnabled)
        XCTAssertEqual(action(.enabled, registered: "new"), .keep)
        XCTAssertEqual(action(.enabled, current: "", registered: "old"), .keep)
        XCTAssertEqual(action(.requiresApproval, registered: "old"), .keep)
        XCTAssertEqual(action(.unknown), .keep)
    }
}
