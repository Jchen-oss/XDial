import AppKit
import Foundation
import os.log
import ServiceManagement

/// Manages the Mac App Store / TestFlight update-recovery LaunchAgent and
/// cross-version recovery state for the sandboxed Store build.
///
/// Developer ID and Debug builds use the self-managed update transaction
/// (`AppUpdateRelaunchIntentStore`) instead, so all operations here are no-ops
/// outside `#if XDIAL_STORE`.
@MainActor
final class StoreUpdateRecoveryCoordinator {
    static let shared = StoreUpdateRecoveryCoordinator()
    static let agentPlistName = "com.xd.xdial.ios.update-recovery.plist"
    static let agentArgument = "--store-update-recovery"

    private var preserveRecoveryAttemptMetadata = false

    private init() {}

    #if XDIAL_STORE
    private static let registeredAgentFingerprintKey = "xdial.store-update-recovery.registered-fingerprint"
    private var updatingAgentRegistration = false

    private var currentFingerprint: String {
        StoreBundleFingerprint.compute(bundleURL: Bundle.main.bundleURL) ?? ""
    }

    func consumeLaunchRecoveryDecision(
        activeScenarioID: String,
        validScenarioIDs: Set<String>
    ) -> AppUpdateRelaunchDecision? {
        let fingerprint = currentFingerprint
        let previous = StoreUpdateRecoveryStore.load()
        let reconnect = StoreUpdateRecoveryPolicy.evaluateHostLaunch(
            state: previous,
            currentFingerprint: fingerprint
        )

        if let reconnect {
            let scenarioID = !activeScenarioID.isEmpty
                ? activeScenarioID
                : (validScenarioIDs.contains(reconnect.scenarioID) ? reconnect.scenarioID : "")
            preserveRecoveryAttemptMetadata = true
            appLog(
                "store update recovery: restoring connection on launch "
                    + "bundleUpdated=\(reconnect.bundleUpdated) "
                    + "scenario=\(scenarioID)"
            )
            StoreUpdateRecoveryStore.save(StoreUpdateRecoveryState(
                wantsConnection: true,
                cleanQuit: false,
                activeScenarioID: scenarioID,
                hostBundleFingerprint: fingerprint,
                hostPID: getpid(),
                lastRecoveredFingerprint: previous?.lastRecoveredFingerprint,
                lastRecoveryAttemptAt: previous?.lastRecoveryAttemptAt,
                updatedAt: Date()
            ))
            registerAgentIfNeeded(for: fingerprint)
            return .reconnect(scenarioID: scenarioID)
        }

        StoreUpdateRecoveryStore.save(StoreUpdateRecoveryState(
            wantsConnection: false,
            cleanQuit: false,
            activeScenarioID: nil,
            hostBundleFingerprint: fingerprint,
            hostPID: getpid(),
            lastRecoveredFingerprint: nil,
            lastRecoveryAttemptAt: nil,
            updatedAt: Date()
        ))
        return nil
    }

    func noteConnectionWanted(scenarioID: String?) {
        let fingerprint = currentFingerprint
        let previous = StoreUpdateRecoveryStore.load()
        let preserve = preserveRecoveryAttemptMetadata
            && previous?.lastRecoveredFingerprint == fingerprint
        preserveRecoveryAttemptMetadata = false
        StoreUpdateRecoveryStore.save(StoreUpdateRecoveryState(
            wantsConnection: true,
            cleanQuit: false,
            activeScenarioID: scenarioID,
            hostBundleFingerprint: fingerprint,
            hostPID: getpid(),
            lastRecoveredFingerprint: preserve ? previous?.lastRecoveredFingerprint : nil,
            lastRecoveryAttemptAt: preserve ? previous?.lastRecoveryAttemptAt : nil,
            updatedAt: Date()
        ))
        registerAgentIfNeeded(for: fingerprint)
    }

    func noteDisconnected() {
        let fingerprint = currentFingerprint
        StoreUpdateRecoveryStore.save(StoreUpdateRecoveryState(
            wantsConnection: false,
            cleanQuit: false,
            activeScenarioID: nil,
            hostBundleFingerprint: fingerprint,
            hostPID: getpid(),
            lastRecoveredFingerprint: nil,
            lastRecoveryAttemptAt: nil,
            updatedAt: Date()
        ))
    }

    func noteCleanQuit() {
        let fingerprint = currentFingerprint
        StoreUpdateRecoveryStore.save(StoreUpdateRecoveryState(
            wantsConnection: false,
            cleanQuit: true,
            activeScenarioID: nil,
            hostBundleFingerprint: fingerprint,
            hostPID: getpid(),
            lastRecoveredFingerprint: nil,
            lastRecoveryAttemptAt: nil,
            updatedAt: Date()
        ))
    }

    private static func registrationStatus(
        from status: SMAppService.Status
    ) -> StoreUpdateRecoveryPolicy.LaunchAgentRegistrationStatus {
        switch status {
        case .notRegistered:
            return .notRegistered
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .unknown
        }
    }

    private func registerAgentIfNeeded(for fingerprint: String) {
        guard !updatingAgentRegistration else { return }
        updatingAgentRegistration = true
        Task {
            defer { updatingAgentRegistration = false }
            await updateAgentRegistration(for: fingerprint)
        }
    }

    private func updateAgentRegistration(for fingerprint: String) async {
        let service = SMAppService.agent(plistName: Self.agentPlistName)
        let statusBefore = service.status
        let action = StoreUpdateRecoveryPolicy.launchAgentRegistrationAction(
            status: Self.registrationStatus(from: statusBefore),
            currentFingerprint: fingerprint,
            registeredFingerprint: UserDefaults.standard.string(forKey: Self.registeredAgentFingerprintKey)
        )
        guard action != .keep else { return }
        do {
            if action == .replaceEnabled {
                // Wait until the old executable is gone before registering its replacement.
                do {
                    try await service.unregister()
                } catch where ServiceManagementErrorDiagnostics.matches(
                    error, domain: SMAppServiceErrorDomain, code: kSMErrorJobNotFound
                ) {
                    // The old job was already removed during installation.
                }
                guard service.status != .requiresApproval else { return }
            }
            try service.register()
            UserDefaults.standard.set(fingerprint, forKey: Self.registeredAgentFingerprintKey)
            appLog(
                "store update recovery: LaunchAgent registered "
                    + "statusBefore=\(statusBefore.rawValue) "
                    + "statusAfter=\(service.status.rawValue)"
            )
        } catch {
            let statusAfter = service.status
            if ServiceManagementErrorDiagnostics.matches(
                error, domain: SMAppServiceErrorDomain, code: kSMErrorAlreadyRegistered
            ) {
                appLog(
                    "store update recovery: LaunchAgent already registered "
                        + "statusBefore=\(statusBefore.rawValue) "
                        + "statusAfter=\(statusAfter.rawValue)"
                )
                return
            }
            appLog(
                "store update recovery: LaunchAgent registration update failed "
                    + "statusBefore=\(statusBefore.rawValue) "
                    + "statusAfter=\(statusAfter.rawValue) "
                    + "\(ServiceManagementErrorDiagnostics.summary(error)) "
                    + "description=\(error.localizedDescription)"
            )
        }
    }
    #else
    func consumeLaunchRecoveryDecision(
        activeScenarioID _: String,
        validScenarioIDs _: Set<String>
    ) -> AppUpdateRelaunchDecision? {
        nil
    }

    func noteConnectionWanted(scenarioID _: String?) {}
    func noteDisconnected() {}
    func noteCleanQuit() {}
    #endif
}

#if XDIAL_STORE
/// Headless LaunchAgent entrypoint (`XDial --store-update-recovery`).
///
/// Runs without initializing `NSApplication`, SwiftUI, or `GoEngine`. When
/// TestFlight / Mac App Store terminates XDial during a background update, this
/// agent waits for `appinstalld` and `RBSPreventLaunchLimitation` to clear and
/// relaunches the updated `XDial.app` silently in the menu bar.
final class StoreUpdateRecoveryAgent {
    private let logger = Logger(
        subsystem: XDialBuildIdentity.applicationIdentifier,
        category: "store-update-recovery"
    )
    private let appBundleURL: URL
    private let bundleIdentifier: String
    private let launchedFingerprint: String?
    private let workQueue = DispatchQueue(
        label: "com.xd.xdial.store-update-recovery",
        qos: .utility
    )
    private var recoveryGeneration: UInt64 = 0
    private var hostObservation: NSKeyValueObservation?

    static func run() -> Never {
        let agent = StoreUpdateRecoveryAgent()
        agent.start()
        withExtendedLifetime(agent) { RunLoop.main.run() }
        exit(0)
    }

    private init() {
        self.appBundleURL = Bundle.main.bundleURL
        self.bundleIdentifier = Bundle.main.bundleIdentifier
            ?? XDialBuildIdentity.applicationIdentifier
        self.launchedFingerprint = StoreBundleFingerprint.compute(bundleURL: Bundle.main.bundleURL)
    }

    private func start() {
        logger.info("store update recovery agent started pid=\(getpid())")
        hostObservation = NSWorkspace.shared.observeStoreHostExit(
            bundleIdentifier: bundleIdentifier
        ) { [weak self] pid in
            guard let self else { return }
            self.logger.notice("observed host termination pid=\(pid)")
            self.beginRecoveryLoop(trigger: "host-terminated")
        }

        // Cover the primary TestFlight / App Store path where launchd restarts
        // this agent after installcoordinationd killed all processes in the bundle.
        beginRecoveryLoop(trigger: "agent-start")
    }

    private func beginRecoveryLoop(trigger: String) {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.recoveryGeneration &+= 1
            let generation = self.recoveryGeneration
            self.runRecoveryAttempt(
                generation: generation,
                trigger: trigger,
                stepIndex: 0,
                elapsedSeconds: 0
            )
        }
    }

    private func runRecoveryAttempt(
        generation: UInt64,
        trigger: String,
        stepIndex: Int,
        elapsedSeconds: TimeInterval
    ) {
        dispatchPrecondition(condition: .onQueue(workQueue))
        guard generation == recoveryGeneration else { return }

        let state = StoreUpdateRecoveryStore.load()
        let onDiskFingerprint = StoreBundleFingerprint.compute(bundleURL: appBundleURL)
        let hostRunning = NSWorkspace.shared.storeHostPID(bundleIdentifier: bundleIdentifier) != nil
        let now = Date()

        let action = StoreUpdateRecoveryPolicy.evaluateAgent(
            state: state,
            onDiskFingerprint: onDiskFingerprint,
            hostIsRunning: hostRunning,
            now: now
        )

        switch action {
        case .none:
            return

        case let .relaunchNow(targetFingerprint):
            attemptOpenHost(
                state: state,
                targetFingerprint: targetFingerprint,
                generation: generation,
                trigger: trigger,
                stepIndex: stepIndex,
                elapsedSeconds: elapsedSeconds
            )

        case .waitForBundle:
            // appinstalld can briefly leave Info.plist or the executable
            // unreadable while replacing the bundle. Keep polling the same
            // recovery window instead of abandoning the recovery intent.
            scheduleNextStep(
                generation: generation,
                trigger: trigger,
                stepIndex: stepIndex,
                elapsedSeconds: elapsedSeconds
            )

        case let .waitAndRetry(targetFingerprint):
            // Give appinstalld a few seconds to swap the bundle on disk before
            // attempting a same-fingerprint relaunch; if the bundle swaps first,
            // the next tick enters `.relaunchNow` immediately.
            if elapsedSeconds >= StoreUpdateRecoveryPolicy.sameFingerprintSettleDelay {
                attemptOpenHost(
                    state: state,
                    targetFingerprint: targetFingerprint,
                    generation: generation,
                    trigger: trigger,
                    stepIndex: stepIndex,
                    elapsedSeconds: elapsedSeconds
                )
            } else {
                scheduleNextStep(
                    generation: generation,
                    trigger: trigger,
                    stepIndex: stepIndex,
                    elapsedSeconds: elapsedSeconds
                )
            }
        }
    }

    private func attemptOpenHost(
        state: StoreUpdateRecoveryState?,
        targetFingerprint: String,
        generation: UInt64,
        trigger: String,
        stepIndex: Int,
        elapsedSeconds: TimeInterval
    ) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.createsNewApplicationInstance = false

        logger.info(
            "relaunching host app trigger=\(trigger, privacy: .public) step=\(stepIndex)"
        )
        NSWorkspace.shared.openApplication(
            at: appBundleURL,
            configuration: configuration
        ) { [weak self] _, error in
            guard let self else { return }
            self.workQueue.async {
                guard generation == self.recoveryGeneration else { return }
                if let error {
                    self.logger.notice(
                        "host relaunch deferred step=\(stepIndex): \(error.localizedDescription, privacy: .public)"
                    )
                    self.scheduleNextStep(
                        generation: generation,
                        trigger: trigger,
                        stepIndex: stepIndex,
                        elapsedSeconds: elapsedSeconds
                    )
                    return
                }

                // Mark this fingerprint as recovered so we never loop if the
                // relaunched build crashes immediately.
                if var updated = StoreUpdateRecoveryStore.load() ?? state {
                    updated.lastRecoveredFingerprint = targetFingerprint
                    updated.lastRecoveryAttemptAt = Date()
                    updated.updatedAt = Date()
                    StoreUpdateRecoveryStore.save(updated)
                }
                self.logger.info("host app relaunched successfully")

                // If this agent process is still running an older binary that
                // survived the bundle swap, exit cleanly so launchd (KeepAlive)
                // respawns the agent from the updated binary without re-registering.
                if let launched = self.launchedFingerprint,
                   launched != targetFingerprint {
                    self.logger.info("recycling stale recovery agent for updated binary")
                    self.workQueue.asyncAfter(deadline: .now() + 1) {
                        exit(0)
                    }
                }
            }
        }
    }

    private func scheduleNextStep(
        generation: UInt64,
        trigger: String,
        stepIndex: Int,
        elapsedSeconds: TimeInterval
    ) {
        let intervals = StoreUpdateRecoveryPolicy.retryIntervalsSeconds
        guard stepIndex < intervals.count else {
            logger.notice("recovery window exhausted trigger=\(trigger, privacy: .public)")
            return
        }
        let delay = intervals[stepIndex]
        workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.runRecoveryAttempt(
                generation: generation,
                trigger: trigger,
                stepIndex: stepIndex + 1,
                elapsedSeconds: elapsedSeconds + delay
            )
        }
    }
}
#endif
