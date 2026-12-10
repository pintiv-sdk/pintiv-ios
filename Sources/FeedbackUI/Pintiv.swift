@_exported import FeedbackCore
import FeedbackCoreObjC
import FeedbackNetwork
import UIKit

/// pintiv's public entry point.
///
/// Every member can be called from any thread. Settings are only stored: nothing runs, captures
/// or touches the network until feedback opens (`feedback(from:placement:)`, `open()`, or the
/// optional floating button).
///
/// **Screenshot prompt and shake.** When the project turns them on in pintiv, a banner offers
/// feedback after the person takes a screenshot (pintiv then takes its own masked capture; it
/// never reads the photo library), and shaking the device opens feedback. Until a screenshot or a
/// shake happens they cost nothing: one notification observer and a one-time shake hook on
/// `UIWindow`, added by `configure`.
///
/// **Sign-in for updates.** People can sign in from the composer ("Get updates on this") with the
/// methods the project turns on in pintiv. Email codes need nothing from the app. Google and
/// Apple come back to the app through the scheme of the project's return URL (for example
/// `com.example.app` for `com.example.app://pintiv-auth`), which pintiv's settings give the SDK:
/// they are offered only when the app registers that scheme as one of its URL types
/// (`CFBundleURLTypes` in its Info.plist). Otherwise only the email code is offered, and debug
/// builds log a warning. (The `PintivSignInCallbackScheme` Info.plist key is no longer read.)
public enum Pintiv {

    /// Stores the project's publishable key and the pintiv API to send to. No work, network or
    /// capture happens here, so it is safe to call from
    /// `application(_:didFinishLaunchingWithOptions:)`.
    ///
    /// - Parameters:
    ///   - projectKey: the project's publishable key, from a project on `apiHost`.
    ///   - apiHost: `.production` (`https://api.pintiv.com`, the default) or `.staging`
    ///     (`https://staging.api.pintiv.com`), for example staging for internal or TestFlight
    ///     builds and production for App Store builds (see `PintivAPIHost`). Works the same in
    ///     Debug and Release builds; no other host can be set.
    ///
    /// Sessions, the unsent draft and the cached project settings are kept per host: switching
    /// hosts closes feedback if it is open, drops the old host's draft and cached settings, and
    /// uses the new host's own sign-in session (none until the user signs in there). A session
    /// kept for the other host stays in the Keychain for when the app switches back, until
    /// `reset()`.
    ///
    /// - Parameter haptics: whether pintiv plays its few haptic moments (a pin dropping, the pin
    ///   landing, feedback sent, …). `true` by default; they also follow the system's haptics
    ///   setting by themselves.
    ///
    /// - Parameter usageAnalytics: whether the SDK sends pintiv anonymous counts of its feedback flow
    ///   (the events `onEvent` gets, with how long each step took and where feedback was left;
    ///   never text, screenshots, screen names or user IDs). `true` by default; pass `false` to send
    ///   none. See "What pintiv counts" in the SDK's docs.
    ///
    /// - Parameter diagnostics: whether the SDK tells pintiv when it hits an error of its own (the
    ///   SDK and iOS versions, the error's type and the part of pintiv it happened in; never a
    ///   message, nothing about the app, the device or the person), once per error (its type, the
    ///   part of pintiv and where pintiv caught it) per launch, at most 10 a launch. `true` by default; pass `false` to send none. Either way, such an error stays
    ///   inside pintiv: whatever pintiv shows closes and the floating button hides until the next
    ///   launch, instead of the app breaking. See "When pintiv itself hits an error" in the SDK's
    ///   docs.
    public static func configure(projectKey: String, apiHost: PintivAPIHost = .production, haptics: Bool = true,
                                 usageAnalytics: Bool = true, diagnostics: Bool = true) {
        PintivFailSafe.setDiagnostics(diagnostics)
        PintivFailSafe.run(.start) {
            configureGuarded(projectKey: projectKey, apiHost: apiHost, haptics: haptics, usageAnalytics: usageAnalytics,
                             diagnostics: diagnostics)
        }
    }

    private static func configureGuarded(projectKey: String, apiHost: PintivAPIHost, haptics: Bool,
                                         usageAnalytics: Bool, diagnostics: Bool) {
        let key = PintivLimits.clampedKey(projectKey)
        var switched = false
        // Another project or host: the usage events waiting were the old one's, and go before the
        // new key is stored (a send then never carries them with it).
        let before = PintivStore.shared.snapshot
        if before.projectKey != nil, before.projectKey != key || before.apiHost != apiHost {
            UsageAnalytics.projectChanged()
        }
        PintivStore.shared.update {
            switched = $0.projectKey != key || $0.apiHost != apiHost
            $0.projectKey = key
            $0.apiHost = apiHost
            $0.haptics = haptics
            $0.usageAnalytics = usageAnalytics
            $0.diagnostics = diagnostics
        }
        UsageAnalytics.settingsChanged()
        // Another project or host: the old one's thumbnails go, even with My feedback closed.
        if switched { PintivFailSafe.onMain(.start) { MyFeedbackThumbnails.shared.clear(); MyFeedbackThumbnails.pinImages.clear() } }
        // The screenshot prompt and shake listen from here: one observer and a one-time hook,
        // which do nothing until a screenshot or a shake (see `FeedbackTriggers`).
        PintivFailSafe.onMain(.start) { FeedbackTriggers.shared.refresh() }
        // The intro tour: its small saved state is read off the main thread and this launch
        // counted as a visit (no network; see `TourCoordinator`). On the main queue's next turn,
        // so configure itself only stores settings.
        DispatchQueue.main.async { PintivFailSafe.onMain(.start) { TourCoordinator.shared.start() } }
        // Reports saved offline: on the main queue's next turn, a look at the outbox's folder off
        // the main thread, and a send only when something waits (see `OutboxCoordinator`).
        DispatchQueue.main.async { PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.start() } }
        // A floating button shown before `configure` had no project to take kept Branding from: it
        // takes it now, on the main queue's next turn (once the host below is applied). Nothing
        // without the button.
        DispatchQueue.main.async { PintivFailSafe.onMain(.button) { FloatingButtonController.shared.applyTheme() } }
        // My feedback's list and similar feedback belong to one project: another key (on the same
        // host too) drops them.
        PintivFailSafe.onMain(.start) {
            EntryCoordinator.shared.dropMyFeedbackIfProjectChanged()
            FeedbackSession.shared.composer?.dropSimilarIfProjectChanged()
        }
        // Only stored until the networking exists (it reads the host when it's made, on the first
        // open): nothing is set up at launch.
        guard NetworkBridge.applyConfiguredHost() else { return }
        PintivUILog.debug("api host changed")
        PintivFailSafe.onMain(.start) {
            // A composer open on the old host can't send there any more: it closes, as on reset.
            // "Go to the screen" goes first, so its pin doesn't come back (and count a hint) for
            // the moment before it is removed.
            EntryCoordinator.shared.tearDown()
            FeedbackSession.shared.close(.dropped)
            FeedbackSession.shared.forgetKeptDraft()
        }
    }

    /// The pintiv API the SDK sends to, as last given to `configure(projectKey:apiHost:)`
    /// (`.production` until then).
    public static var apiHost: PintivAPIHost {
        PintivFailSafe.value(.start, fallback: .production) { PintivStore.shared.read(\.apiHost) }
    }

    /// Whether feedback can open. When false, `open()` does nothing and the floating button is
    /// hidden. Defaults to true.
    public static var isEnabled: Bool {
        get { PintivFailSafe.value(.start, fallback: false) { PintivStore.shared.read(\.isEnabled) } }
        set { PintivFailSafe.run(.start) { setEnabled(newValue) } }
    }

    private static func setEnabled(_ newValue: Bool) {
        PintivStore.shared.update { $0.isEnabled = newValue }
        // Off: the usage events waiting are dropped, and none are queued until it's on again.
        UsageAnalytics.settingsChanged()
        PintivFailSafe.onMain(.start) {
            // Turned off: the chooser, its Safari view or its pin go too.
            if !newValue { EntryCoordinator.shared.tearDown() }
            // Off: no screenshot banner or shake either (the banner goes).
            FeedbackTriggers.shared.refresh()
            FloatingButtonController.shared.refresh()
        }
    }

    /// Whether the floating feedback button shows (56 pt, draggable, snaps to the nearest edge,
    /// hidden on excluded screens). Off by default.
    public static var showsFloatingButton: Bool {
        get { PintivFailSafe.value(.start, fallback: false) { PintivStore.shared.read(\.showsFloatingButton) } }
        set {
            PintivFailSafe.run(.start) {
                PintivStore.shared.update { $0.showsFloatingButton = newValue }
                PintivFailSafe.onMain(.button) { FloatingButtonController.shared.refresh() }
            }
        }
    }

    /// Names the screen on show, for excluding screens.
    /// Pass nil when no named screen is on show. Names are cut to 100 characters.
    public static func setScreen(_ name: String?) {
        PintivFailSafe.run(.start) {
            PintivStore.shared.update { $0.screen = name.map(PintivLimits.clampedScreenName) }
            PintivFailSafe.onMain(.button) { FloatingButtonController.shared.refresh() }
        }
    }

    /// Screens where pintiv never takes a screenshot: feedback opened on one goes straight to the
    /// text-only sheet, and the floating button hides there. Replaces the previous list. At most
    /// 100 names are kept (the last ones given); names are cut to 100 characters.
    public static func excludeScreens(_ names: [String]) {
        PintivFailSafe.run(.start) {
            let kept = Set(names.suffix(PintivLimits.maxExcludedScreens).map(PintivLimits.clampedScreenName))
            PintivStore.shared.update { $0.excludedScreens = kept }
            PintivFailSafe.onMain(.button) { FloatingButtonController.shared.refresh() }
        }
    }

    /// Sets the colors of pintiv's UI. Takes effect the next time feedback opens.
    public static func setTheme(_ theme: PintivTheme) {
        PintivFailSafe.run(.start) {
            PintivStore.shared.update { $0.theme = theme }
            PintivFailSafe.onMain(.button) { FloatingButtonController.shared.applyTheme() }
        }
    }

    /// Sets the handler for pintiv's events (counts only: they carry no personal data). Replaces
    /// the previous handler; pass nil to remove it. Called on the main thread.
    public static func onEvent(_ handler: (@MainActor (PintivEvent) -> Void)?) {
        PintivFailSafe.run(.start) { PintivStore.shared.setEventHandler(handler) }
    }

    /// Sets a second handler for pintiv's events, called with each event's properties (counts
    /// only, see `PintivEventProperties`; empty for events that have none). Every event goes to
    /// it, right after the `onEvent(_:)` handler, which is unchanged. Replaces the previous
    /// handler; pass nil to remove it. Called on the main thread.
    public static func onEventWithProperties(_ handler: (@MainActor (PintivEvent, PintivEventProperties) -> Void)?) {
        PintivFailSafe.run(.start) { PintivStore.shared.setEventPropertiesHandler(handler) }
    }

    /// The one call for every Send feedback button in the app: what it does is set in pintiv's
    /// dashboard (Settings › General › Send feedback buttons), and the app picks changes up the
    /// next time feedback opens, with no app update.
    ///
    /// - Parameters:
    ///   - from: the app's button. The pin's flight (to the screen they want) or pin mode's tint
    ///     (on the screen they're on) starts from that view; without it, they start from their
    ///     usual places.
    ///   - placement: the button's name, for example `"settings"` or `"tab_bar"`, so the
    ///     dashboard can set it apart from the default. 1 to 40 letters, digits, `_`, `-` or `.`.
    ///     Nil: the button follows the default. A name outside those rules is ignored (the button
    ///     follows the default; debug builds log a warning). Names aren't personal data: never
    ///     put a user's name, email or ID in one.
    ///
    /// What the dashboard sets, for the default and for each named button:
    /// - **Where is the button?** "On the screens people comment on" (`here`): the pin drops on
    ///   the screen they're on, right away (as `pinHere(from:)`). "In a menu, tab bar or
    ///   settings" (`out`): pintiv's pin follows them to the screen they want, and they tap it
    ///   there (as `pointOut(from:)`).
    /// - **Ask first:** a short sheet first: "Point at the app" then does what "where" says, and,
    ///   when the project has one, "Open your ideas board" opens the ideas board.
    ///
    /// The first open with a placement name and the project's production key (never a sandbox
    /// key) lists the button in the dashboard: the config request the open makes anyway carries
    /// the name (`X-Pintiv-Placement`), never an extra request. pintiv's floating button and shake
    /// always point at the screen the person is on.
    /// With a pintiv server that predates these settings, every button does what the project's
    /// "Send feedback button" setting says, as `open()` did.
    ///
    /// The same rules as every entry: each call asks for the project's settings again (600 ms at
    /// most; 3 seconds the first time), and nothing happens when `isEnabled` is false, the
    /// project turned feedback off, or feedback is already open. While pintiv's pin waits for
    /// the person to pick a screen, a button set to `here` (or to Ask first) acts as a tap on
    /// that pin, and one set to `out` does nothing. For a button that doesn't ask first, with pins
    /// off for the project (or on a screen excluded from screenshots, for `here`), the screen on
    /// show is captured at once.
    /// Callable from any thread. Never throws.
    public static func feedback(from: UIView? = nil, placement: String? = nil) {
        PintivFailSafe.run(.open) {
            if placement != nil, ButtonPlacement.validName(placement) == nil {
                PintivUILog.debug("feedback: placement name ignored (1 to 40 letters, digits, _, - or . only); "
                    + "the button follows the default")
            }
            let view = WeakView(from)
            PintivFailSafe.onMain(.open) {
                FeedbackSession.shared.open(.feedback(placement: placement,
                                                      origin: FeedbackOpenRequest.screenFrame(of: view.view)))
            }
        }
    }

    /// `feedback()` with no button and no placement: the dashboard's default for Send feedback
    /// buttons decides what happens. Does nothing when `isEnabled` is false or feedback is
    /// already open. Never throws; when there is no screenshot, the text-only sheet opens instead.
    ///
    /// Every call asks pintiv for the project's settings again, so a change made in the dashboard
    /// shows now: it waits 600 ms at most for them, then opens with the ones it has (newer ones
    /// that come later are the next open's). The first call, with none yet, waits 3 seconds at
    /// most. When the project turned feedback off, nothing opens. The requests are bounded (none
    /// within 5 seconds of the last, 60 an hour at most): past them, an open uses what it has.
    public static func open() {
        PintivFailSafe.run(.open) {
            PintivFailSafe.onMain(.open) { FeedbackSession.shared.open() }
        }
    }

    /// Fixed: use `feedback(from:placement:)` to let the dashboard decide. Still supported, and
    /// unchanged: it always does this, whatever the dashboard's Send feedback buttons say.
    ///
    /// Opens "Go to the screen" straight away, with no sheet: pintiv's pin waits over the app,
    /// with its hint, until the person taps it on the screen they want (or ends it with its ×).
    /// For an app's own "Point out something" button; pintiv draws nothing for the button itself.
    ///
    /// - Parameter from: the app's button. The pin flies from that view's center, at its size, to
    ///   its spot (the side and height it was last left at, else bottom right); without it (or
    ///   with Reduce Motion on), the pin fades in at its spot.
    ///
    /// The same rules as `open()`: each call asks for the project's settings again (600 ms at
    /// most; 3 seconds the first time), and nothing happens when `isEnabled` is false, the
    /// project turned feedback off, or feedback is already open. While "Go to the screen" is open
    /// this does nothing. When the project has pins off (and before `configure`, when there are no
    /// project settings to turn them on), it does exactly what `open()` does. Never throws.
    public static func pointOut(from: UIView? = nil) {
        PintivFailSafe.run(.open) {
            let view = WeakView(from)
            PintivFailSafe.onMain(.open) {
                FeedbackSession.shared.open(FeedbackOpenRequest(entry: .pointOut,
                                                                origin: FeedbackOpenRequest.screenFrame(of: view.view)))
            }
        }
    }

    /// Fixed: use `feedback(from:placement:)` to let the dashboard decide. Still supported, and
    /// unchanged: it always does this, whatever the dashboard's Send feedback buttons say.
    ///
    /// Opens pin mode on the screen on show straight away, with no sheet and no pintiv pin: the
    /// screen freezes and "Tap anywhere to leave feedback" shows until the first tap, which drops
    /// the pin. For an app's own "Pin this screen" button; pintiv draws nothing for the button
    /// itself.
    ///
    /// - Parameter from: the app's button. Pin mode's tint and border spread from its center, and
    ///   the prompt points at it (under it in the window's top half, above it in the bottom half);
    ///   without it, they spread from the window's middle and the prompt sits at the bottom. With
    ///   Reduce Motion on, pin mode fades in.
    ///
    /// The same rules as `open()`: each call asks for the project's settings again (600 ms at
    /// most; 3 seconds the first time), and nothing happens when `isEnabled` is false, the
    /// project turned feedback off, or feedback is already open. While "Go to the screen"'s pin
    /// waits, this acts as a tap on that pin. When the project has pins off (and before
    /// `configure`, when there are no project settings to turn them on), or on a screen excluded
    /// from screenshots, it does exactly what `open()` does. The screenshot is the screen as it was, never with pintiv's tint or prompt.
    /// Never throws.
    public static func pinHere(from: UIView? = nil) {
        PintivFailSafe.run(.open) {
            let view = WeakView(from)
            PintivFailSafe.onMain(.open) {
                FeedbackSession.shared.open(FeedbackOpenRequest(entry: .pinHere,
                                                                origin: FeedbackOpenRequest.screenFrame(of: view.view)))
            }
        }
    }

    /// Holds the app's button weakly until the main thread reads its frame.
    private final class WeakView: @unchecked Sendable {
        weak var view: UIView?
        init(_ view: UIView?) { self.view = view }
    }

    /// Identifies the app's signed-in user with a token your backend made for them (an HS256 JWT
    /// signed with one of the project's identity secrets, living an hour at most), so their
    /// feedback is marked verified. Sent with each submission. Pass nil when the user signs out.
    /// Kept in memory only; a value that isn't a JWT is ignored.
    public static func identify(token: String?) {
        PintivFailSafe.run(.identity) {
            guard NetworkBridge.network.identify(token: token) else { return }
            // Another person (or none): an open composer stops showing the last one's updates.
            PintivFailSafe.onMain(.identity) {
                NotificationCenter.default.post(name: ComposerModel.identityChanged, object: nil)
            }
        }
    }

    /// Context about the app's state, as string keys and values (for example a plan or a feature
    /// flag). Replaces the previous context. Sent with each submission (`meta.context`) and shown
    /// to the app's team with the feedback. A pair with an empty key, a key or value over 100
    /// characters (Unicode code points) or a NUL character is dropped, and at most 20 pairs are
    /// kept (the first keys in sorted order); silently, never an error. Kept in memory only.
    /// Put no secrets or personal data in it.
    public static func setContext(_ context: [String: String]) {
        PintivFailSafe.run(.identity) { NetworkBridge.network.identity.setContext(context) }
    }

    /// Forgets the user: clears the identity token, the context, the end-user session (also
    /// revoked on pintiv's side) and any unsent draft, and gives the installation a new random
    /// install ID for the host in use (the old one is discarded), so the next user's feedback
    /// can't be linked to this user's. Each host (`apiHost`) has its own install ID; another
    /// host's isn't changed. Call it when the user signs out of the app.
    public static func reset() {
        PintivFailSafe.run(.identity) { resetGuarded() }
    }

    private static func resetGuarded() {
        // Each step guarded on its own: one that fails never keeps the user from being forgotten.
        // The usage events waiting go first, before the install ID changes.
        PintivFailSafe.run(.identity) { UsageAnalytics.reset() }
        PintivFailSafe.run(.identity) { NetworkBridge.network.reset() }
        PintivFailSafe.onMain(.identity) {
            // An open composer's draft is gone: it closes (a send running is cancelled above).
            // "Go to the screen" goes first, so its pin doesn't come back before it is removed.
            EntryCoordinator.shared.tearDown()
            FeedbackSession.shared.close(.dropped)
            FeedbackSession.shared.forgetKeptDraft()
            // A pins `feature_off` answer is forgotten: the next open asks again.
            PinsSessionState.shared.clearFeatureOff()
            MyFeedbackSessionState.shared.clear()
            MyFeedbackThumbnails.shared.clear()
            MyFeedbackThumbnails.pinImages.clear()
            // A screenshot banner goes, and a decision still waiting for the config is dropped.
            FeedbackTriggers.shared.reset()
            // The intro tour starts over: no visits, no tips seen.
            TourCoordinator.shared.reset()
            #if DEBUG
            // The debug stub's own network (its saved reports and key) is reset too.
            let outboxNetwork = OutboxCoordinator.shared.network()
            if outboxNetwork !== NetworkBridge.network { outboxNetwork.reset() }
            #endif
        }
    }

    /// The intro tour, built in: tips in pintiv's dark bubble that show once per
    /// install, each counted (`tourTipShown`, `tourTipDone`, `tourSkipped`), never its text.
    /// `Pintiv.tour.anchor(_:)` gives the app's own Send feedback row for the first tip;
    /// `Pintiv.tour.show()` shows the pin mode tips again. The project's `tour` setting turns
    /// them off. `reset()` starts the tour over.
    public static var tour: PintivTour { PintivTour() }

    #if DEBUG
    /// Debug builds only: points the SDK at another pintiv API, for example a local server at
    /// `http://127.0.0.1:8080` (plain HTTP is accepted for 127.0.0.1 and localhost only; any
    /// other address must be HTTPS). Nil goes back to the pintiv host given to
    /// `configure(projectKey:apiHost:)` (production by default). Returns false, changing nothing,
    /// for an address that isn't allowed. Not in Release builds: there, `apiHost` is the only way
    /// to pick a host.
    @_spi(PintivDebug)
    @discardableResult
    public static func setAPIBaseURL(_ url: URL?) -> Bool {
        PintivFailSafe.value(.start, fallback: false) {
            let before = NetworkBridge.network.currentBase
            let accepted = NetworkBridge.network.setBaseURL(url)
            if NetworkBridge.network.currentBase != before {
                PintivFailSafe.onMain(.start) { MyFeedbackThumbnails.shared.clear(); MyFeedbackThumbnails.pinImages.clear() }
            }
            return accepted
        }
    }
    #endif
}

/// Connects FeedbackNetwork to the public API: the project key and the API host come from
/// `configure`, and its events go to the host's `onEvent` handler on the main thread.
enum NetworkBridge {
    /// Whether this process runs XCTest's unit tests: then the live config requests (an open's
    /// fresh config, the foreground's) are left to the tests' own seams.
    static let isUnitTestProcess = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static let network: PintivNetwork = {
        let network = PintivNetwork.shared
        network.setProjectKeyProvider { PintivStore.shared.read(\.projectKey) }
        network.setBuildKindProvider { currentBuildKind }
        network.setEventSink(eventSink)
        network.setOutboxEventSink(OutboxEvents.sink)
        loadState.pintivLocked {
            network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
            loadState.isLoaded = true
        }
        return network
    }()

    private static let loadState = LoadState()

    /// The network's current base when the network has been made; nil before (nothing is made).
    static var loadedBase: APIBase? {
        loadState.pintivLocked { loadState.isLoaded ? network.currentBase : nil }
    }

    /// The network's events: to the app's handler, on the main thread.
    static let eventSink: @Sendable (NetworkEvent) -> Void = { event in
        PintivMain.run {
            if let mapped = PintivEvent(event) { PintivStore.shared.emit(mapped) }
        }
    }

    /// `X-Pintiv-Build`, by the rule that decides who's a tester (`PinsGate`): a Debug build, a
    /// TestFlight install, or the staging host (internal), in that order; otherwise `store`.
    /// Reads constants and one setting, so it is cheap on any thread.
    static var currentBuildKind: BuildKind {
        buildKind(PinsGate.currentEnvironment)
    }

    static func buildKind(_ environment: PinsGate.Environment) -> BuildKind {
        BuildKind.detect(isDebugBuild: environment.isDebugBuild, isTestFlight: environment.isTestFlight,
                         isInternalBuild: environment.isInternalBuild)
    }

    /// Gives the network the host `configure` stored, when the network exists already (otherwise
    /// it reads the host when it is made). Returns whether the network's host changed. Reads the
    /// stored host under the same lock as the network's creation, so whatever the order of a
    /// `configure` and the first use, the network ends up on the last host stored.
    @discardableResult
    static func applyConfiguredHost() -> Bool {
        loadState.pintivLocked {
            guard loadState.isLoaded else { return false }
            return network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
        }
    }

    private final class LoadState: @unchecked Sendable {
        private let lock = NSLock()
        /// Guarded by `lock`.
        var isLoaded = false

        func pintivLocked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }
}

/// pintiv's events. Counts only: no screenshot, text, user or device data. New events are added
/// as pintiv grows, so a `switch` over them should have a `default` case.
public enum PintivEvent: String, Sendable, CaseIterable {
    /// The overlay opened (with a screenshot or text-only).
    case opened
    /// A pin was placed on the screenshot (moving it doesn't count again).
    case pinPlaced
    /// The user cancelled; the overlay closed and the screenshot was freed.
    case cancelled
    /// A submission reached pintiv (the server answered with success).
    case submitted
    /// A submission failed after its retries, or was refused.
    case submitFailed
    /// A submission is being tried again (once per retry).
    case retried
    /// A sign-in started (an email code requested, or Google or Apple opened).
    case signInStarted
    /// The user signed in.
    case signInCompleted
    /// A sign-in step failed or was cancelled.
    case signInFailed
    /// The composer showed (with a screenshot or text-only; once per session).
    case composerShown
    /// A feedback type chip was chosen.
    case typeChosen
    /// The screenshot review opened.
    case reviewOpened
    /// The user hid an area of the screenshot (once per area).
    case areaHidden
    /// The user removed the screenshot from their feedback.
    case screenshotRemoved
    /// Send was tapped.
    case sendTapped
    /// No longer sent: the comment sheet's "Try again" after a failed send is gone.
    case tryAgainTapped
    /// Feedback reopened with the unsent draft from before.
    case draftRestored
    /// The sign-in sheet ("Get updates on this") showed.
    case signInShown
    /// The sign-in sheet was left without signing in ("Not now").
    case signInSkipped
    /// The chooser sheet showed (the project lets people choose).
    case chooserShown
    /// A capture option ("Point at the app") was chosen in the chooser.
    case chooserCaptureChosen
    /// A link option (the ideas board) was chosen and opened in a Safari view.
    case chooserLinkOpened
    /// The chooser was closed without a choice (Close, a tap outside, or a swipe down).
    case chooserDismissed
    /// pintiv's pin showed over the app, waiting for the person to pick a screen.
    case pickScreenShown
    /// "Go to the screen" ended: its × was tapped (the only way the person ends it). Property:
    /// `sent`, the feedback sent while it was open.
    case pickScreenCancelled
    /// The hint above the waiting pin showed ("1. Navigate to the screen…"): when the state
    /// opens, and when the pin comes back before anything was sent.
    case pickScreenHintShown
    /// The waiting pin was dragged (or moved with VoiceOver) to a side (property: `side`,
    /// `"left"` or `"right"`).
    case launcherMoved
    /// Pin mode showed the pins already left on this screen (properties: `count`, and how each
    /// was placed: `anchored`, `byScroll`, `byScreen`, `offscreen`).
    case pinsShown
    /// A pin's thread opened (tapping the pin or its edge marker).
    case pinOpened
    /// ‹ or › stepped to another pin.
    case pinsStepped
    /// A pin was upvoted.
    case pinUpvoted
    /// A pin's upvote was taken back.
    case pinUnupvoted
    /// A reply was sent in a pin's thread (the server answered with success).
    case pinReplySent
    /// Mine | All was switched (property: `scope`).
    case pinsScopeChanged
    /// The filters were applied ("Show N pins"; property: `count`, as the filter button's badge).
    case pinsFiltersApplied
    /// The drawing tools opened in pin mode (the pencil).
    case toolboxOpened
    /// The drawing tools folded back to the pencil (×); the drawings stay.
    case toolboxClosed
    /// A drawing mark was finished (property: `tool`: `arrow`, `box`, `pen`, `highlight` or `hide`).
    case drawToolUsed
    /// The last drawing mark was undone.
    case drawUndone
    /// Similar feedback showed in the comment sheet (property: `count`, the items shown).
    case similarShown
    /// A similar item was upvoted from the comment sheet.
    case similarUpvoted
    /// My feedback opened (from the chooser).
    case myFeedbackOpened
    /// An item in My feedback was opened (its thread).
    case myFeedbackItemOpened
    /// The banner offering feedback after a system screenshot showed.
    case screenshotPromptShown
    /// The screenshot banner was tapped: feedback opens with pintiv's own masked capture.
    case screenshotPromptAccepted
    /// The screenshot banner went away without a tap (its ✕ or its 6 seconds).
    case screenshotPromptDismissed
    /// Shaking the device opened feedback.
    case shakeOpened
    /// "Powered by pintiv" was tapped (pintiv's site opened in Safari).
    case poweredByTapped
    /// No longer sent: the comment sheet that could be lowered to a bar is gone (the comment is
    /// written in the dock on the keyboard).
    case composerLowered
    /// No longer sent: the comment sheet that could be lowered to a bar is gone.
    case composerRestored
    /// No longer sent: the comment sheet that could be lowered to a bar is gone (the pin moves
    /// while the dock is open).
    case pinMovedBeforeSend
    /// × was tapped with something typed: "Discard this feedback?" showed.
    case feedbackDiscardAsked
    /// "Discard" was chosen: the feedback was dropped and the overlay closed.
    case feedbackDiscarded
    /// A drag in pin mode (before any pin) left the frozen screen for "Go to the screen", so the
    /// person can scroll first (or VoiceOver's "Scroll the app first").
    case pinModeLeftToScroll
    /// An intro tour tip showed (property: `tip`).
    case tourTipShown
    /// An intro tour tip was done: its button ("Got it"), or the step it asks for (property: `tip`).
    case tourTipDone
    /// "Skip tips" ended the pin mode tips (property: `tip`, the one it was on).
    case tourSkipped
    /// Send found no connection: the report (its screenshot already masked) was saved on the
    /// device, to send itself when the connection is back.
    case reportSavedOffline
    /// A report saved offline was sent (property: `waitSeconds`, how long it waited).
    case savedReportSent
    /// A report saved offline was discarded from My feedback.
    case savedReportDiscarded
    /// A report saved offline was deleted unsent, once per report (property: `reason`: `age`
    /// (7 days), `limit` (10 reports or 50 MB: the oldest went), `signOut` (`reset()` or signing
    /// out), `hostChange` or `refused` (the server refused it for good)).
    case savedReportExpired
    /// The comment field (the dock) opened for a new comment: after a pin, after the drawing's
    /// Next, or text only.
    case commentFieldOpened
    /// A comment from the field was sent, once Undo's time ran out (properties: `charsBucket`,
    /// `screenshot`, `imagesCount`, `drew`, `updates`; never the text).
    case commentSent
    /// Undo on the "Sent" toast took the comment back.
    case commentUndone
    /// The author edited their comment or reply. iOS has no edit yet: never sent for now.
    case commentEdited
    /// The author deleted their comment or reply. iOS has no delete yet: never sent for now.
    case commentDeleted
    /// A reaction was added in a pin's thread, once the server took it (property: `emoji`;
    /// 👍 is the upvote and also sends `pinUpvoted`).
    case reactionAdded
    /// A reaction was taken back in a pin's thread (property: `emoji`).
    case reactionRemoved
    /// A pin's thread opened (property: `from`: `pin_mode`).
    case threadOpened
    /// Images were attached to a comment or a reply (properties: `source`, always `picker` on
    /// iOS, and `count`, the images attached at once).
    case imageAttached
    /// An attached image was removed.
    case imageRemoved
    /// Images were refused: 3 are attached already.
    case imageLimitReached
    /// The screenshot's review opened from the comment field.
    case screenshotReviewed
    /// "Send without the screenshot?" showed.
    case screenshotRemoveAsked
    /// The screenshot was kept at that question (property: `via`: `keep`, or `hide_part`).
    case screenshotRemoveCancelled
    /// The Updates popover showed ("Updates go to …"), for a person the app identified whose
    /// update emails its identity covers. Never the email.
    case updatesPopoverShown
    /// Update emails were turned on or off for the feedback being written (properties: `on`,
    /// and `via`: `app` when the app's identity covers the person (the Updates popover and
    /// switch); `pintiv` when pintiv's own sign-in turned them on). Never the email or a name.
    case updatesToggled

    init?(_ event: NetworkEvent) {
        switch event {
        case .submitted: self = .submitted
        case .submitFailed: self = .submitFailed
        case .retried: self = .retried
        case .signInStarted: self = .signInStarted
        case .signInCompleted: self = .signInCompleted
        case .signInFailed: self = .signInFailed
        }
    }
}

/// What an event carries beyond its name, for `Pintiv.onEventWithProperties(_:)`. Counts only:
/// no screenshot, text, user or device data. A property an event doesn't have is nil.
public struct PintivEventProperties: Sendable, Equatable {
    /// `pinsShown`: the pins shown. `pinsFiltersApplied`: the filters that differ from their
    /// defaults (the running version, all time, every status and type), with Show: Mine as one,
    /// as the filter button's badge shows. `similarShown`: the similar items shown.
    public let count: Int?
    /// `pinsShown`: pins placed on what they point at.
    public let anchored: Int?
    /// `pinsShown`: pins placed by their scroll view's offset.
    public let byScroll: Int?
    /// `pinsShown`: pins placed at their screenshot position.
    public let byScreen: Int?
    /// `pinsShown`: pins shown as edge markers (their target is off screen).
    public let offscreen: Int?
    /// `pinsScopeChanged`: `"mine"` or `"all"`.
    public let scope: String?
    /// `drawToolUsed`: the tool (`arrow`, `box`, `pen`, `highlight` or `hide`).
    public let tool: String?
    /// `pickScreenCancelled`: the feedback sent while "Go to the screen" was open.
    public let sent: Int?
    /// `launcherMoved`: the side the pin snapped to, `"left"` or `"right"`.
    public let side: String?
    /// `opened` and `pickScreenShown`: how feedback was opened: `"open"` (`Pintiv.open()`,
    /// `Pintiv.feedback(from:placement:)` without a name, or the floating button), `"placement"`
    /// (`Pintiv.feedback(from:placement:)` with a valid name), `"point_out"`
    /// (`Pintiv.pointOut(from:)`), `"pin_here"` (`Pintiv.pinHere(from:)`), `"shake"` or
    /// `"screenshot_prompt"`.
    public let entry: String?
    /// `opened`: whether the app lets pintiv play haptics (`configure`'s `haptics`).
    public let haptics: Bool?
    /// `tourTipShown`, `tourTipDone` and `tourSkipped`: the tip (`where_to_find`,
    /// `where_to_find_text`, `tap`, `adjust` or `after_send`).
    public let tip: String?
    /// `savedReportSent`: the seconds the report waited on the device before it was sent.
    public let waitSeconds: Int?
    /// `savedReportExpired`: why the saved reports were deleted (`age`, `limit`, `signOut`,
    /// `hostChange` or `refused`).
    public let reason: String?
    /// `commentSent`: the comment's length in characters as a bucket (`1-19`, `20-49`, `50-99`,
    /// `100-199` or `200+`), never the text.
    public let charsBucket: String?
    /// `commentSent`: the screenshot `kept`, `removed`, or `none` (text only).
    public let screenshot: String?
    /// `commentSent`: the images attached (0 to 3).
    public let imagesCount: Int?
    /// `commentSent`: anything was drawn on the screenshot.
    public let drew: Bool?
    /// `commentSent`: the person gets updates (signed in, or covered by the app's identity with
    /// Updates left on).
    public let updates: Bool?
    /// `reactionAdded` and `reactionRemoved`: the reaction (`thumbs_up`, `eyes`, `heart`, `tada`
    /// or `joy`).
    public let emoji: String?
    /// `threadOpened`: `pin_mode`.
    public let from: String?
    /// `imageAttached`: how the images came (`picker` on iOS).
    public let source: String?
    /// `screenshotRemoveCancelled`: `keep` or `hide_part`. `updatesToggled`: `app` (the app's
    /// identity covers the person's updates) or `pintiv` (pintiv's own sign-in).
    public let via: String?
    /// `updatesToggled`: whether update emails are now on for the feedback being written.
    public let on: Bool?
    /// `placement_named`, on the open's events (`opened`, `chooserShown` and `pickScreenShown`):
    /// whether the open came from `Pintiv.feedback(from:placement:)` with a valid placement name.
    /// Never the name. For the app's handlers only: pintiv's anonymous usage counts don't carry it.
    public let placementNamed: Bool?

    /// No properties.
    public static let none = PintivEventProperties()

    init(count: Int? = nil, anchored: Int? = nil, byScroll: Int? = nil, byScreen: Int? = nil,
         offscreen: Int? = nil, scope: String? = nil, tool: String? = nil, sent: Int? = nil, side: String? = nil,
         entry: String? = nil, haptics: Bool? = nil, tip: String? = nil, waitSeconds: Int? = nil,
         reason: String? = nil, charsBucket: String? = nil, screenshot: String? = nil, imagesCount: Int? = nil,
         drew: Bool? = nil, updates: Bool? = nil, emoji: String? = nil, from: String? = nil,
         source: String? = nil, via: String? = nil, placementNamed: Bool? = nil, on: Bool? = nil) {
        self.on = on
        self.charsBucket = charsBucket
        self.screenshot = screenshot
        self.imagesCount = imagesCount
        self.drew = drew
        self.updates = updates
        self.emoji = emoji
        self.from = from
        self.source = source
        self.via = via
        self.count = count
        self.anchored = anchored
        self.byScroll = byScroll
        self.byScreen = byScreen
        self.offscreen = offscreen
        self.scope = scope
        self.tool = tool
        self.sent = sent
        self.side = side
        self.entry = entry
        self.haptics = haptics
        self.tip = tip
        self.waitSeconds = waitSeconds
        self.reason = reason
        self.placementNamed = placementNamed
    }
}

/// Caps on what the SDK stores.
enum PintivLimits {
    static let maxScreenNameLength = 100
    static let maxExcludedScreens = 100
    static let maxKeyLength = 200

    static func clampedScreenName(_ name: String) -> String { String(name.prefix(maxScreenNameLength)) }
    static func clampedKey(_ key: String) -> String { String(key.prefix(maxKeyLength)) }
}

/// Runs work on the main thread: at once when already there, otherwise asynchronously.
enum PintivMain {
    static func run(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
        }
    }
}

/// The stored settings, behind a lock so any thread can read and write them.
final class PintivStore: @unchecked Sendable {
    struct Settings {
        var projectKey: String?
        var isEnabled = true
        var showsFloatingButton = false
        var screen: String?
        var excludedScreens: Set<String> = []
        var theme = PintivTheme.default
        var apiHost = PintivAPIHost.production
        /// `configure`'s `haptics`: whether pintiv plays haptic feedback.
        var haptics = true
        /// `configure`'s `usageAnalytics`: whether the SDK sends pintiv anonymous usage counts.
        var usageAnalytics = true
        /// `configure`'s `diagnostics`: whether the SDK reports its own errors to pintiv.
        var diagnostics = true

        /// Whether the screen on show is excluded from capture.
        var isCurrentScreenExcluded: Bool {
            guard let screen else { return false }
            return excludedScreens.contains(screen)
        }
    }

    static let shared = PintivStore()

    private let lock = NSLock()
    private var settings = Settings()
    private var eventHandler: (@MainActor (PintivEvent) -> Void)?
    private var eventPropertiesHandler: (@MainActor (PintivEvent, PintivEventProperties) -> Void)?

    func read<T>(_ keyPath: KeyPath<Settings, T>) -> T {
        lock.lock()
        defer { lock.unlock() }
        return settings[keyPath: keyPath]
    }

    var snapshot: Settings {
        lock.lock()
        defer { lock.unlock() }
        return settings
    }

    func update(_ change: (inout Settings) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&settings)
    }

    func setEventHandler(_ handler: (@MainActor (PintivEvent) -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        eventHandler = handler
    }

    func setEventPropertiesHandler(_ handler: (@MainActor (PintivEvent, PintivEventProperties) -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        eventPropertiesHandler = handler
    }

    /// Sends an event to the host's handlers, on the main thread: `onEvent`'s, then
    /// `onEventWithProperties`'s with `properties`.
    @MainActor
    func emit(_ event: PintivEvent, properties: PintivEventProperties = .none) {
        lock.lock()
        let handler = eventHandler
        let propertiesHandler = eventPropertiesHandler
        lock.unlock()
        PintivUILog.debug("event \(event.rawValue)")
        // Queued for pintiv's anonymous usage counts (unless the app opted out), before the app's
        // handlers run, so the flow's state is the event's.
        UsageAnalytics.shared.record(event, properties)
        // The app's own code: an exception it raises is the app's, and passes through pintiv's
        // guards (`PintivFailSafe`) to the app, as it would without them.
        guard handler != nil || propertiesHandler != nil else { return }
        PNTVPerformHostCode {
            handler?(event)
            propertiesHandler?(event, properties)
        }
    }

    /// Back to defaults. For tests.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        settings = Settings()
        eventHandler = nil
        eventPropertiesHandler = nil
    }
}

/// Debug-only logging: events, states and counts, never image content or user data.
enum PintivUILog {
    static func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        NSLog("[pintiv] %@", message())
        #endif
    }
}
