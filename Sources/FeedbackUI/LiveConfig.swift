import FeedbackNetwork
import UIKit

// A change made in the dashboard shows in the app with the next config the SDK fetches: whatever
// config the SDK holds, everything of pintiv's on screen shows it. Each config the network fetches
// (an open's, the launch's, the foreground's, the tour's) comes here; when it changes
// anything visible, what shows is restyled now: the floating button, the intro tour's tip, and an
// open overlay (pin mode's controls, pins and thread, the comment sheet). Colors crossfade in
// 0.2 s (none with Reduce Motion). Main thread; a comparison of a few values per fetched config.

@MainActor
final class LiveConfig {
    static let shared = LiveConfig()

    /// How long a color change crossfades (none with Reduce Motion).
    static let crossfade: TimeInterval = 0.2

    /// What on screen follows the config: when none of it changed, a fetched config restyles
    /// nothing.
    struct Look: Equatable, Sendable {
        var enabled: Bool
        var branding: BrandingConfig
        var poweredBy: Bool
        var buttons: ButtonsConfig?
        var display: DisplayConfig?
        var statuses: [PinStatus]
        var tour: TourConfig
        var features: FeatureLevels
        var pins: PinsFeature

        init(_ config: RemoteConfig) {
            enabled = config.enabled
            branding = config.branding
            poweredBy = config.poweredBy
            buttons = config.buttons
            display = config.display
            statuses = config.statuses
            tour = config.tour
            features = config.features
            pins = config.pins
        }
    }

    /// The look last applied, and its scope (project and API).
    private var applied: (scope: String, look: Look)?
    /// The launch's request was made (once a process).
    private(set) var launchRefreshed = false
    /// How many fetched configs restyled what shows. For tests.
    private(set) var restylesForTests = 0

    /// Asks for the config now, off the main thread (`PintivNetwork.refreshConfig(kind:)`). Tests
    /// replace it.
    var fetch: @MainActor (ConfigFetchKind) -> Void = { LiveConfig.liveFetch($0) }
    /// What a changed look restyles. Tests replace it.
    var restyle: @MainActor (_ changed: Look, _ before: Look?) -> Void = { look, before in
        LiveConfig.liveRestyle(look, before: before)
    }

    // MARK: Fetched configs

    /// The network's config observer (any thread): `config`, fetched for `scope`, replaced the copy.
    nonisolated static func configFetched(_ config: RemoteConfig, scope: String) {
        let look = Look(config)
        PintivFailSafe.onMain(.config) {
            LiveConfig.shared.fetched(look, scope: scope)
            // The first config of a launch (the network exists from here): the change signal may
            // start, when the config allows it.
            ConfigChangeSignal.shared.settingsChanged()
        }
    }

    /// Connects `network`'s config observer here, keeping App Review's and "Is this fixed for
    /// you?"'s (the app's network, and the debug stub's).
    nonisolated static func observe(_ network: PintivNetwork) {
        network.setConfigObserver { [weak network] config, scope in
            guard let network else { return }
            BuildReviewRecorder.configFetched(config, scope: scope, network: network, buildKind: network.buildKind)
            // "Is this fixed for you?": an ask in any config fetched in this launch is held.
            FixAskCoordinator.configFetched(config, scope: scope, network: network)
            LiveConfig.configFetched(config, scope: scope)
        }
    }

    func fetched(_ look: Look, scope: String) {
        let before = applied?.scope == scope ? applied?.look : nil
        if before == look { return }
        applied = (scope, look)
        restylesForTests += 1
        restyle(look, before)
    }

    /// Everything on screen takes the config the SDK holds now (re-read: the newest, whichever
    /// answer called).
    static func liveRestyle(_ look: Look, before: Look?) {
        FloatingButtonController.shared.freshConfig(animated: true)
        TourCoordinator.shared.freshConfig(animated: true,
                                           tourChanged: before?.tour != look.tour || before?.enabled != look.enabled
                                               || before?.features != look.features)
        FeedbackSession.shared.freshConfig(animated: true)
        // The pick-a-screen pin waits outside feedback (the session isn't open then).
        EntryCoordinator.shared.freshConfig(animated: true)
    }

    // MARK: The moments

    /// Asks for the config now, whatever its `cacheSeconds`: the app came back to the foreground
    /// (`.moment`), or another ask (`.other`). Within the network's bounds (one request at a time;
    /// 5 s apart for a moment, 30 s for anything else). The answer, when it changes anything
    /// visible, restyles what shows.
    func refresh(_ kind: ConfigFetchKind = .moment) {
        fetch(kind)
    }

    /// The floating button shows: the first time in a process, the config is asked for (the
    /// launch's moment), after the button showed the last theme kept.
    func floatingButtonShown() {
        guard !launchRefreshed else { return }
        launchRefreshed = true
        refresh(.moment)
    }

    /// The live request: off the main thread (the bounds' check, the Keychain's identity token).
    /// Never from a unit-test process (the tests' own seams).
    static func liveFetch(_ kind: ConfigFetchKind) {
        guard !NetworkBridge.isUnitTestProcess else { return }
        let network = NetworkBridge.network
        Task.detached(priority: .utility) { network.refreshConfig(kind: kind) }
    }

    /// Whether a change is crossfaded (never with Reduce Motion).
    static var animates: Bool { !UIAccessibility.isReduceMotionEnabled }

    func resetForTests() {
        applied = nil
        launchRefreshed = false
        restylesForTests = 0
        fetch = { LiveConfig.liveFetch($0) }
        restyle = { look, before in LiveConfig.liveRestyle(look, before: before) }
    }
}
