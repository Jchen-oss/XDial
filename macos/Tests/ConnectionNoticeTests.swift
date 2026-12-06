import XCTest

final class ConnectionNoticeTests: XCTestCase {
    func testDisconnectPayloadIncludesReconnectingHintOnlyWhenRetrying() {
        XCTAssertEqual(
            ConnectionNotice.disconnect(reconnecting: true).payload(chinese: true),
            .init(title: "XDial 意外断线", body: "正在重连…")
        )
        XCTAssertEqual(
            ConnectionNotice.disconnect(reconnecting: true).payload(chinese: false),
            .init(title: "XDial disconnected unexpectedly", body: "Reconnecting…")
        )
        XCTAssertEqual(
            ConnectionNotice.disconnect(reconnecting: false).payload(chinese: true),
            .init(title: "XDial 意外断线", body: "")
        )
        XCTAssertEqual(
            ConnectionNotice.disconnect(reconnecting: false).payload(chinese: false),
            .init(title: "XDial disconnected unexpectedly", body: "")
        )
    }

    func testReconnectedPayloadAndPreferenceKeyShareDisconnectSetting() {
        XCTAssertEqual(
            ConnectionNotice.reconnected.preferenceKey,
            ConnectionNotice.disconnectPreferenceKey
        )
        XCTAssertEqual(
            ConnectionNotice.reconnected.payload(chinese: true, scenarioName: "办公"),
            .init(title: "XDial 已重连", body: "办公")
        )
        XCTAssertEqual(
            ConnectionNotice.reconnected.payload(chinese: false, scenarioName: "Office"),
            .init(title: "XDial reconnected", body: "Office")
        )
        XCTAssertEqual(
            ConnectionNotice.reconnected.payload(chinese: true),
            .init(title: "XDial 已重连", body: "")
        )
    }

    func testReconnectStateNotifiesOnceAfterUnexpectedDisconnectRecovery() {
        var state = ConnectionReconnectNoticeState()
        XCTAssertNil(state.automaticReconnectCommitted())

        let disconnect = state.unexpectedDisconnect(
            willRetryNow: true,
            mayRecoverAutomatically: true,
            enabled: true
        )
        XCTAssertEqual(disconnect, .disconnect(reconnecting: true))
        XCTAssertTrue(state.awaitingReconnect)

        XCTAssertEqual(state.automaticReconnectCommitted(), .reconnected)
        XCTAssertFalse(state.awaitingReconnect)
        XCTAssertNil(state.automaticReconnectCommitted())
    }

    func testReconnectStateKeepsAwaitingAcrossParkedRecoveryAndClearsOnTerminalOrManualStop() {
        var state = ConnectionReconnectNoticeState()
        // Immediately parked recovery does not claim active retrying, but still notifies once it later reconnects.
        let parkedDisconnect = state.unexpectedDisconnect(
            willRetryNow: false,
            mayRecoverAutomatically: true,
            enabled: true
        )
        XCTAssertEqual(parkedDisconnect, .disconnect(reconnecting: false))
        XCTAssertTrue(state.awaitingReconnect)
        XCTAssertEqual(state.automaticReconnectCommitted(), .reconnected)

        // Manual disconnect or terminal failure clears pending reconnect notice.
        _ = state.unexpectedDisconnect(
            willRetryNow: true,
            mayRecoverAutomatically: true,
            enabled: true
        )
        state.clear()
        XCTAssertFalse(state.awaitingReconnect)
        XCTAssertNil(state.automaticReconnectCommitted())

        // Non-recoverable disconnect never arms a reconnect notice.
        let terminalDisconnect = state.unexpectedDisconnect(
            willRetryNow: false,
            mayRecoverAutomatically: false,
            enabled: true
        )
        XCTAssertEqual(terminalDisconnect, .disconnect(reconnecting: false))
        XCTAssertFalse(state.awaitingReconnect)
        XCTAssertNil(state.automaticReconnectCommitted())
    }

    func testReconnectStateStaysQuietWhenNoticePreferenceWasOffAtDisconnect() {
        var state = ConnectionReconnectNoticeState()
        _ = state.unexpectedDisconnect(
            willRetryNow: true,
            mayRecoverAutomatically: true,
            enabled: false
        )
        XCTAssertFalse(state.awaitingReconnect)
        XCTAssertNil(state.automaticReconnectCommitted())
    }

    func testPendingReconnectDefaultsRoundTripRespectsDisconnectPreference() {
        let suite = "com.xd.xdial.tests.notice.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        ConnectionNotice.markPendingReconnect(defaults: defaults)
        XCTAssertFalse(ConnectionNotice.consumePendingReconnect(defaults: defaults))

        defaults.set(true, forKey: ConnectionNotice.disconnectPreferenceKey)
        ConnectionNotice.markPendingReconnect(defaults: defaults)
        XCTAssertTrue(ConnectionNotice.consumePendingReconnect(defaults: defaults))
        XCTAssertFalse(ConnectionNotice.consumePendingReconnect(defaults: defaults))

        ConnectionNotice.markPendingReconnect(defaults: defaults)
        ConnectionNotice.clearPendingReconnect(defaults: defaults)
        XCTAssertFalse(ConnectionNotice.consumePendingReconnect(defaults: defaults))
    }
}
