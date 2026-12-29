import FeedbackNetwork
import UIKit

// A change saved in the dashboard reaches an open app within seconds: the network's change signal
// (`ConfigChangeWatcher`) holds one long poll while the app is in the foreground with pintiv
// configured and on, and once a config in memory says the server allows it (so nothing is asked at
// launch that wasn't before). A change fetches the config again, and `LiveConfig` restyles what
// shows from the answer. Going to the background cancels the request at once; coming back fetches
// the config and waits with its version. Main thread: two notification observers and a few reads.

@MainActor
final class ConfigChangeSignal {
    static let shared = ConfigChangeSignal()

    private var observers: [NSObjectProtocol] = []
    /// How many app-state observers are installed (for tests).
    var observerCountForTests: Int { observers.count }
    /// Whether the app is in the foreground, as the notifications last said.
    private(set) var isForeground = true
    /// The network the signal runs on, once it has been made (never made for this: at launch,
    /// `configure` only stores settings). Tests replace it.
    var network: () -> PintivNetwork? = { NetworkBridge.isUnitTestProcess ? nil : NetworkBridge.loadedNetwork }

    /// Starts listening for the app's state (once), and says whether the signal may run now.
    /// Called whenever pintiv's settings change (`configure`, `isEnabled`, `reset()`, the fail-safe)
    /// and with each fetched config: cheap and idempotent.
    func settingsChanged() {
        // Nothing before the network exists (no config yet, so nothing to wait with).
        guard network() != nil else { return }
        installObservers()
        update(resume: false)
    }

    /// Whether the signal may run: in the foreground, configured, on, and pintiv not stopped by an
    /// error.
    var mayRun: Bool {
        let settings = PintivStore.shared.snapshot
        return isForeground && settings.isEnabled && settings.projectKey != nil && !PintivFailSafe.isTripped
    }

    private func update(resume: Bool) {
        guard let network = network() else { return }
        network.configChanges.setActive(mayRun, resume: resume)
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        isForeground = UIApplication.shared.applicationState != .background
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                            queue: .main) { _ in
            PintivFailSafe.onMain(.config) { ConfigChangeSignal.shared.enteredBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                            queue: .main) { _ in
            PintivFailSafe.onMain(.config) { ConfigChangeSignal.shared.enteringForeground() }
        })
    }

    /// The app went to the background: the request held now is cancelled, and nothing is sent
    /// until it comes back.
    func enteredBackground() {
        isForeground = false
        update(resume: false)
    }

    /// The app is coming back: the config is fetched (or the foreground's own fetch is joined),
    /// then the signal waits with its version.
    func enteringForeground() {
        isForeground = true
        update(resume: true)
    }

    func resetForTests() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        isForeground = true
        network = { NetworkBridge.isUnitTestProcess ? nil : NetworkBridge.loadedNetwork }
    }
}
