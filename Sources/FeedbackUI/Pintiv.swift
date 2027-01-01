@_exported @_spi(PintivWrapper) import FeedbackCore
import FeedbackCoreObjC
import FeedbackNetwork
import UIKit

/// pintiv's public entry point.
///
/// Every member can be called from any thread. Settings are properties (`isEnabled`,
/// `showsFloatingButton`, `screen`, `excludedScreens`, `theme`, `context`); actions are methods.
/// Settings are only stored: nothing captures or asks for the project's settings until feedback
/// opens (`feedback(from:placement:)`, `open()`, or the optional floating button), with two
/// exceptions that start without an open: `configure` starts the wait before reports saved offline
/// in an earlier launch are sent (see `configure(projectKey:apiHost:haptics:usageAnalytics:diagnostics:)`), and the
/// intro tour fetches the project's settings once in the background for its first tip when the app
/// set no tour anchor (from the second visit; see `tour`). With that same wait (the app active for
/// 3 s), "Where people get stuck" starts: with `usageAnalytics` and `isEnabled` on, the project's
/// settings are asked for once a day in the background, and when they say `stuckSignals`, the
/// app's taps and screens are counted (counts only) and sent once a day.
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

    /// Stores the project's publishable key and the pintiv API to send to, and starts sending the
    /// reports saved offline earlier (when the connection was down), if any wait, once the app has
    /// been active for 3 seconds or feedback opens, whichever comes first. It is safe to call from
    /// `application(_:didFinishLaunchingWithOptions:)`: the call itself only stores settings and,
    /// on the main queue's next turn, arms that 3-second wait. `configure` reads no saved report and
    /// sends no request; after the wait, a look at the saved reports' folder runs off the main
    /// thread, and a request goes out only when a report waits (and `isEnabled` is true). No
    /// capture happens until feedback opens; the project's settings are asked for only by an open,
    /// by the intro tour's one background fetch for an app with no tour anchor (see `tour`), and
    /// once a day after that wait for "Where people get stuck" (with `usageAnalytics` and
    /// `isEnabled` on).
    ///
    /// - Parameters:
    ///   - projectKey: the project's publishable key, from a project on `apiHost`. Spaces and line
    ///     breaks around it are trimmed. Use the sandbox key (`pk_test_…`) in development builds
    ///     and the project's live key in App Store builds: a Release build given a sandbox key
    ///     logs a warning once per launch (never the key).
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
    ///   landing, feedback sent, …). On unless the app passed `false`: leaving it out (nil) keeps
    ///   what an earlier `configure` in this launch said. They also follow the system's haptics
    ///   setting by themselves.
    ///
    /// - Parameter usageAnalytics: whether the SDK sends pintiv anonymous counts of its feedback flow
    ///   (the events `onEventWithProperties` gets, with how long each step took and where feedback was left;
    ///   never text, screenshots, screen names or user IDs), and, when the project's plan includes
    ///   it, "Where people get stuck" (per screen name: rage taps, taps that do nothing and back and
    ///   forth, counts only). On unless the app passed `false`:
    ///   leaving it out (nil) keeps what an earlier `configure` in this launch said, so a second
    ///   `configure` never turns an opt-out back on. See "What pintiv counts" in the SDK's docs.
    ///
    /// - Parameter diagnostics: whether the SDK tells pintiv when it hits an error of its own (the
    ///   SDK and iOS versions, the error's type and the part of pintiv it happened in; never a
    ///   message, nothing about the app, the device or the person), once per error (its type, the
    ///   part of pintiv and where pintiv caught it) per launch, at most 10 a launch. On unless the
    ///   app passed `false` (nil keeps an earlier `configure`'s choice); pass `false` to send none. Either way, such an error stays
    ///   inside pintiv: whatever pintiv shows closes and the floating button hides until the next
    ///   launch, instead of the app breaking. See "When pintiv itself hits an error" in the SDK's
    ///   docs.
    public static func configure(projectKey: String, apiHost: PintivAPIHost = .production, haptics: Bool? = nil,
                                 usageAnalytics: Bool? = nil, diagnostics: Bool? = nil) {
        // First, so an error inside configure itself already follows an explicit choice.
        if let diagnostics { PintivFailSafe.setDiagnostics(diagnostics) }
        PintivFailSafe.run(.start) {
            configureGuarded(projectKey: projectKey, apiHost: apiHost, haptics: haptics, usageAnalytics: usageAnalytics,
                             diagnostics: diagnostics)
        }
    }

    /// One `configure` at a time: two calls on different threads each see the other's whole
    /// change, so they agree on whether the project or host changed (and only one drops the old
    /// project's usage events and thumbnails).
    private static let configureLock = NSLock()
    /// For tests: how many configures (after the first) dropped the old project's usage events,
    /// and how many found the project or host switched. Guarded by `configureLock`.
    static var configureUsageDropsForTests = 0
    static var configureSwitchesForTests = 0

    private static func configureGuarded(projectKey: String, apiHost: PintivAPIHost, haptics: Bool?,
                                         usageAnalytics: Bool?, diagnostics: Bool?) {
        let key = PintivLimits.clampedKey(projectKey)
        ProjectKeyCheck.warnIfSandboxKeyInRelease(key)
        // Another project or host: a comment still in its Undo seconds (its person was told
        // "Sent") is read with its sender now, before the key changes, and kept for them below.
        // Read outside the lock (it may read the install ID from the app's defaults).
        let earlier = PintivStore.shared.snapshot
        let held = earlier.projectKey != nil && (earlier.projectKey != key || earlier.apiHost != apiHost)
            ? NetworkBridge.loadedNetwork?.heldForSender() : nil
        let (switched, hadProject): (Bool, Bool) = configureLock.pintivLocked {
            // Another project or host: the usage events waiting were the old one's, and go before
            // the new key is stored (a send then never carries them with it).
            let before = PintivStore.shared.snapshot
            if before.projectKey != nil, before.projectKey != key || before.apiHost != apiHost {
                UsageAnalytics.projectChanged()
                configureUsageDropsForTests += 1
            }
            var switched = false
            var diagnosticsOn = true
            PintivStore.shared.update {
                switched = $0.projectKey != key || $0.apiHost != apiHost
                $0.projectKey = key
                $0.apiHost = apiHost
                // Left out: what an earlier configure said stays (true until one said false).
                if let haptics { $0.haptics = haptics }
                if let usageAnalytics { $0.usageAnalytics = usageAnalytics }
                if let diagnostics { $0.diagnostics = diagnostics }
                diagnosticsOn = $0.diagnostics
            }
            if switched, before.projectKey != nil { configureSwitchesForTests += 1 }
            // Applied in the same order as stored: a concurrent configure can't leave the error
            // reports or usage counts on after the app's opt-out.
            PintivFailSafe.setDiagnostics(diagnosticsOn)
            UsageAnalytics.settingsChanged()
            return (switched, before.projectKey != nil)
        }
        let stuckProjectChanged = switched && hadProject
        // "Where people get stuck": off (its unsent counts dropped) when usage counts are, or
        // for another project or API; otherwise nothing until the saved reports' look. After the
        // lock: on the main thread this runs at once, and no pintiv lock is held while the
        // session's code (and anything of the app's it reaches) runs.
        PintivFailSafe.onMain(.other) {
            if stuckProjectChanged {
                StuckSignalsCoordinator.shared.projectChanged()
                // The unsent comment was the old project's: never offered after a switch.
                // Its file is deleted off the main thread.
                NetworkBridge.network.discardDraft()
                FeedbackSession.shared.forgetKeptDraft()
            }
            StuckSignalsCoordinator.shared.settingsChanged()
        }
        if switched, hadProject {
            // Kept in the outbox under the project and person it was written for, then feedback
            // closes (as on reset): no comment field stays open with nowhere to save it.
            if let held { NetworkBridge.loadedNetwork?.keepHeldForSender(held) }
            PintivFailSafe.onMain(.start) {
                // My feedback's list of the old project is emptied first (tearing down alone would
                // only close it).
                EntryCoordinator.shared.dropMyFeedbackIfProjectChanged()
                EntryCoordinator.shared.tearDown()
                FeedbackSession.shared.close(.dropped)
                FeedbackSession.shared.forgetKeptDraft()
            }
        }
        // Another project or host: the old one's thumbnails go, even with My feedback closed.
        if switched { PintivFailSafe.onMain(.start) { MyFeedbackThumbnails.shared.clear(); MyFeedbackThumbnails.pinImages.clear() } }
        // And the last project's "Is this fixed for you?": never answered into another one.
        if switched { PintivFailSafe.onMain(.start) { FixAskCoordinator.shared.forget() } }
        // The screenshot prompt and shake listen from here: one observer and a one-time hook,
        // which do nothing until a screenshot or a shake (see `FeedbackTriggers`).
        PintivFailSafe.onMain(.start) { FeedbackTriggers.shared.refresh() }
        // The intro tour: its small saved state is read off the main thread and this launch
        // counted as a visit (no network; see `TourCoordinator`). On the main queue's next turn,
        // so configure itself only stores settings.
        DispatchQueue.main.async { PintivFailSafe.onMain(.start) { TourCoordinator.shared.start() } }
        // Reports saved offline: never looked for at launch. On the main queue's
        // next turn only a wait is armed (two notification observers and, with the app already
        // active, a 3 s timer); the folder is looked at, off the main thread, once the app has been
        // active 3 s or feedback opens (see `OutboxLaunchGate`).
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
    ///
    /// Kept in memory only: it is true again at every launch. An app that keeps a consent choice
    /// sets it before `configure` at each launch. Turned off, feedback that is open closes (a
    /// comment being written stays on the device, unsent, offered back the next time feedback
    /// opens), a tip of the intro tour on show goes, and nothing is uploaded: no feedback (saved
    /// feedback included), replies, edits, reactions, upvotes, similar-feedback lookups, usage
    /// counts or pintiv's own error reports. Safe from any thread.
    public static var isEnabled: Bool {
        get { PintivFailSafe.value(.start, fallback: false) { PintivStore.shared.read(\.isEnabled) } }
        set { PintivFailSafe.run(.start) { setEnabled(newValue) } }
    }

    private static func setEnabled(_ newValue: Bool) {
        var wasOn = true
        var configured = false
        PintivStore.shared.update {
            wasOn = $0.isEnabled
            configured = $0.projectKey != nil
            $0.isEnabled = newValue
        }
        // Saved reports upload only while it's on (an app turns it off to withdraw consent): a
        // flush checks it before each report; turned on again (only then, once configured, and
        // once the launch gate is open), what waits is sent.
        if newValue, !wasOn, configured {
            PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.flushIfWaiting() }
        }
        // Off: the usage events waiting are dropped, and none are queued until it's on again.
        UsageAnalytics.settingsChanged()
        BuildReviewRecorder.enabledChanged(newValue) // Off: App Review's waiting images are deleted.
        // Off: "Where people get stuck" stops and drops its unsent counts (on again: from the next look).
        PintivFailSafe.onMain(.other) { StuckSignalsCoordinator.shared.settingsChanged() }
        let turnedOn = newValue && !wasOn
        PintivFailSafe.onMain(.start) {
            // Turned off: the chooser, its Safari view or its pin go too, and App Review stops
            // (it starts again only with a later config). Feedback that is open closes, its
            // comment (or one still in its Undo seconds) kept on the device, unsent, and a tip of
            // the intro tour on show goes.
            if !newValue {
                EntryCoordinator.shared.tearDown()
                BuildReviewRecorder.shared.stop()
                FeedbackSession.shared.close(.turnedOff)
                TourCoordinator.shared.turnedOff()
            } else if turnedOn {
                // On again: a tip that is due may show.
                TourCoordinator.shared.evaluate()
            }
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

    /// Whether pintiv holds what it shows on its own: while true, no "Is this fixed for you?", no
    /// where-to-find tip, no screenshot banner and no "saved reports sent" pill. What the person
    /// opens still opens, the button stays, sending and counts go on, and nothing is deleted; a card
    /// already open stays open. Set it around a purchase or onboarding screen. False by default,
    /// for this launch only (never kept); it can be set before `configure`. Set back to false, a
    /// held "Is this fixed for you?" shows a second later, when nothing else holds it.
    public static var holdsPrompts: Bool {
        get { PintivFailSafe.value(.start, fallback: false) { PintivStore.shared.read(\.holdsPrompts) } }
        set {
            PintivFailSafe.run(.start) {
                var was = false
                PintivStore.shared.update {
                    was = $0.holdsPrompts
                    $0.holdsPrompts = newValue
                }
                guard was, !newValue else { return }
                PintivFailSafe.onMain(.other) {
                    FixAskCoordinator.shared.holdEnded()
                    TourCoordinator.shared.evaluate()
                }
            }
        }
    }

    /// The name of the screen on show (nil when no named screen is on show; the default). The
    /// name is sent with the feedback left on that screen as its screen ID (`screenId`), so the
    /// app's team can filter by it, and pins are kept per screen by it. It is also what
    /// `excludedScreens` and the project's excluded screen IDs are matched against. Without a
    /// name, the screen ID is the view controller's class name. Names are cut to 100 characters.
    /// Never put a user's name, email or ID in one.
    ///
    /// A presented sheet or modal is a screen of its own: a name given while it's on top is its
    /// name; without one, pins and feedback on it use the class name of the view controller on top,
    /// never the name of the screen under it, which comes back once the sheet is gone.
    public static var screen: String? {
        get { PintivFailSafe.value(.start, fallback: nil) { PintivStore.shared.read(\.screen) } }
        set { storeScreen(newValue, fromNavigation: false, function: "screen") }
    }

    /// Wrapper SDKs only (SPI, not public API): `screen`, set from the app's navigation (React
    /// Native's `usePintivScreenTracking`), whose name can arrive just before the native modal its
    /// route presents is up (`PresentedScreenNames.recordFromNavigation`). Safe from any thread;
    /// never throws.
    @_spi(PintivWrapper)
    public static func setNavigationScreen(_ name: String?) {
        storeScreen(name, fromNavigation: true, function: "setNavigationScreen(_:)")
    }

    /// `function`: the public entry point's name, which a caught error is reported under.
    private static func storeScreen(_ newValue: String?, fromNavigation: Bool, function: String) {
        PintivFailSafe.run(.start, function: function) {
            let name = newValue.map(PintivLimits.clampedScreenName)
            PintivStore.shared.update { $0.screen = name }
            // Which sheet (if any) the name is for: read on the main thread, where it was given
            // (the main queue's next turn when given off it).
            PintivFailSafe.onMain(.other) { ScreenName.named(name, fromNavigation: fromNavigation) }
            PintivFailSafe.onMain(.button) { FloatingButtonController.shared.refresh() }
            // "Where people get stuck" sees the move (nothing while it doesn't count).
            PintivFailSafe.onMain(.other) { StuckSignalsCoordinator.shared.screenNamed() }
        }
    }

    /// Screens where pintiv never takes a screenshot (matched against `screen`): feedback opened
    /// on one goes straight to the text-only sheet, and the floating button hides there. Empty by
    /// default. Setting it replaces the previous list. At most 100 names are kept (the last ones
    /// given); names are cut to 100 characters, and a name given twice is kept once (reading the
    /// list back gives the kept names, in the order first given).
    public static var excludedScreens: [String] {
        get { PintivFailSafe.value(.start, fallback: []) { PintivStore.shared.read(\.excludedScreenList) } }
        set {
            PintivFailSafe.run(.start) {
                let kept = PintivLimits.keptExcludedScreens(newValue)
                PintivStore.shared.update {
                    $0.excludedScreenList = kept
                    $0.excludedScreens = Set(kept)
                }
                PintivFailSafe.onMain(.button) { FloatingButtonController.shared.refresh() }
            }
        }
    }

    /// The colors of pintiv's UI (`PintivTheme.default` until set). A change takes effect the next
    /// time feedback opens; the floating button takes it at once.
    public static var theme: PintivTheme {
        get { PintivFailSafe.value(.start, fallback: .default) { PintivStore.shared.read(\.theme) } }
        set {
            PintivFailSafe.run(.start) {
                PintivStore.shared.update { $0.theme = newValue }
                PintivFailSafe.onMain(.button) { FloatingButtonController.shared.applyTheme() }
            }
        }
    }

    /// Context about the app's state, as string keys and values (for example a plan or a feature
    /// flag). Empty by default. Setting it replaces the previous context. Sent with each
    /// submission (`meta.context`) and shown to the app's team with the feedback. A pair with an
    /// empty key, a key or value over 100 characters (Unicode code points) or a NUL character is
    /// dropped, and at most 20 pairs are kept (the first keys in sorted order); silently, never an
    /// error. Reading it gives the pairs kept. Kept in memory only, and cleared by `reset()`. Put
    /// no secrets or personal data in it.
    public static var context: [String: String] {
        get { PintivFailSafe.value(.identity, fallback: [:]) { NetworkBridge.network.currentContext } }
        set { PintivFailSafe.run(.identity) { NetworkBridge.network.setContext(newValue) } }
    }

    /// Sets the handler for pintiv's events, called with each event and its properties (counts
    /// only: no screenshot, text, user or device data; see `PintivEventProperties`, empty for
    /// events that have none). Replaces the previous handler; pass nil to remove it. Called on the
    /// main thread. The one event hook: it gets every event `onEvent(_:)` got.
    public static func onEventWithProperties(_ handler: (@MainActor (PintivEvent, PintivEventProperties) -> Void)?) {
        PintivFailSafe.run(.start) { PintivStore.shared.setEventPropertiesHandler(handler) }
    }

    // MARK: Deprecated (kept for 0.x; removed at 1.0)

    /// Deprecated: set `Pintiv.screen`.
    @available(*, deprecated, message: "Set Pintiv.screen instead.")
    public static func setScreen(_ name: String?) {
        screen = name
    }

    /// Deprecated: set `Pintiv.excludedScreens`.
    @available(*, deprecated, message: "Set Pintiv.excludedScreens instead.")
    public static func excludeScreens(_ names: [String]) {
        excludedScreens = names
    }

    /// Deprecated: set `Pintiv.theme`.
    @available(*, deprecated, message: "Set Pintiv.theme instead.")
    public static func setTheme(_ theme: PintivTheme) {
        self.theme = theme
    }

    /// Deprecated: set `Pintiv.context`.
    @available(*, deprecated, message: "Set Pintiv.context instead.")
    public static func setContext(_ context: [String: String]) {
        self.context = context
    }

    /// Deprecated: use `onEventWithProperties(_:)`, whose handler gets the same events with their
    /// properties. Still works in 0.x: the handler set here gets each event, just before the
    /// `onEventWithProperties(_:)` handler. Replaces the previous handler; pass nil to remove it.
    @available(*, deprecated, message: "Use Pintiv.onEventWithProperties(_:); its handler gets the same events, with their properties.")
    public static func onEvent(_ handler: (@MainActor (PintivEvent) -> Void)?) {
        PintivFailSafe.run(.start) { PintivStore.shared.setEventHandler(handler) }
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
    ///   when the project has one, "Explore ideas" opens the ideas board.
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

    /// Prepares a web view's pages for screenshots from their first load: call it when the app
    /// creates the `WKWebView` (before it loads a page). Pass the web view itself; anything else is
    /// ignored.
    ///
    /// pintiv covers the password and one-time-code inputs of a web page it doesn't cover whole (at
    /// Hide nothing, or a web view opted out with `pintivMasked = false`), asking the page for them
    /// before each screenshot. Fields inside a closed shadow root can't be found by any script that
    /// comes later, so pintiv adds a small script to the web view's `WKUserContentController` that
    /// runs at the start of each page, in the page's own world, and keeps the closed shadow roots
    /// the page makes. Without this call pintiv adds it when feedback first opens in a launch, so
    /// only pages loaded after that have it; in a page loaded before, a custom element with a box
    /// and no open shadow root covers the whole web view (an element that isn't a custom element,
    /// such as a `div`, with a closed shadow root isn't seen).
    ///
    /// The script changes nothing on the page and sends nothing; the pages run it whether or not
    /// feedback opens. Web views that share a `WKUserContentController` get it once. If the app
    /// later removes its user scripts (as react-native-webview does when its props change), pintiv
    /// adds it again before the next screenshot, for the pages loaded after that. Callable from any
    /// thread (the work is done on the main thread). Never throws.
    public static func prepareWebView(_ webView: UIView) {
        PintivFailSafe.run(.capture) {
            let view = WeakView(webView)
            PintivFailSafe.onMain(.capture) {
                guard let webView = view.view else { return }
                ShadowRootWatch.install(in: webView)
            }
        }
    }

    /// For pintiv's own wrappers (the React Native SDK's native module and the Capacitor plugin;
    /// Flutter and Kotlin Multiplatform later), never for apps: names the SDK wrapping this one, so every
    /// request's `User-Agent` names it first (`pintiv-react-native/0.1.0 pintiv-ios/0.4.0`) and the
    /// config and events requests send its platform and version (the API's "Wrappers").
    /// `platform` is the spec's key (`react_native`, `flutter`, `capacitor` or `kmp`) and `version`
    /// the wrapper's (a version the API's events route takes, the spec's `SdkEventsVersion`: `0.1.0`,
    /// `1.2.0-beta.1`, at most 32 characters); anything else is ignored and leaves the wrapper as it
    /// was (with none named, every request keeps this SDK's own version). A native app never calls
    /// it, and its requests are unchanged.
    ///
    /// `ownsShake`: the wrapper's development build owns the shake gesture (React Native's dev menu),
    /// so pintiv's shake to report stays off while it's true. Only stores values (the shake flag on
    /// the main queue's next turn when called off it): safe from any thread, and it never throws.
    @_spi(PintivWrapper)
    public static func identifyWrapper(platform: String, version: String, ownsShake: Bool = false) {
        PintivFailSafe.run(.start) {
            if let wrapper = PintivWrapper(platform: platform, version: version) {
                PintivWrapper.setCurrent(wrapper)
            } else {
                PintivUILog.debug("identifyWrapper: not a wrapper pintiv knows; ignored")
            }
            PintivFailSafe.onMain(.start) { FeedbackTriggers.shared.shakeOwnedByHost = ownsShake }
        }
    }

    /// Wrapper SDKs only (SPI, not public API): `provider` answers for `view` at capture time
    /// (`PintivContentHook`): what to mask inside it, and what a pin can point at. Nil removes it.
    /// Held weakly, both. Callable from any thread (the registry is changed on the main thread);
    /// never throws.
    @_spi(PintivWrapper)
    public static func setContentProvider(_ provider: PintivContentProvider?, for view: UIView) {
        PintivFailSafe.run(.capture) {
            let weakView = WeakView(view)
            let weakProvider = WeakProvider(provider)
            PintivFailSafe.onMain(.capture) {
                guard let view = weakView.view else { return }
                if let provider = weakProvider.provider {
                    PintivContentHook.register(provider, for: view)
                } else {
                    PintivContentHook.unregister(view)
                }
            }
        }
    }

    /// Wrapper SDKs only (SPI): `provider` answers for the view `viewFinder` returns at each capture
    /// (`PintivContentHook`), for a wrapper whose view may come after it registers, or change (a
    /// Flutter engine's view controller). Nil removes the provider's registrations. The provider is
    /// held weakly, the finder strongly (it should hold what it reads weakly). Callable from any
    /// thread (the registry is changed on the main thread); never throws.
    @_spi(PintivWrapper)
    public static func setContentProvider(_ provider: PintivContentProvider?,
                                          viewFinder: @escaping @MainActor () -> UIView?) {
        PintivFailSafe.run(.capture) {
            let weakProvider = WeakProvider(provider)
            let finder = UncheckedFinder(viewFinder)
            PintivFailSafe.onMain(.capture) {
                guard let provider = weakProvider.provider else { return }
                PintivContentHook.register(provider, finder: finder.finder)
            }
        }
    }

    /// Wrapper SDKs only (SPI): removes every registration of `provider`, by view or by finder.
    @_spi(PintivWrapper)
    public static func removeContentProvider(_ provider: PintivContentProvider) {
        PintivFailSafe.run(.capture) {
            let weakProvider = WeakProvider(provider)
            PintivFailSafe.onMain(.capture) {
                guard let provider = weakProvider.provider else { return }
                PintivContentHook.unregister(provider: provider)
            }
        }
    }

    /// Wrapper SDKs only (SPI): a wrapper for a toolkit that draws every pixel itself (pintiv's Flutter
    /// package) says it is in the app, so a view of that toolkit it can't answer for at a capture is
    /// covered whole at every level, "Hide nothing" included. Safe from any thread.
    @_spi(PintivWrapper)
    public static func setSelfDrawingWrapperPresent() {
        PintivFailSafe.run(.capture) {
            PintivFailSafe.onMain(.capture) { PintivContentHook.selfDrawingWrapperPresent = true }
        }
    }

    /// Carries a view finder to the main thread.
    private final class UncheckedFinder: @unchecked Sendable {
        let finder: @MainActor () -> UIView?
        init(_ finder: @escaping @MainActor () -> UIView?) { self.finder = finder }
    }

    /// Holds a content provider weakly until the main thread registers it.
    private final class WeakProvider: @unchecked Sendable {
        weak var provider: PintivContentProvider?
        init(_ provider: PintivContentProvider?) { self.provider = provider }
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
            let change = NetworkBridge.network.identifyChange(token: token)
            guard change.changed else {
                // The same person with a new token: saved reports whose token was refused may go.
                if NetworkBridge.network.hasLiftedWaits {
                    PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.flushIfWaiting() }
                }
                return
            }
            // Another person, or none: feedback open for the one before closes (a comment of theirs
            // in its Undo seconds was kept for them above), as on reset. No comment field stays
            // open with nowhere to save it.
            if change.leftPerson {
                PintivFailSafe.onMain(.identity) {
                    EntryCoordinator.shared.tearDown()
                    FeedbackSession.shared.close(.dropped)
                    FeedbackSession.shared.forgetKeptDraft()
                }
            }
            // Another person (or none): an open composer stops showing the last one's updates.
            PintivFailSafe.onMain(.identity) {
                NotificationCenter.default.post(name: ComposerModel.identityChanged, object: nil)
            }
            // The last person's "Is this fixed for you?" is never shown to the next.
            PintivFailSafe.onMain(.identity) { FixAskCoordinator.shared.forget() }
            // Reports this person saved earlier (for example in an earlier launch, before the app
            // identified them again) can go now, once the launch gate is open (before, its look
            // covers them).
            PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.flushIfWaiting() }
        }
    }

    /// Forgets the user: clears the identity token, the context, the end-user session (also
    /// revoked on pintiv's side) and any unsent draft, closes feedback, clears My feedback and
    /// its thumbnails, starts the intro tour over, and gives the installation a new random
    /// install ID for the host in use (the old one is discarded), so the next user's feedback
    /// can't be linked to this user's. Each host (`apiHost`) has its own install ID; every other
    /// host's is forgotten too (a host used again gets a new one). Call it when the user signs out
    /// of the app.
    ///
    /// It deletes the answers to "Is this fixed for you?" still waiting to be sent, and never
    /// deletes the reports saved to send later. Each keeps the identity and install ID
    /// it was saved under and still sends as its sender: an anonymous one anonymously, an
    /// identified one when that user is identified again (or it expires at 7 days with
    /// `userChanged`), a session one with that person's session or signed out of pintiv. None is
    /// listed to the next person. A send under way when `reset()` runs, or a comment still in its
    /// Undo seconds, keeps its report as a saved report of its sender. To withdraw consent, set `isEnabled = false`.
    ///
    /// It does nothing only when there is nothing to forget: no identity token, non-empty context
    /// or pintiv sign-in was set since the last `reset()`, and this install sent or saved no
    /// feedback since then (a submission, a pin reply, a reaction, an upvote or a draft started),
    /// in this launch or an earlier one, and feedback isn't open. So a signed-out app that calls
    /// it at every launch keeps its install ID. The first call on an install, or after upgrading, always forgets
    /// everything.
    public static func reset() {
        // A reset called again from inside one on the same thread (the app's settings observer,
        // run by a setting the reset writes) does nothing: the reset under way forgets it all, and
        // the observer can't make it start over and over on the same stack.
        let thread = Thread.current.threadDictionary
        guard thread[resettingKey] == nil else {
            PintivUILog.debug("reset: called again during a reset; the one under way covers it")
            return
        }
        thread[resettingKey] = true
        defer { thread.removeObject(forKey: resettingKey) }
        PintivFailSafe.run(.identity) { resetGuarded() }
    }

    /// Set on a thread while `reset()` runs on it.
    private static let resettingKey = "dev.pintiv.resetting"

    /// Whether `reset()` has anything to forget (see `reset()`).
    static var resetHasSomethingToForget: Bool {
        var something = NetworkBridge.network.hasSomethingToForget
        // Feedback open (a draft, a screenshot of this person's screen): it closes.
        if !something, Thread.isMainThread {
            something = MainActor.assumeIsolated { FeedbackSession.shared.isOpen }
        }
        #if DEBUG
        // The debug stub's own network (the samples' signed-in stub) counts too.
        if !something, Thread.isMainThread {
            something = MainActor.assumeIsolated { OutboxCoordinator.shared.network().hasSomethingToForget }
        }
        #endif
        return something
    }

    private static func resetGuarded() {
        // App Review's screens are deleted whatever else there is to forget: its recording
        // doesn't mark the install as having something to forget.
        PintivFailSafe.onMain(.identity) { BuildReviewRecorder.shared.reset() }
        // App Review's tip: "Got it" is forgotten for every build.
        PintivFailSafe.onMain(.identity) { ReviewAskStore.shared.clear() }
        // The emoji picker's Frequently used and skin tone are forgotten (as the web's reset), and
        // its decoded emoji leave memory.
        PintivFailSafe.onMain(.identity) {
            EmojiPickerStore.shared.clear()
            EmojiPickerData.release()
        }
        // The threads' unsent words go whatever else there is to forget: typed with nothing else
        // set, they are never the next person's.
        PintivFailSafe.onMain(.identity) { ThreadUnsent.shared.dropAll() }
        guard resetHasSomethingToForget else {
            PintivUILog.debug("reset: nothing set since the last reset; nothing to forget")
            return
        }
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
            // "Is this fixed for you?": a held ask or a card on screen goes (its saved answers
            // were deleted with the network's reset).
            FixAskCoordinator.shared.forget()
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

    /// The intro tour, built in: one tip in pintiv's dark bubble, where to find feedback, from the
    /// third visit and once per install, counted (`tourTipShown`, `tourTipDone`), never its text.
    /// `Pintiv.tour.anchor(_:)` gives the app's own Send feedback row for it; without one it uses
    /// the project's words, or sits above pintiv's floating button while that shows. The project's
    /// `tour` setting turns it off. `reset()` starts the tour over. `Pintiv.tour.resetPinModeTips()`
    /// and `Pintiv.tour.show()` are deprecated and do nothing.
    public static var tour: PintivTour { PintivTour() }

    /// For pintiv's own wrappers, never for apps: a stable ID for a view that has no
    /// `accessibilityIdentifier`, used as a pin's anchor the way an identifier is (React Native's
    /// `nativeID`; its `testID` already is the view's `accessibilityIdentifier`). Called on the main
    /// thread while a pin is dropped or placed, for views under the point and in the window: it must
    /// be cheap, return nil for a view it doesn't know, and never give text, labels or values. Nil
    /// removes it. Safe from any thread (it's set on the main queue's next turn when called off it).
    @_spi(PintivWrapper)
    public static func setAnchorIdentifierProvider(_ provider: (@MainActor (UIView) -> String?)?) {
        PintivFailSafe.onMain(.start) { PinViewTree.wrapperIdentifier = provider }
    }

    /// For pintiv's own wrappers, never for apps: views the wrapper draws over the app that are
    /// never what a person points at (React Native's full-screen debugging overlay in development
    /// builds). A pin dropped over one anchors to what's under it. Called on the main thread while a
    /// pin is dropped, for the views under the point: it must be cheap. Nil removes it. Safe from
    /// any thread (set on the main queue's next turn when called off it).
    @_spi(PintivWrapper)
    public static func setAnchorIgnoredViews(_ isIgnored: (@MainActor (UIView) -> Bool)?) {
        PintivFailSafe.onMain(.start) { PinViewTree.wrapperDecoration = isIgnored }
    }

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
                PintivFailSafe.onMain(.start) { FixAskCoordinator.shared.forget() }
            }
            return accepted
        }
    }
    #endif
}

/// Connects FeedbackNetwork to the public API: the project key and the API host come from
/// `configure`, and its events go to the host's event handlers on the main thread.
enum NetworkBridge {
    /// Whether this process runs XCTest's unit tests: then the live config requests (an open's
    /// fresh config, the foreground's) are left to the tests' own seams.
    static let isUnitTestProcess = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static let network: PintivNetwork = {
        let network = PintivNetwork.shared
        network.setProjectKeyProvider { PintivStore.shared.read(\.projectKey) }
        network.setBuildKindProvider { currentBuildKind }
        network.setEventSink(withReason: eventSink)
        network.setOutboxEventSink(OutboxEvents.sink)
        // Saved reports upload only while the app has pintiv on (`isEnabled`).
        network.setUploadsAllowedProvider { PintivStore.shared.read(\.isEnabled) }
        // App Review: a config fetched in this launch saying so starts it (never at launch). And
        // what shows takes each fetched config at once (`LiveConfig`), and an
        // ask for "Is this fixed for you?" in any config fetched in this launch is held.
        LiveConfig.observe(network)
        loadState.pintivLocked {
            network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
            loadState.isLoaded = true
        }
        return network
    }()

    private static let loadState = LoadState()

    /// The network when it has been made; nil before (nothing is made for asking).
    static var loadedNetwork: PintivNetwork? {
        loadState.pintivLocked { loadState.isLoaded ? network : nil }
    }

    /// The network's current base when the network has been made; nil before (nothing is made).
    static var loadedBase: APIBase? {
        loadState.pintivLocked { loadState.isLoaded ? network.currentBase : nil }
    }

    /// The network's events: to the app's handler, on the main thread.
    static let eventSink: @Sendable (NetworkEvent, SubmitFailureReason?) -> Void = { event, reason in
        PintivMain.run {
            if let mapped = PintivEvent(event) { PintivStore.shared.emit(mapped, properties: properties(reason)) }
        }
        // A new pintiv session: saved reports whose session was refused may go now (once the
        // launch gate is open).
        if event == .signInCompleted {
            PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.flushIfWaiting() }
        }
    }

    /// `submitFailed`'s `reason`, as the app's handlers get it (none for the other events).
    static func properties(_ reason: SubmitFailureReason?) -> PintivEventProperties {
        reason.map { PintivEventProperties(reason: $0.rawValue) } ?? .none
    }

    /// `X-Pintiv-Build`, by the rule that decides who's a tester (`PinsGate`, `BuildFacts`): a Debug
    /// build, a TestFlight install (sandbox receipt, no provisioning profile), or the staging host in
    /// one of those (internal), in that order; otherwise `store` (App Store, ad hoc, enterprise).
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
    /// A pin was placed on the screenshot (moving it doesn't count again, nor does dropping it
    /// again after the field was swiped down: that's `pinRedropped`).
    case pinPlaced
    /// The comment sheet was swiped down (or closed with its ×) and the unsent pin dropped somewhere
    /// else, its text, images and drawing kept (property: `via`: `swipe_down` or `close_button`).
    case pinRedropped
    /// The comment sheet was closed with its × or swiped down (property: `via`, `close_button` or
    /// `swipe_down`). pintiv's usage counts also note whether the comment was kept and whether pin
    /// mode stays on.
    case commentSheetClosed
    /// The comment sheet was swiped down with something in the comment: "Discard your comment?" asked.
    case discardPromptShown
    /// "Discard your comment?" was answered (pintiv's usage counts note the answer, `keep` or `discard`).
    case discardPromptAnswered
    /// The user cancelled; the overlay closed and the screenshot was freed.
    case cancelled
    /// A submission reached pintiv (the server answered with success).
    case submitted
    /// A submission failed after its retries, or was refused (property: `reason`: `unauthorized`,
    /// `refused`, `tooLarge`, `unsupported`, `disabled`, `network` or `server`). A comment kept on
    /// the device to send later (no connection, the server busy, an identity token refused) isn't
    /// a failure.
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
    /// Feedback reopened with the unsent draft from before: "Continue your comment?"'s Continue
    /// (or, when pin mode can't show, the draft opened back in the comment field).
    case draftRestored
    /// Pin mode opened with an unsent draft from before: "Continue your comment?" showed.
    case draftOffered
    /// "Continue your comment?"'s Discard: the unsent draft was deleted.
    case draftDiscarded
    /// The dropped pin was dragged to another spot before Send (or moved by VoiceOver's "Move pin").
    case pinNudged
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
    /// An edge marker ("↑ 2 above", "↓ 1 below") was tapped: it went to the next pin out of
    /// sight that way (a `pinOpened` follows once its thread opens). No properties.
    case edgeMarkerClicked
    /// A pin was upvoted (property: `from`: `box`, the thread's upvote box, the only way to the
    /// upvote; 👍 in its reactions is an ordinary reaction, `reactionAdded`).
    case pinUpvoted
    /// A pin's upvote was taken back (property: `from`, as `pinUpvoted`).
    case pinUnupvoted
    /// A reply was sent in a pin's thread (the server answered with success).
    case pinReplySent
    /// Mine | All was switched (property: `scope`).
    case pinsScopeChanged
    /// The filters were applied ("Show N pins"; properties: `count`, as the filter button's
    /// badge, and `filters`, which of them differ from their defaults).
    case pinsFiltersApplied
    /// The filter button opened the filters sheet.
    case pinsFiltersOpened
    /// The drawing tools opened: the field's Draw (the keyboard drops).
    case toolboxOpened
    /// The drawing tools closed with Done, back to the field; the drawings stay.
    case toolboxClosed
    /// A drawing mark was finished (property: `tool`: `arrow`, `box`, `pen`, `highlight` or `hide`).
    case drawToolUsed
    /// The last drawing mark was undone.
    case drawUndone
    /// Similar feedback showed in the comment sheet (property: `count`, the items shown).
    case similarShown
    /// A similar item was upvoted from the comment sheet.
    case similarUpvoted
    /// "Sounds like…"'s Upvote took the place of the comment: the item got the person's vote and
    /// the comment wasn't sent.
    case upvotedInstead
    /// Undo after "Upvoted instead": the vote was taken back and the comment came back.
    case upvotedInsteadUndone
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
    /// The app scrolled under pin mode (a drag, then its fling, or VoiceOver's scroll), pin mode
    /// staying on: sent once per scroll, when it has settled (property: `axis`). Never for
    /// pintiv's own scrolls (the stepper, the edge markers).
    case pinModeScrolled
    /// An intro tour tip showed (property: `tip`).
    case tourTipShown
    /// An intro tour tip was done: "Got it", or a tap on what it points at (property: `tip`).
    case tourTipDone
    /// Retired: never sent by this SDK now. "Skip tips" ended the first-time pin mode tips, which
    /// were removed; kept so apps that switch over the events still build.
    case tourSkipped
    /// Send found no connection: the report (its screenshot already masked) was saved on the
    /// device, to send itself when the connection is back.
    case reportSavedOffline
    /// A report saved offline was sent (property: `waitSeconds`, how long it waited).
    case savedReportSent
    /// A report saved offline was discarded from My feedback.
    case savedReportDiscarded
    /// A report saved offline was deleted unsent, once per report (property: `reason`: `age`
    /// (7 days), `limit` (10 reports or 50 MB: the oldest went), `signOut` (no longer sent by
    /// iOS: neither `reset()` nor signing out deletes saved reports), `hostChange`, `refused` (the server refused it for good), `unreadable` (deleted
    /// unread: its file couldn't be decoded, or its screenshot or an image was gone or the wrong
    /// size) or `userChanged` (7 days old, never sendable: made by an identified user, or under a
    /// token without a `sub`, who wasn't identified again)).
    case savedReportExpired
    /// The comment field (the dock) opened for a new comment: after a pin, after the drawing's
    /// Next, or text only.
    case commentFieldOpened
    /// A comment from the field was sent, once Undo's time ran out (properties: `charsBucket`,
    /// `screenshot`, `imagesCount`, `drew`, `updates`; never the text).
    case commentSent
    /// Undo on the "Sent" toast took the comment back.
    case commentUndone
    /// The author edited their feedback (the thread's ⋯ › Edit, then Save), once the server took
    /// it.
    case commentEdited
    /// The author deleted their own feedback or reply (the thread's ⋯ › Delete), once the server
    /// took it.
    case commentDeleted
    /// No longer sent: Archive left the person's own feedback (Delete covers it). Kept so code that
    /// names it still builds; the web SDK still sends it.
    case feedbackArchived
    /// No longer sent, as `feedbackArchived`.
    case feedbackRestored
    /// A reaction was added in a pin's thread, once the server took it (properties: `emoji` and
    /// `target`: `feedback`, `reply` or `team_reply`). 👍 is an ordinary reaction, on the feedback
    /// too; the feedback's upvote box sends `pinUpvoted` instead.
    case reactionAdded
    /// A reaction was taken back in a pin's thread (properties: `emoji` and `target`, as
    /// `reactionAdded`). Taking back the upvote, in its box, sends `pinUnupvoted` instead.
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
    /// A web view in the screenshot was covered whole because its page couldn't be read for its
    /// password and one-time-code fields (a web view pintiv asks: every one at Hide nothing, an
    /// opted-out one at the other levels). At most one per web view per screenshot. Property:
    /// `reason`: `timeout` (no answer in 150 ms), `script_error`, `js_off` (JavaScript off in the
    /// web view's configuration: its preferences or its default page preferences), `loading`, `zoom` (`pageZoom` set), `frame` (a frame pintiv can't read),
    /// `closed_root` (a form-associated custom element without an open shadow root) or
    /// `no_root_watch` (a document pintiv read had no shadow root watch, the page script that
    /// records closed shadow roots, and held a custom element with a box and no open shadow root;
    /// for example the page loaded before feedback first opened and the app didn't call
    /// `Pintiv.prepareWebView(_:)` for the web view). Never a URL or anything from the page.
    case webViewCoveredWhole
    /// The sandbox samples showed in pin mode: 3 sample pins, on screen only, while the project
    /// uses a sandbox key (`pk_test_`) and has no test report yet.
    case sandboxSamplesShown
    /// A sandbox sample's thread opened (property: `sample`, 1 to 3).
    case sandboxSampleOpened
    /// The sample reply showed on the person's own feedback after Send (on screen only).
    case sandboxSampleReplyShown
    /// App Review (tester builds only): a screen's masked image was saved for this build, so
    /// the team can click through it in pintiv's web app. Never the image, its text or the
    /// screen's name.
    case buildReviewCaptureSaved
    /// App Review: a screen wasn't saved (property: `reason`: `lowData`, `excludedScreen`,
    /// `captureFailed`, `screenChanged`, `limit` or `refused`).
    case buildReviewCaptureSkipped
    /// App Review (tester builds only): a review pin's thread opened in pin mode. Never the pin,
    /// its text or anyone's name.
    case buildReviewTeamPinOpened
    /// App Review: the tip "Your team asked you to open …" showed in pin mode. Never the screen.
    case buildReviewAskShown
    /// App Review: the tip was dismissed ("Got it").
    case buildReviewAskDismissed
    /// A red dot showed on the person's own pin: the team replied since they last opened it
    /// (once per pin each time pin mode shows it).
    case replyDotShown
    /// The person opened their own feedback's thread while it had a new team reply.
    case newReplyOpened
    /// A fixed pin's thread opened (its pin shows a green check).
    case fixedPinOpened
    /// "You're on {current}. Update the app to get the fix." showed in a fixed pin's thread.
    case updateNudgeShown
    /// Overlapping pins grouped in one bubble were spread out (property: `size`, the pins in it).
    case clusterExpanded
    /// "What's sent" opened from the comment field's Screenshot button.
    case screenshotPreviewOpened
    /// The screenshot was turned off, to send text only (property: `from`: `preview`).
    case screenshotTurnedOff
    /// A comment on the whole screen started (property: `from`: `pill`, the "Comment on the whole
    /// screen" button, or `voiceover`, the same button with VoiceOver on).
    case wholeScreenStarted
    /// A comment on the whole screen was sent (the server took it).
    case wholeScreenSent
    /// The full emoji picker opened from the quick reactions' + (property: `target`: `feedback`,
    /// `reply` or `team_reply`, as on `reactionAdded`; in pintiv's usage counts as `on`).
    case emojiPickerOpened
    /// A search in the full emoji picker settled (half a second without typing, or the picker
    /// closed) (property: `count`, the emoji it found). Never what was typed.
    case emojiSearched
    /// "Is this fixed for you?" showed: the team fixed something the person reported, and the app
    /// runs the version it shipped in. Never the comment, the report or the version.
    case reporterAskShown
    /// The person answered it (property: `answer`: `fixed`, or `still_happening` once their reply
    /// was sent). Never what they typed or the screenshot.
    case reporterAskAnswered
    /// The person put it off: ✕ or a tap outside the card (sent to pintiv as Not now).
    case reporterAskDismissed
    /// Its short reply ("Not yet") showed the preview of the attached screen: the exact, masked
    /// image that will be sent. Once per card. Never the image.
    case reporterAskPreviewShown
    /// "Hide something" opened the attached screen large in the hide tool.
    case reporterAskHideOpened
    /// The hide tool's Done covered at least one more part of the attached screen (the boxes are
    /// painted into the image before it leaves the phone). Never the image or where the boxes are.
    case reporterAskHideUsed
    /// Open on the notice that a reply wasn't sent after its thread closed: the thread (or My
    /// feedback, for several or for a pin not on this screen) opened with the words kept.
    case replyNotSentOpenTapped
    /// ⋯ on someone else's feedback opened with Report and Hide.
    case reportHideMenuShown
    /// Report was picked in that ⋯: its reasons ("What's wrong with it?") showed (property:
    /// `target`: `feedback`; in pintiv's usage counts as `on`). The web SDK's event too.
    case reportStarted
    /// Someone else's comment was reported, once the server took it (it's gone for the person)
    /// (properties: `target`: `feedback`, and `reason`: `spam`, `abusive`,
    /// `private_information` or `something_else`). Never the comment or who wrote it.
    case feedbackReported
    /// A report, or its Undo, didn't go (property: `target`: `feedback`).
    case reportFailed
    /// Undo on "Reported. You won't see it again." brought the comment back (property: `target`:
    /// `feedback`).
    case reportUndone
    /// Hide was picked in that ⋯: "Hide everything from …?" showed.
    case hidePersonStarted
    /// A person was hidden, once the server took it. Never who.
    case personHidden
    /// Hiding a person didn't go.
    case personHideFailed
    /// My feedback's "Hidden people" row showed (property: `count`, the people hidden).
    case hiddenPeopleShown
    /// The Hidden people list opened from My feedback (property: `count`).
    case hiddenPeopleOpened
    /// Show again brought a hidden person back, once the server took it.
    case personShownAgain
    /// Show again didn't go (the person stays in the list).
    case personShowAgainFailed
    /// My feedback's empty state showed its "Leave feedback" button.
    case myFeedbackLeaveFeedbackShown
    /// "Leave feedback" was tapped there (feedback opens).
    case myFeedbackLeaveFeedbackTapped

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
    /// `emojiSearched`: the emoji a search in the full emoji picker found (never the text).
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
    /// `tourTipShown` and `tourTipDone`: the tip (`where_to_find`, the app's own Send feedback row
    /// or pintiv's floating button, or `where_to_find_text`, the project's words).
    public let tip: String?
    /// `savedReportSent`: the seconds the report waited on the device before it was sent.
    public let waitSeconds: Int?
    /// `savedReportExpired`: why the saved reports were deleted (`age`, `limit`, `signOut`,
    /// `hostChange`, `refused`, `unreadable` or `userChanged`). `buildReviewCaptureSkipped`: why
    /// the screen wasn't saved (`lowData`, `excludedScreen`, `captureFailed`, `screenChanged`,
    /// `limit` or `refused`). `webViewCoveredWhole`: why the web view was covered whole
    /// (`timeout`, `script_error`, `js_off`, `loading`, `zoom`, `frame`, `closed_root` or
    /// `no_root_watch`). `submitFailed`: why the submission failed (`unauthorized`: the project
    /// key, identity token or sign-in session was refused; `refused`; `tooLarge`; `unsupported`;
    /// `disabled`: feedback is off, by the project or by the app; `network` or `server`: it
    /// couldn't go and couldn't be kept on the device).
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
    /// `reactionAdded` and `reactionRemoved`: the reaction: its key for the five older ones
    /// (`thumbs_up`, `eyes`, `heart`, `tada` or `joy`), else the emoji itself (🔥, 👏, …).
    public let emoji: String?
    /// `screenshotTurnedOff`: `preview`. `wholeScreenStarted`: `pill` or `voiceover`.
    /// `reactionAdded`: `long_press` when it came from a long press's quick reactions; from the
    /// full emoji picker (the quick reactions' +), `frequent` (Frequently used), `search` (search
    /// results) or `picker` (a category).
    /// `threadOpened`: `pin_mode`. `feedbackArchived`: `menu`. `feedbackRestored`: `toast` or
    /// `my_feedback`. `pinUpvoted` and `pinUnupvoted`: `box` (the thread's upvote box; no longer `picker`:
    /// 👍 in the reactions is an ordinary reaction).
    public let from: String?
    /// `imageAttached`: how the images came (`picker` on iOS).
    public let source: String?
    /// `screenshotRemoveCancelled`: `keep` or `hide_part`. `updatesToggled`: `app` (the app's
    /// identity covers the person's updates) or `pintiv` (pintiv's own sign-in). `pinRedropped` and
    /// `commentSheetClosed`: `swipe_down` or `close_button`.
    public let via: String?
    /// `pinsFiltersApplied`: the filters that differ from their defaults, by name, in this order:
    /// `show` (Mine), `appVersion`, `when`, `status`, `type`. Never a version, a status or text.
    public let filters: [String]?
    /// `updatesToggled`: whether update emails are now on for the feedback being written.
    public let on: Bool?
    /// `reactionAdded`, `reactionRemoved` and `emojiPickerOpened`: what was (or is being) reacted
    /// to: `feedback`, `reply` or `team_reply`. In pintiv's usage counts as `on`.
    public let target: String?
    /// `placement_named`, on the open's events (`opened`, `chooserShown` and `pickScreenShown`):
    /// whether the open came from `Pintiv.feedback(from:placement:)` with a valid placement name.
    /// Never the name. For the app's handlers only: pintiv's anonymous usage counts don't carry it.
    public let placementNamed: Bool?
    /// `sandboxSampleOpened`: which sandbox sample opened (1 to 3).
    public let sample: Int?
    /// `clusterExpanded`: the pins in the bubble that spread out.
    public let size: Int?
    /// `reporterAskAnswered`: the answer to "Is this fixed for you?" (`fixed` or
    /// `still_happening`). Never what was typed.
    public let answer: String?
    /// `pinModeScrolled`: the axis the app scrolled along, `x` (across: a carousel, a page) or `y`
    /// (up and down).
    public let axis: String?

    /// No properties.
    public static let none = PintivEventProperties()

    init(count: Int? = nil, anchored: Int? = nil, byScroll: Int? = nil, byScreen: Int? = nil,
         offscreen: Int? = nil, scope: String? = nil, tool: String? = nil, sent: Int? = nil, side: String? = nil,
         entry: String? = nil, haptics: Bool? = nil, tip: String? = nil, waitSeconds: Int? = nil,
         reason: String? = nil, charsBucket: String? = nil, screenshot: String? = nil, imagesCount: Int? = nil,
         drew: Bool? = nil, updates: Bool? = nil, emoji: String? = nil, from: String? = nil,
         source: String? = nil, via: String? = nil, placementNamed: Bool? = nil, on: Bool? = nil,
         filters: [String]? = nil, target: String? = nil, sample: Int? = nil, size: Int? = nil,
         answer: String? = nil, axis: String? = nil) {
        self.axis = axis
        self.size = size
        self.answer = answer
        self.target = target
        self.on = on
        self.filters = filters
        self.sample = sample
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

    /// `excludedScreens`' rule: the last 100 names given, each cut to 100 characters, each kept
    /// once (in the order first given).
    static func keptExcludedScreens(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.suffix(maxExcludedScreens).map(clampedScreenName).filter { seen.insert($0).inserted }
    }
    /// The key `configure` stores: spaces and line breaks around it trimmed, then cut to 200
    /// characters.
    static func clampedKey(_ key: String) -> String {
        String(key.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxKeyLength))
    }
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
        /// `Pintiv.holdsPrompts`: memory only.
        var holdsPrompts = false
        var screen: String?
        /// `excludedScreens` as set (for reading it back), and as a set for lookups.
        var excludedScreenList: [String] = []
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
        emitAll(event, properties: properties, usage: nil)
    }

    /// `event` with properties for pintiv's usage counts only, never the app's handlers (the comment
    /// sheet's × says whether the comment was kept and pin mode stays on, with no new public API).
    @MainActor
    func emit(_ event: PintivEvent, properties: PintivEventProperties = .none, usage: [String: UsageValue]) {
        emitAll(event, properties: properties, usage: usage)
    }

    @MainActor
    private func emitAll(_ event: PintivEvent, properties: PintivEventProperties, usage: [String: UsageValue]?) {
        lock.lock()
        let handler = eventHandler
        let propertiesHandler = eventPropertiesHandler
        lock.unlock()
        PintivUILog.debug("event \(event.rawValue)")
        // Queued for pintiv's anonymous usage counts (unless the app opted out), before the app's
        // handlers run, so the flow's state is the event's.
        if let usage {
            UsageAnalytics.shared.record(event, properties, usage: usage)
        } else {
            UsageAnalytics.shared.record(event, properties)
        }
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
