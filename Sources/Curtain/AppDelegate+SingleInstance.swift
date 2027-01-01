import Cocoa
import CurtainCore

/// Purpose: Apply `SingleInstance` at launch and hand a "user opened the app again"
///          request to the surviving copy.
/// Constraints: runs before any other startup work, including the crash-marker disarm,
///          so a yielding copy leaves no trace. Only the installed bundle takes part;
///          a loose `swift run` build has no bundle identifier.
/// SPORT: MASTER-APP
extension AppDelegate {
    private static let showSettingsRequest = Notification.Name("io.acamarata.curtain.showSettings")

    func enforceSingleInstance() {
        guard Bundle.main.bundleIdentifier == "io.acamarata.curtain" else { return }
        let supervised = SingleInstance.isSupervised(environment: ProcessInfo.processInfo.environment)
        let role = SingleInstance.claim(lockURL: SingleInstance.defaultLockURL, supervised: supervised)

        switch role {
        case .primary(let evictedPrevious):
            Settings.registerDefaults()  // `launchAtLogin` defaults to on
            if SingleInstance.shouldStayOut(
                supervised: supervised, evictedPrevious: evictedPrevious,
                opensAtLogin: Settings.launchAtLogin, lastExitClean: CrashRelaunchMarker.lastExitWasClean)
            {
                exit(0)
            }
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(showSettingsFromOtherCopy),
                name: Self.showSettingsRequest, object: nil)
        case .yield(let holderAge):
            // A young holder means both copies started together at login: say nothing.
            // Otherwise the user opened the app on purpose, so show Settings.
            if holderAge > 30 {
                DistributedNotificationCenter.default().postNotificationName(
                    Self.showSettingsRequest, object: nil, userInfo: nil, deliverImmediately: true)
            }
            exit(0)
        }
    }

    @objc private func showSettingsFromOtherCopy() { prefs.show() }
}
