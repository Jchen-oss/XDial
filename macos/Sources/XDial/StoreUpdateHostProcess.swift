import AppKit

extension NSWorkspace {
    func storeHostPID(bundleIdentifier: String) -> pid_t? {
        let agentPID = getpid() // The headless agent uses the host's bundle identifier.
        return runningApplications.first { app in
            app.bundleIdentifier == bundleIdentifier
                && app.processIdentifier != agentPID
                && !app.isTerminated
        }?.processIdentifier
    }

    /// LSUIElement hosts are included in runningApplications but don't post
    /// didTerminateApplicationNotification. Seed the PID before the first change.
    func observeStoreHostExit(
        bundleIdentifier: String,
        onExit: @escaping (pid_t) -> Void
    ) -> NSKeyValueObservation {
        var previousPID: pid_t?
        return observe(\.runningApplications, options: [.initial]) { workspace, _ in
            let currentPID = workspace.storeHostPID(bundleIdentifier: bundleIdentifier)
            let lastPID = previousPID
            previousPID = currentPID
            if let lastPID, currentPID == nil {
                onExit(lastPID)
            }
        }
    }
}
