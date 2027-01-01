import FeedbackCore
import FeedbackNetwork
import QuartzCore
import UIKit

/// One feedback session: from `Pintiv.open()` to Cancel. Owns the overlay window and the
/// screenshot, which lives in memory only and is freed when the session closes.
///
/// States: idle → capturing → screenshot (feedback mode, then pin placed) or text-only → idle.
@MainActor
final class FeedbackSession {
    static let shared = FeedbackSession()

    enum Phase: Equatable {
        case idle
        /// The overlay is up (transparent, holding touches) while the screenshot is taken.
        case capturing
        /// Feedback mode on the frozen screenshot, with or without a pin.
        case screenshot
        /// No screenshot: the text-only sheet.
        case textOnly(TextOnlyReason)
    }

    enum TextOnlyReason: String, Equatable {
        /// The screen on show is excluded from capture.
        case excludedScreen
        /// Capture returned no screenshot (turned off, failed, or no foreground scene).
        case noScreenshot
        /// The user chose "No screenshot" (or removed it in the review).
        case userChoice
        /// Reopened with the draft kept from before (its screenshot, if any, is in the composer).
        case restoredDraft
    }

    /// How a session closed.
    enum CloseKind: Equatable {
        /// Cancel: the draft is dropped (a comment already sent from the dock still goes).
        case cancelled
        /// The app left (background, scene gone): a draft with a comment is kept for 24 hours.
        case appLeft
        /// Sent from the dock: Done, × after Send, or a text-only comment on its way.
        case sent
        /// The draft went away under the composer (`Pintiv.reset()`).
        case dropped
        /// The app turned pintiv off (`isEnabled = false`): nothing more is sent. The comment being
        /// written, or one still in its Undo seconds, is kept on the device as the kept draft (as
        /// a close before Send keeps it), and offered back the next time feedback opens.
        case turnedOff
    }

    private(set) var phase: Phase = .idle
    private(set) var overlay: PintivOverlayWindow?
    /// The masked JPEG shown in feedback mode, kept in memory for the composer.
    private(set) var screenshotJPEG: Data?
    /// The time from `open()` to the overlay being on screen, in milliseconds, for the last open.
    private(set) var lastOpenToVisibleMilliseconds: Double?
    /// The composer, from the first pin (or the text-only sheet) to the close.
    var composer: ComposerModel?
    /// The captured screenshot as the composer takes it (the JPEG, its bitmap and the app's masks).
    private(set) var capturedScreenshot: ComposerScreenshot?
    private(set) var captureMetadata: CaptureMetadata?
    /// What a kept draft needs, beyond the draft, to come back as it was: the captured JPEG and the
    /// masks (so the customer's stay undoable), and the email of a code step left open to read the
    /// email. Data only (images are decoded again on restore); memory only; one at most.
    struct KeptState {
        var draftId: UUID
        var baseJPEG: Data?
        var appMasks: [CGRect] = []
        var customerMasks: [CGRect] = []
        var pendingCodeEmail: String?
        var pendingCodeSince: Date?
    }
    private var keptScreenshot: KeptState?
    /// This open's read of the kept draft (off the main thread), offered once pin mode shows.
    private var draftLookup: Task<Draft?, Never>?
    /// Pin mode shows a kept draft's own screenshot (Continue), not this open's capture.
    private(set) var showsRestoredScreenshot = false
    /// The restored draft's screen and pin, while its picture shows (`showsRestoredScreenshot`).
    private var restoredScreenId: String?
    private var restoredPin: CGPoint?
    /// An email code lives 10 minutes: its step comes back only within them.
    static let codeLifetime: TimeInterval = 10 * 60
    /// How the last session closed. For tests.
    private(set) var lastCloseKind: CloseKind?
    /// The network, the clock and the app's URL scheme. Tests give fakes.
    var servicesProvider: @MainActor () -> FeedbackServices = { .live }

    private weak var previousKeyWindow: UIWindow?
    private weak var previousFirstResponder: UIResponder?
    /// Bumped on every open and close, so work still running from a closed session is dropped.
    private(set) var generation = 0

    // Seams for the tests. The defaults are the real capture, decoder and scene.
    var sceneProvider: @MainActor () -> UIWindowScene? = { PintivCapture.preferredScene() }
    /// Captures the scene. The second argument is called with the masked bitmap as soon as it is
    /// drawn (before the JPEG is encoded), so the overlay shows it at once.
    /// The default capture masks at `captureHiding` (`liveCapture`).
    var captureProvider: @MainActor (UIWindowScene?, @escaping @MainActor (CGImage) -> Void) async -> PintivCaptureOutcome = {
        scene, onMasked in await FeedbackSession.liveCapture(scene, onMasked)
    }
    /// The capture itself, given the options: FeedbackCore's. Tests replace it to see the options
    /// the session's own capture asks for.
    static var windowCapture: @MainActor (PintivCaptureOptions, UIWindowScene?, (@MainActor (CGImage) -> Void)?) async
        -> PintivCaptureOutcome = { options, scene, onMasked in
            await PintivCapture.capture(options, in: scene, onMasked: onMasked)
        }

    /// The session's own capture: `windowCapture` at this open's level.
    static func liveCapture(_ scene: UIWindowScene?, _ onMasked: @escaping @MainActor (CGImage) -> Void) async
        -> PintivCaptureOutcome {
        let outcome = await windowCapture(captureOptions(hiding: shared.captureHiding), scene, onMasked)
        emitWebViewsCoveredWhole(outcome)
        return outcome
    }

    /// `webViewCoveredWhole`, once for each web view the screenshot covered whole because its page
    /// couldn't be read (`PintivCaptureResult.webViewCoverReasons`): at most one per web view per
    /// capture, and none without a screenshot. Only the reason: never a URL or anything from the
    /// page. Capped, so a screen of many web views can't flood the usage queue.
    static func emitWebViewsCoveredWhole(_ outcome: PintivCaptureOutcome) {
        guard let reasons = outcome.result?.webViewCoverReasons else { return }
        for reason in reasons.prefix(maxWebViewCoveredEvents) {
            PintivStore.shared.emit(.webViewCoveredWhole, properties: PintivEventProperties(reason: reason))
        }
    }

    /// At most this many `webViewCoveredWhole` per capture (the probe asks at most 20 web views).
    static let maxWebViewCoveredEvents = 20
    /// What this session's capture hides: the project's Hide in screenshots, read at each open
    /// from the config that open uses (`standard` without one). Sent with the screenshot as
    /// `meta.screenshotHiding`.
    private(set) var captureHiding: ScreenshotHiding = .standard

    /// The default options, keeping the masked bitmap for display, at the `standard` level.
    static var captureOptions: PintivCaptureOptions { captureOptions(hiding: .standard) }

    /// The default options, keeping the masked bitmap for display, masking at `hiding`.
    static func captureOptions(hiding: ScreenshotHiding) -> PintivCaptureOptions {
        var options = PintivCaptureOptions()
        options.keepsMaskedImage = true
        options.hiding = hiding
        return options
    }

    /// The level in a config's features setup: `standard` without one, or for any value it
    /// doesn't know.
    static func hiding(_ setup: FeaturesSetup?) -> ScreenshotHiding {
        ScreenshotHiding(serverValue: setup?.screenshotHiding)
    }
    var decoder: (Data) async -> UIImage? = { data in await ScreenshotDecoder.decode(data) }
    /// Tests run without scenes; the app never opens without one.
    var allowsWindowWithoutScene = false
    private var sceneObservers: [NSObjectProtocol] = []

    var isOpen: Bool { phase != .idle }

    // Pins on the screen. Seams for the tests; the defaults are the real gate and capture.
    /// Whether pins show for this setup (`features.pins` and the install's level).
    var pinsGate: @MainActor (PinsSetup) -> Bool = { PinsGate.isOn($0, environment: PinsGate.currentEnvironment) }
    /// Records what a dropped pin points at in the app's window.
    var anchorCapture: @MainActor (CGPoint, UIWindow) -> PinAnchor? = { point, window in
        PinAnchorCapture.capture(atNormalized: point, in: window)
    }
    /// The app's window under the overlay; nil: the window that was key before it.
    var appWindowProvider: (@MainActor () -> UIWindow?)?
    /// Whether the app's keyboard is up (read at open, before the overlay takes the keyboard).
    var keyboardVisibleProvider: @MainActor () -> Bool = { UIResponder.pintivCurrentFirstResponder() is UITextInput }
    /// Pins are on for this session (read once at open).
    private(set) var pinsActive = false
    /// The app's keyboard was up at open: the screenshot shows the layout the keyboard shifted,
    /// and taking the key drops that keyboard, so the app's window no longer matches the
    /// screenshot. Then no anchor is captured (the screenshot's x and y only) and the pins are
    /// placed by their screenshot position.
    private(set) var pinsKeyboardAtOpen = false
    private var pinsSetup = PinsSetup()

    /// The app's window that was key before the overlay (never pintiv's own).
    private func appWindow() -> UIWindow? {
        if let appWindowProvider { return appWindowProvider() }
        if let previousKeyWindow, !(previousKeyWindow is PintivOverlayWindow) { return previousKeyWindow }
        let windows = overlay?.windowScene?.windows ?? []
        return windows.first { $0.isKeyWindow && !($0 is PintivOverlayWindow) }
            ?? windows.first { !($0 is PintivOverlayWindow) && !$0.isHidden }
    }

    /// The running app's version (`CFBundleShortVersionString`), where the filters start.
    static var runningVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// The kind of build, for App Review's gate (a seam for tests).
    var reviewBuildKind: @MainActor () -> BuildKind = { NetworkBridge.currentBuildKind }

    /// Pins on: the overlay shows the pins already left on this screen.
    private func startPins(on controller: OverlayViewController, services: FeedbackServices) {
        guard let client = services.pins else { return }
        let screen = ScreenName.current(appWindow: appWindow())
        // App Review: a tester build with it on also shows the team's review
        // pins and the tip. Never an App Store install, and only once feedback was asked to open.
        let review = services.reviewPins.flatMap { reviewClient in
            ReviewPinsGate.context(setup: reviewClient.reviewPinsSetup(), buildKind: reviewBuildKind(),
                                   hasOpened: hasAskedToOpen, screen: screen)
        }
        // App Review is its own feature: with pins off, pin mode still shows its layer (the
        // numbered pins, their filters and stepper stay off).
        guard pinsActive || review != nil else { return }
        let context = PinsModeController.Context(
            client: client, setup: pinsSetup, screen: screen,
            sharedClassScreen: ScreenName.sharedClassKey(named: PintivStore.shared.read(\.screen), appWindow: appWindow()),
            runningVersion: Self.runningVersion,
            appWindow: { [weak self] in self?.appWindow() },
            placeByScreen: pinsKeyboardAtOpen, review: review, reviewClient: review == nil ? nil : services.reviewPins,
            numberedPins: pinsActive)
        controller.startPinsMode(context)
    }

    /// The sandbox samples: the config's `sandboxSamples`, read when pin mode
    /// opens, with a sandbox key (`SandboxSamples.isOn`). On screen only.
    private func startSandboxSamples(on controller: OverlayViewController, services: FeedbackServices) {
        let setup = services.features?.featuresSetup()
        guard SandboxSamples.isOn(setup, projectKey: PintivStore.shared.read(\.projectKey)) else { return }
        let context = SandboxSamplesController.Context(
            appName: SandboxSamples.appName(config: setup?.appName),
            clock: services.clock,
            appWindow: { [weak self] in self?.appWindow() })
        controller.startSandboxSamples(context)
    }

    /// Drawing on (`features.drawing`, read when pin mode opens): the dock offers Draw.
    /// Off (or no features client): pin mode as before.
    private func startDrawing(on controller: OverlayViewController, services: FeedbackServices) {
        guard DrawingGate.isOn(services.features?.featuresSetup(), environment: PinsGate.currentEnvironment) else { return }
        controller.startDrawing()
    }

    /// Pins on: the anchor of the person's pin at `position` goes on the draft (nil clears it).
    private func updateAnchor(_ position: CGPoint?) {
        guard pinsActive, let composer else { return }
        // A restored draft's picture isn't the app on show: its element is kept while the pin stays
        // where it was, and is unknown (none) once it moves; never read from the live screen.
        if showsRestoredScreenshot {
            if position != restoredPin { composer.setAnchor(nil) }
            return
        }
        guard let position, !pinsKeyboardAtOpen, let window = appWindow() else {
            composer.setAnchor(nil)
            return
        }
        composer.setAnchor(anchorCapture(position, window))
    }

    /// The chooser flow (`entry.mode == choose`). Tests give one with fakes.
    var entry: EntryCoordinator = .shared
    /// The intro tour. A seam for tests.
    var tour: @MainActor () -> TourCoordinator = { TourCoordinator.shared }

    // MARK: Opening

    /// Asks the project's config what `open()` may do. The default: the config in use, or else a
    /// fetch that waits 3 seconds at most.
    var immediateDecision: @MainActor () -> OpenDecision? = { NetworkBridge.network.immediateOpenDecision() }
    var awaitedDecision: @Sendable () async -> OpenDecision = { await NetworkBridge.network.openDecision() }
    /// With a config in use, every open asks for it again: the wait for the fresh one (600 ms at
    /// most, off the main thread), or nil when no request is due (the bounds): then the open goes
    /// on at once. Never from a unit-test process, whose tests give their own (no test reaches a
    /// pintiv host).
    var freshDecision: @MainActor () -> (@Sendable () async -> OpenDecision?)? = FeedbackSession.liveFreshDecision
    static let liveFreshDecision: @MainActor () -> (@Sendable () async -> OpenDecision?)? = {
        guard !NetworkBridge.isUnitTestProcess else { return nil }
        return NetworkBridge.network.freshOpenDecision()
    }
    /// The same for a capture that continues a flow whose open asked already (the chooser's pick,
    /// the waiting pin's tap, the banner's accept): a request still running is that open's and
    /// isn't waited for again; past the 5 s gap (the pin tapped again later) it asks, as an open.
    var followOnFreshDecision: @MainActor () -> (@Sendable () async -> OpenDecision?)? = FeedbackSession.liveFollowOnFreshDecision
    static let liveFollowOnFreshDecision: @MainActor () -> (@Sendable () async -> OpenDecision?)? = {
        guard !NetworkBridge.isUnitTestProcess else { return nil }
        return NetworkBridge.network.freshOpenDecision(joinRunning: false)
    }
    /// An open from a named Send feedback button (`feedback(from:placement:)`): the same waits as
    /// `freshDecision` and `awaitedDecision`, its config request carrying `X-Pintiv-Placement`.
    /// Nil in a unit-test process (the tests' own seams above are used, and tests set this one to
    /// see the placement).
    struct PlacementDecisions {
        var fresh: @MainActor (ConfigPlacement) -> (@Sendable () async -> OpenDecision?)?
        var awaited: @MainActor (ConfigPlacement) -> @Sendable () async -> OpenDecision
    }
    var placementDecisions: PlacementDecisions? = FeedbackSession.livePlacementDecisions
    static var livePlacementDecisions: PlacementDecisions? {
        guard !NetworkBridge.isUnitTestProcess else { return nil }
        return placementDecisions(network: NetworkBridge.network)
    }
    /// The waits on `network`, its open's config request naming the button.
    static func placementDecisions(network: PintivNetwork) -> PlacementDecisions {
        PlacementDecisions(fresh: { network.freshOpenDecision(placement: $0) },
                           awaited: { placement in { await network.openDecision(placement: placement) } })
    }
    /// True while `open()` waits for a config (the first one, or the fresh one): nothing of
    /// pintiv's is on screen yet, and the app stays usable.
    private(set) var isWaitingForConfig = false
    /// Whether anything asked feedback to open in this process: until then, coming back to the
    /// foreground asks the API nothing (nothing runs until feedback opens).
    private(set) var hasAskedToOpen = false

    /// `Pintiv.open()`: `feedback()` with no placement: the config's `buttons` default decides
    /// (with no `buttons`, `entry`: the chooser, or capture on the screen on show).
    func open() {
        open(.open)
    }

    /// `feedback(from:placement:)`, `open()`, `pointOut(from:)`, `pinHere(from:)`, the floating
    /// button or a shake: the same checks as `open()` (the first config, enabled, configured,
    /// already open), then `ButtonAction` and `EntryRouting` decide.
    func open(_ request: FeedbackOpenRequest) {
        open(allowsChooser: true, request: request)
    }

    /// The capture flow on the screen on show, without the chooser: the chooser's pin was tapped,
    /// its "this screen" option chosen, or the screenshot banner accepted. Excluded screens still
    /// go text-only. `entry`: how feedback was opened (nil: the chooser flow's own).
    func startCapture(entry: FeedbackEntry? = nil) {
        open(allowsChooser: false, request: FeedbackOpenRequest(entry: entry ?? self.entry.flowEntry, origin: nil))
    }

    // MARK: The dock and the held send

    /// The comment sent last, held for Undo until its 5 seconds run out (then it sends).
    private(set) var heldSend: HeldSend?
    /// An upvote given instead of a comment ("Sounds like…"), held 5 seconds for Undo.
    var heldUpvote: HeldUpvote?
    /// Comments sent in this session and not undone (saved offline ones don't count as sent).
    private(set) var deliveredCount = 0
    /// Comments sent in this session in any way (sent, or saved to send): × then closes as sent.
    private(set) var sentInSession = false
    /// The areas hidden on this screenshot by the comments sent so far: each new comment starts
    /// with them, so a later comment never uploads what an earlier one hid.
    private var sessionHiddenAreas: [CGRect] = []
    /// A re-capture that finds another capture running asks again, every 100 ms, at most 30 times.
    static let refreezeBusyRetries = 30
    static let refreezeBusyWait: UInt64 = 100_000_000
    /// Counts the screenshots taken again after a scroll in pin mode: only the latest one's answer
    /// is used (another scroll, or the session closing, moves it on).
    private var refreezeGeneration = 0

    /// How the session on show was opened (`opened`'s `entry`).
    private(set) var sessionEntry: FeedbackEntry = .open
    /// `pinHere`: pin mode's tint and border spread from the app's button (its frame in the
    /// screen's coordinate space; nil: from the window's middle), and the prompt points at it.
    struct PinHereEntrance: Equatable {
        var origin: CGRect?
    }
    /// The session on show opened with `pinHere` (nil otherwise).
    private(set) var pinHereEntrance: PinHereEntrance?

    /// Whether pins are on for this install (the `pins` feature level, from the cached config, and
    /// no `feature_off` earlier in the app's session).
    private func pinsAvailable(_ services: FeedbackServices) -> Bool {
        guard let pins = services.pins else { return false }
        let setup = pins.pinsSetup()
        let store = PintivStore.shared
        let droppedEarlier = PinsSessionState.shared.isFeatureOff(projectKey: store.read(\.projectKey),
                                                                  apiHost: store.read(\.apiHost),
                                                                  feature: setup.feature)
        return !droppedEarlier && pinsGate(setup)
    }

    private func open(allowsChooser: Bool, request: FeedbackOpenRequest = .open) {
        let settings = PintivStore.shared.snapshot
        guard settings.isEnabled, phase == .idle, !isWaitingForConfig, !entry.isShowingUI else { return }
        // pintiv hit an error of its own earlier in this launch: feedback stays off until the next.
        guard !PintivFailSafe.isTripped else {
            PintivUILog.debug("open: feedback is off until the next launch (pintiv caught an error of its own)")
            return
        }
        // A where-to-find tip on show goes: pintiv's own UI takes over.
        tour().feedbackWillOpen()
        // Reports saved offline get another try (a folder listing off the main thread first).
        OutboxCoordinator.shared.feedbackOpened()
        // The first open in this launch: the shadow-root watch for each web view on show, so the
        // pages they load from now on have it (ShadowRootWatch).
        ShadowRootWatch.feedbackOpened()
        hasAskedToOpen = true
        // An open from a named button names it on the config request it makes (never a capture
        // that continues a flow: its open sent it already).
        let placement = allowsChooser ? ConfigPlacement(name: request.placement, screen: settings.screen) : nil
        let placementDecisions = placement == nil ? nil : self.placementDecisions
        let provider: @Sendable () async -> OpenDecision
        let usesNewest: Bool
        if let decision = immediateDecision() {
            // A config in use: the open asks for it again, so a change made in the dashboard shows
            // now. It waits 600 ms at most for the answer, then goes on with the newest config it
            // has (the fresh one is kept when it comes later, for the next open). No request due
            // (the bounds): it opens at once. One wait per action: a shake (`FeedbackTriggers` asked
            // before deciding to open) opens with the newest config at once, and a capture that
            // continues a flow (the chooser's pick, the waiting pin's tap, the screenshot banner's
            // accept: `allowsChooser` false) doesn't wait again for its open's request.
            let ask: @MainActor () -> (@Sendable () async -> OpenDecision?)?
            if let placement, let placementDecisions {
                ask = { placementDecisions.fresh(placement) }
            } else {
                ask = allowsChooser ? freshDecision : followOnFreshDecision
            }
            guard request.entry != .shake, let fresh = ask() else {
                open(decision: decision, allowsChooser: allowsChooser, request: request)
                return
            }
            provider = { await fresh() ?? decision }
            usesNewest = true
        } else {
            // No config yet (the first open, never at launch): ask for it first, so the remote off
            // switch and the server's excluded screens hold from the first open.
            if let placement, let placementDecisions {
                provider = placementDecisions.awaited(placement)
            } else {
                provider = awaitedDecision
            }
            usesNewest = false
        }
        // The app stays usable meanwhile; a second open() while waiting does nothing.
        isWaitingForConfig = true
        let generationAtStart = generation
        // A switch of project or host during the wait: the new scope's first request is this
        // open's own, so it names the button too.
        // (Made only when needed: making it costs nothing, but it is the open's request.)
        let awaitedDecision = awaitedDecision
        let firstConfig: @MainActor () async -> OpenDecision = {
            if let placement, let placementDecisions { return await placementDecisions.awaited(placement)() }
            return await awaitedDecision()
        }
        Task { @MainActor [weak self] in
            var decision = await provider()
            guard let self else { return }
            // A drop meanwhile (`reset()`, a host switch) cleared the wait already: a newer open's
            // wait is left alone.
            guard self.generation == generationAtStart else { return }
            if usesNewest {
                if let newest = self.immediateDecision() {
                    // The newest config at the moment the UI shows: one that came after the wait is used.
                    decision = newest
                } else {
                    // No config for the project and host in use any more (switched during the
                    // wait): never the old one's; this open waits for a first config, as a first open.
                    decision = await firstConfig()
                    guard self.generation == generationAtStart else { return }
                }
            }
            self.isWaitingForConfig = false
            // After the wait: pintiv's UI is built here, outside the open's own guarded call.
            PintivFailSafe.run(.open) {
                guard self.phase == .idle, !self.entry.isShowingUI, !PintivFailSafe.isTripped else {
                    if !allowsChooser, !self.isOpen { self.entry.feedbackClosed(sent: false) }
                    return
                }
                self.open(decision: decision, allowsChooser: allowsChooser, request: request)
                // Opened from the waiting pin, and nothing opened after all: the pin comes back.
                if !allowsChooser, !self.isOpen { self.entry.feedbackClosed(sent: false) }
            }
        }
    }

    private func open(decision: OpenDecision, allowsChooser: Bool, request: FeedbackOpenRequest) {
        let settings = PintivStore.shared.snapshot
        guard settings.isEnabled, phase == .idle else { return }
        // The config this open read: the tour keeps its `tour` or its off switch (for this open's
        // tips and the next launches). Memory only: the config is cached by now.
        tour().rememberConfig()
        // The floating button takes this config's Branding (nothing when it isn't shown).
        FloatingButtonController.shared.applyTheme()
        guard case .open(let serverExcluded, let entryConfig, let display, let buttons) = decision else {
            // The remote off switch: nothing opens and nothing is said (a waiting pin goes too).
            PintivUILog.debug("open ignored: feedback is off for this project")
            entry.tearDown()
            FloatingButtonController.shared.refresh()
            return
        }
        var pinHere: PinHereEntrance?
        if allowsChooser {
            let excluded = settings.isCurrentScreenExcluded || settings.screen.map(serverExcluded.contains) == true
            // What the button does, from the config's `buttons` (as before without them).
            let action = ButtonAction.resolve(request, buttons: buttons)
            let route = EntryRouting.route(action.routingEntry(request), pinWaiting: entry.state == .pinWaiting,
                                           pinsOn: pinsAvailable(servicesProvider()), screenExcluded: excluded)
            // pointOut while "Go to the screen" is open: nothing at all.
            if route == .nothing { return }
            // Feedback opens: a screenshot banner still up goes first.
            FeedbackTriggers.shared.feedbackWillOpen()
            switch route {
            case .nothing:
                return
            case .tapWaitingPin:
                // "Go to the screen" is open: only its × ends it, so open() and pinHere() act as a
                // tap on its pin (feedback on the screen on show; the pin comes back after).
                _ = entry.openFromWaitingPin()
                return
            case .pointOut:
                // The same scene rules as a capture: no foreground scene, nothing shows.
                let scene = sceneProvider()
                if let scene, scene.activationState == .background || scene.activationState == .unattached { return }
                if scene == nil && !allowsWindowWithoutScene { return }
                entry.pointOut(from: request.origin, scene: scene, entry: request.entry)
                return
            case .pinHere:
                pinHere = PinHereEntrance(origin: request.origin)
            case .asOpen:
                switch action {
                case .askFirst(let place):
                    // Ask first: today's sheet, its "Point at the app" following `where`.
                    entry.open(ButtonAction.askFirstEntry(place, boardURL: buttons?.boardURL), scene: sceneProvider(),
                               entry: request.entry)
                    return
                case .asBefore:
                    if entryConfig.mode == .choose {
                        entry.open(entryConfig, scene: sceneProvider(), entry: request.entry)
                        return
                    }
                case .here, .out:
                    // Pins off, or a screen excluded from screenshots: as `pinHere` and
                    // `pointOut` do then, capture on the screen on show.
                    break
                }
            }
        } else {
            // Feedback opens: a screenshot banner still up goes first.
            FeedbackTriggers.shared.feedbackWillOpen()
        }
        let scene = sceneProvider()
        // No foreground scene (opened from the background, or before the first scene connected):
        // nothing could be shown, so nothing opens.
        if let scene, scene.activationState == .background || scene.activationState == .unattached {
            PintivUILog.debug("open ignored: scene not in the foreground")
            return
        }
        if scene == nil && !allowsWindowWithoutScene {
            PintivUILog.debug("open ignored: no foreground scene")
            return
        }
        let start = CACurrentMediaTime()
        generation += 1
        let session = generation
        let services = servicesProvider()
        sessionEntry = request.entry
        pinHereEntrance = pinHere
        // Pins: read once, from the cached config. Off (or no client): 0.2.0's pin mode. A
        // `feature_off` answer earlier in the app's session (same project, host and features):
        // off from the start, with no flash of the pins' controls.
        pinsSetup = services.pins?.pinsSetup() ?? PinsSetup()
        pinsActive = pinsAvailable(services)
        let keyboardVisible = keyboardVisibleProvider()
        pinsKeyboardAtOpen = keyboardVisible
        // Hide in screenshots, from this open's config (the newest: a dashboard change shows now).
        captureHiding = Self.hiding(services.features?.featuresSetup())
        phase = .capturing
        startObservingScene(scene)
        // A text-only send's toast from the last session makes way for this one's overlay.
        SendToastWindow.shared.hide()

        let window = PintivOverlayWindow(scene: scene)
        // The project's Branding (theme and accent colors), from this open's config.
        let theme = PintivBranding.apply(services.features?.featuresSetup().branding ?? .none, to: settings.theme)
        let controller = OverlayViewController(theme: theme, display: display,
                                               orientation: scene?.interfaceOrientation ?? .portrait)
        controller.delegate = self
        // The overlay turns as the app's own screen allows, so the picture, the sheet and the
        // keyboard turn together (and in an app that doesn't turn, nothing does).
        controller.appOrientations = { [weak self] in
            let window = self?.appWindow()
            return OverlayViewController.orientations(of: ScreenName.appRoot(window) != nil ? window : ScreenName.defaultAppWindow())
        }
        // The dock's Images: the system photo picker (no photo-library permission), for
        // the room left of 3.
        controller.onPickImages = { [weak self] controller in
            guard let model = self?.composer else { return }
            let room = ComposerModel.maxImages - model.images.count
            guard room > 0 else { return }
            ImagePickerPresenter().present(from: controller, limit: room) { [weak model] images in
                model?.addImages(images)
                model?.requestFocus()
            }
        }
        // The element under the pin (its outline, VoiceOver's "Move pin") is read from the app's
        // window the screenshot shows.
        controller.elementsWindow = { [weak self] in self?.appWindow() }
        // The areas hidden for an earlier comment belong to this screenshot: the app doesn't
        // scroll under them (and a kept draft's own screenshot isn't the app as it is).
        controller.appScrollAllowed = { [weak self] in
            guard let self else { return false }
            // Nor while a comment held for Undo has marks or hidden areas: they belong to its screenshot.
            return self.sessionHiddenAreas.isEmpty && !self.showsRestoredScreenshot
                && self.heldSend?.drawing?.hasMarks != true
        }
        window.rootViewController = controller
        window.applyPintivAppearance(theme)
        // Shown at once, still transparent: it holds touches so the app can't change under the
        // capture. It is excluded from capture, so it never appears in the screenshot.
        window.isHidden = false
        overlay = window
        FloatingButtonController.shared.refresh()

        // A draft kept from before (closed before Send, a failed send, the app ended): read off the
        // main thread while the screen is captured, then offered in pin mode ("Continue your
        // comment?").
        let sending = services.sending
        draftLookup = Task.detached(priority: .userInitiated) { sending.keptDraft() }
        if keptScreenshot != nil, sending.liveDraft() == nil { keptScreenshot = nil }

        if settings.isCurrentScreenExcluded || settings.screen.map(serverExcluded.contains) == true {
            // At once, never waiting on the disk: a draft kept in this launch opens back in the field
            // (`showTextOnly`); one from an earlier launch waits for the next time pin mode opens.
            showTextOnly(.excludedScreen, start: start)
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            // A scroll in pin mode before this capture's JPEG is ready: the screenshot taken then is
            // the one kept (this one's JPEG is of the screen as it was).
            let firstRefreeze = self.refreezeGeneration
            PintivUILog.debug("capture starts \(Int((CACurrentMediaTime() - start) * 1000)) ms after open")
            var shownEarly = false
            let outcome = await self.captureProvider(scene) { [weak self] bitmap in
                // The masked bitmap, before the JPEG is encoded: show it now.
                guard let self, self.generation == session, self.phase == .capturing else { return }
                shownEarly = true
                PintivUILog.debug("masked image shown \(Int((CACurrentMediaTime() - start) * 1000)) ms after open")
                PintivFailSafe.run(.capture) {
                    self.showScreenshot(UIImage(cgImage: bitmap), controller: controller, start: start, session: session,
                                        services: services)
                }
            }
            guard self.generation == session else { return }
            if shownEarly {
                guard self.phase == .screenshot, self.refreezeGeneration == firstRefreeze else { return }
                if let result = outcome.result {
                    self.screenshotJPEG = result.jpegData
                    PintivFailSafe.run(.capture) {
                        self.screenshotReady(result, image: controller.canvas.imageView.image, scene: scene,
                                             keyboardVisible: keyboardVisible)
                    }
                } else {
                    // The image was drawn but couldn't be encoded: nothing could be sent with it.
                    PintivFailSafe.run(.capture) {
                        controller.releaseScreenshot()
                        self.showTextOnly(.noScreenshot, start: nil)
                    }
                }
                return
            }
            guard self.phase == .capturing else { return }
            guard let result = outcome.result else {
                PintivUILog.debug("no screenshot; text-only")
                PintivFailSafe.run(.capture) { self.showTextOnly(.noScreenshot, start: start) }
                return
            }
            // The capture's own masked bitmap when it has one (no decode); otherwise the JPEG,
            // decoded off the main thread.
            let image: UIImage?
            if let bitmap = result.maskedImage {
                image = UIImage(cgImage: bitmap)
            } else {
                image = await self.decoder(result.jpegData)
            }
            guard self.generation == session, self.phase == .capturing else { return }
            guard let image else {
                PintivFailSafe.run(.capture) { self.showTextOnly(.noScreenshot, start: start) }
                return
            }
            PintivFailSafe.run(.capture) {
                self.showScreenshot(image, controller: controller, start: start, session: session, services: services)
            }
            // A failure just now closed the session (pintiv's fail-safe): the JPEG isn't kept.
            guard self.generation == session, self.phase == .screenshot else { return }
            self.screenshotJPEG = result.jpegData
            PintivFailSafe.run(.capture) {
                self.screenshotReady(result, image: image, scene: scene, keyboardVisible: keyboardVisible)
            }
        }
    }

    /// The masked JPEG is ready: kept for the composer (and given to it if the pin came first).
    private func screenshotReady(_ result: PintivCaptureResult, image: UIImage?, scene: UIWindowScene?, keyboardVisible: Bool) {
        guard phase == .screenshot, let image, !showsRestoredScreenshot else { return }
        let width = CGFloat(max(1, result.width)), height = CGFloat(max(1, result.height))
        let appMasks = result.maskRects.map {
            CGRect(x: $0.minX / width, y: $0.minY / height, width: $0.width / width, height: $0.height / height)
        }
        let screenshot = ComposerScreenshot(baseJPEG: result.jpegData, baseImage: image, appMasks: appMasks)
        var metadata = Self.captureMetadata(width: result.width, height: result.height, scene: scene,
                                            keyboardVisible: keyboardVisible)
        metadata.screenshotHiding = captureHiding.rawValue
        capturedScreenshot = screenshot
        captureMetadata = metadata
        composer?.attachScreenshot(screenshot, capture: metadata)
    }

    /// `meta.capture` for the submission.
    static func captureMetadata(width: Int, height: Int, scene: UIWindowScene?, keyboardVisible: Bool) -> CaptureMetadata {
        let window = scene?.windows.first { $0.isKeyWindow && !($0 is PintivOverlayWindow) }
            ?? scene?.windows.first { !($0 is PintivOverlayWindow) }
        let landscape = scene?.interfaceOrientation.isLandscape ?? (width > height)
        return CaptureMetadata(width: width, height: height, orientation: landscape ? .landscape : .portrait,
                               scale: Double(scene?.screen.scale ?? 1),
                               safeAreaTop: Double(window?.safeAreaInsets.top ?? 0),
                               safeAreaBottom: Double(window?.safeAreaInsets.bottom ?? 0),
                               keyboardVisible: keyboardVisible)
    }

    // MARK: The composer

    private func makeComposer(draft: Draft, screenshot: ComposerScreenshot?,
                              services: FeedbackServices) -> ComposerModel {
        let model = ComposerModel(services: services, draft: draft, screenshot: screenshot)
        model.pinsOn = pinsActive
        let session = generation
        model.onSendRequested = { [weak self, weak model] in
            guard let self, let model, self.generation == session, self.composer === model else { return }
            self.dockSend(model)
        }
        model.onUpvoteInsteadRequested = { [weak self, weak model] item in
            guard let self, let model, self.generation == session, self.composer === model else { return }
            self.upvoteInstead(model, item: item)
        }
        model.onScreenshotRemoved = { [weak self] in
            guard let self, self.generation == session, self.phase == .screenshot else { return }
            self.overlayController?.releaseScreenshot()
            self.showTextOnly(.userChoice, start: nil)
        }
        composer = model
        return model
    }

    /// Opens the composer with a kept draft, without a new screenshot.
    @inline(never)
    private func restore(_ draft: Draft, services: FeedbackServices, start: CFTimeInterval, emits: Bool = true,
                         kept given: KeptState?? = nil) {
        let kept = given ?? keptScreenshotState(for: draft.id)
        let model = makeComposer(draft: draft, screenshot: nil, services: services)
        if let painted = draft.screenshot {
            // Decoded off the main thread: the draft's JPEG (with the customer's masks) for the
            // thumbnail, and the captured one for the review, so its masks stay undoable.
            let base = kept?.baseJPEG ?? painted
            let session = generation
            let decoder = decoder
            Task { @MainActor [weak self, weak model] in
                let paintedImage = await decoder(painted)
                let baseImage = base == painted ? paintedImage : await decoder(base)
                guard let self, let model, self.generation == session, let paintedImage, let baseImage else { return }
                let masks = base == painted ? [] : (kept?.customerMasks ?? [])
                model.restoreScreenshot(ComposerScreenshot(baseJPEG: base, baseImage: baseImage,
                                                           appMasks: kept?.appMasks ?? [], customerMasks: masks,
                                                           paintedImage: paintedImage))
            }
        }
        if emits { PintivStore.shared.emit(.draftRestored) }
        showTextOnly(.restoredDraft, start: start)
        if let email = kept?.pendingCodeEmail, let since = kept?.pendingCodeSince,
           services.clock.now().timeIntervalSince(since) < Self.codeLifetime {
            model.openSignIn(resumingCodeFor: email)
        }
    }

    private func showScreenshot(_ image: UIImage, controller: OverlayViewController, start: CFTimeInterval,
                                session: Int, services: FeedbackServices) {
        guard let cgImage = image.cgImage else {
            showTextOnly(.noScreenshot, start: start)
            return
        }
        phase = .screenshot
        takeKey()
        controller.showScreenshot(image, pixelSize: CGSize(width: cgImage.width, height: cgImage.height))
        startPins(on: controller, services: services)
        startDrawing(on: controller, services: services)
        startSandboxSamples(on: controller, services: services)
        // pinHere: the tint and border spread from the app's button, then the prompt points at it.
        if let pinHereEntrance { controller.startPinHere(origin: pinHereEntrance.origin) }
        didBecomeVisible(start: start, session: session)
        if let lookup = draftLookup {
            draftLookup = nil
            offerKeptDraft(lookup, session: session)
        }
    }

    // MARK: A kept draft ("Continue your comment?")


    /// What restores a kept draft's screenshot as it was (its masks still undoable), when it is
    /// `draftId`'s; taken once.
    @_optimize(size)
    func keptScreenshotState(for draftId: UUID) -> KeptState? {
        let kept = keptScreenshot?.draftId == draftId ? keptScreenshot : nil
        keptScreenshot = nil
        return kept
    }

    /// Continue on a draft with no screenshot: the comment comes back in the field (text only).
    /// `kept`: its kept state, already taken by Continue.
    @_optimize(size)
    func restoreTextOnly(_ draft: Draft, services: FeedbackServices, kept: KeptState?) {
        guard isOpen, composer == nil else { return }
        overlayController?.releaseScreenshot()
        restore(draft, services: services, start: CACurrentMediaTime(), emits: false, kept: .some(kept))
    }

    /// Continue: pin mode shows the draft's own masked screenshot (the one it will send, with its
    /// hidden areas), its pin where it was, and the dock with the comment, images and marks.
    @_optimize(size)
    func restoreInPinMode(_ draft: Draft, screenshot: ComposerScreenshot, image: UIImage, pixelSize: CGSize,
                          services: FeedbackServices, kept: KeptState?) {
        guard let controller = overlayController, phase == .screenshot, composer == nil else { return }
        // A scroll under way (or its screenshot being taken) ends: the draft's screenshot is the one on show.
        refreezeGeneration += 1
        controller.endAppLive()
        controller.showScreenshot(image, pixelSize: pixelSize)
        // The draft's marks come back on the drawing, so drawing again (or dropping the pin again)
        // keeps them. Its hidden areas are already in its screenshot's pixels.
        controller.restoreDrawing(annotations: draft.annotations)
        // The app's window may show something else now: no outline and no "Move pin" on this image.
        controller.elementsWindow = nil
        // The screen captured at this open isn't the one on show any more: its late JPEG is ignored.
        showsRestoredScreenshot = true
        // The picture is the draft's screen's: a comment started on it after this one is that screen's
        // too, and the pins of the screen the person is on now don't belong on it.
        restoredScreenId = draft.screenId
        restoredPin = draft.pin.map { CGPoint(x: $0.x, y: $0.y) }
        if draft.screenId != ScreenName.current(appWindow: appWindow()) { controller.endPinsMode() }
        capturedScreenshot = screenshot
        screenshotJPEG = draft.screenshot
        captureMetadata = draft.capture
        let model = makeComposer(draft: draft, screenshot: screenshot, services: services)
        controller.restoreComment(model, pin: draft.pin.map { CGPoint(x: $0.x, y: $0.y) })
        emitComposerShown()
        CommentEvents.fieldOpened()
        PintivAccessibility.announce(DockStrings.undone)
        if let email = kept?.pendingCodeEmail, let since = kept?.pendingCodeSince,
           services.clock.now().timeIntervalSince(since) < Self.codeLifetime {
            model.openSignIn(resumingCodeFor: email)
        }
    }

    private func showTextOnly(_ reason: TextOnlyReason, start: CFTimeInterval?) {
        guard let controller = overlay?.rootViewController as? OverlayViewController else { return }
        // No pin mode for this open (an excluded screen, no screenshot): a kept draft comes back in
        // the field as before, rather than being offered.
        if composer == nil, reason == .excludedScreen || reason == .noScreenshot {
            let services = servicesProvider()
            if let draft = services.sending.liveDraft(), !services.sending.isSubmitting(draftId: draft.id),
               !HeldUpvote.givingUp.contains(draft.id) {
                draftLookup = nil
                restore(draft, services: services, start: start ?? CACurrentMediaTime())
                return
            }
        }
        let wasVisible = phase == .screenshot || { if case .textOnly = phase { return true }; return false }()
        screenshotJPEG = nil
        capturedScreenshot = nil
        phase = .textOnly(reason)
        takeKey()
        controller.showTextOnly()
        let model: ComposerModel
        if let composer {
            model = composer
            if reason != .restoredDraft { model.dropScreenshot() }
        } else {
            let services = servicesProvider()
            let draft = services.sending.createDraft(screenshot: nil, capture: nil, screenId: ScreenName.current(appWindow: appWindow()))
            model = makeComposer(draft: draft, screenshot: nil, services: services)
        }
        controller.showComposer(model)
        controller.raiseSheet()
        if !wasVisible, let start { didBecomeVisible(start: start, session: generation) }
        // Queued on the main queue, so it comes after `opened` (sent once the overlay's frame is on
        // screen, possibly still queued): once per session.
        let session = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == session, self.isOpen else { return }
            if self.composerShownGeneration != self.generation { CommentEvents.fieldOpened() }
            self.emitComposerShown()
        }
    }

    private var composerShownGeneration = -1

    /// `composerShown`, once per session.
    private func emitComposerShown() {
        guard composerShownGeneration != generation else { return }
        composerShownGeneration = generation
        PintivStore.shared.emit(.composerShown)
    }

    private func didBecomeVisible(start: CFTimeInterval, session: Int) {
        // Measured once the frame showing the overlay is committed.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == session, self.isOpen else { return }
            let milliseconds = (CACurrentMediaTime() - start) * 1000
            self.lastOpenToVisibleMilliseconds = milliseconds
            PintivUILog.debug("overlay visible after \(Int(milliseconds)) ms")
            PintivStore.shared.emit(.opened, properties: PintivEventProperties(entry: self.sessionEntry.rawValue,
                                                                                haptics: Haptics.isEnabled,
                                                                                placementNamed: self.sessionEntry == .placement))
        }
    }

    // MARK: Usage analytics

    /// While closing: the flow's state just before the close (so `cancelled` carries the step it
    /// was left at).
    private var closingUsageState: UsageFlowState?

    /// The open flow's step and screens, for its usage events; nil when feedback is closed.
    var usageState: UsageFlowState? { closingUsageState ?? liveUsageState() }

    private func liveUsageState() -> UsageFlowState? {
        guard phase != .idle else { return nil }
        // Screenshot mode covers its screen even while the composer's copy is still being encoded;
        // otherwise the composer says (text only, a removed screenshot, a restored draft's).
        let screens = phase == .screenshot || composer?.hasScreenshot == true ? 1 : 0
        return UsageFlowState(step: liveUsageStep(), screens: screens)
    }

    private func liveUsageStep() -> UsageStep {
        if overlayController?.drawing?.isOpen == true { return .draw }
        if case .textOnly = phase { return .comment }
        if composer != nil, composerShownGeneration == generation { return .comment }
        return .pin
    }

    // MARK: Closing

    func cancel() {
        close(.cancelled)
    }

    /// Closes the session: the overlay goes, the screenshot is freed, and the draft is dropped or
    /// kept as `kind` says. Back to where the person was (the app's key window and keyboard).
    func close(_ kind: CloseKind) {
        // A drop (`reset()`, a host switch, `isEnabled = false`, the fail-safe): a text-only send's
        // toast goes too, open session or not.
        if kind == .dropped { SendToastWindow.shared.hide() }
        // The threads' unsent words: a drop or pintiv turned off takes them all (they are never
        // the next person's); the app leaving keeps them as they are; × and Done keep only those the
        // server hasn't confirmed.
        if kind == .dropped || kind == .turnedOff {
            ThreadUnsent.shared.dropAll()
        } else if phase != .idle, kind != .appLeft {
            ThreadUnsent.shared.feedbackClosed()
        }
        // Pin mode closing: a notice's Open that only pin mode could follow goes (once it's closed).
        if phase != .idle, kind != .dropped, kind != .turnedOff {
            DispatchQueue.main.async { PintivFailSafe.run(.other) { ThreadUnsent.refreshNoticeOpen() } }
        }
        guard phase != .idle else {
            // Nothing on screen, but an open may be waiting for its config: a drop (`reset()`, a
            // host switch, pintiv turned off) drops it too, so it never opens afterwards.
            if kind == .dropped || kind == .turnedOff {
                generation += 1
                // So a new open isn't turned away while the dropped one's wait runs out.
                isWaitingForConfig = false
            }
            return
        }
        // An upvote given instead of a comment: the comment is dropped for good (the vote stays).
        if let held = heldUpvote {
            heldUpvote = nil
            held.finish()
        }
        // A comment held for Undo: sent now (the person moved on), dropped with a reset, or kept
        // on the device unsent when the app turned pintiv off.
        var keptHeld: KeptState?
        if let held = heldSend {
            heldSend = nil
            if kind == .dropped {
                // Kept on the device for its sender (it was told "Sent"): its copy written at the
                // tap becomes a saved report. A reset or another person kept it already.
                held.model.services.sending.keepHeld(draftId: held.draftId)
                held.drop()
                held.model.services.sending.removeDraft(id: held.draftId)
                held.model.invalidate()
            } else if kind == .turnedOff {
                // Still waiting: taken back, never sent, and kept as the kept draft. Already on its
                // way: the network's own check stops it before it goes.
                if held.undo() {
                    held.record?.markDeleted()
                    keptHeld = keep(held.model, sending: held.model.services.sending)
                }
                held.model.invalidate()
            } else {
                held.commit()
            }
        }
        // Where the flow was, for the close's usage events (`cancelled`'s `step`), read before
        // anything goes.
        closingUsageState = liveUsageState()
        let usageFlow = UsageAnalytics.shared.flowToken
        generation += 1
        phase = .idle
        pinHereEntrance = nil
        screenshotJPEG = nil
        capturedScreenshot = nil
        captureMetadata = nil
        draftLookup = nil
        showsRestoredScreenshot = false
        restoredScreenId = nil
        restoredPin = nil
        pinsActive = false
        pinsSetup = PinsSetup()
        lastCloseKind = kind
        // Sent, for "Go to the screen": a comment sent from the dock in this session and not
        // undone (its send may still run in the network layer). A drop (`reset()`, a host switch)
        // never counts.
        let delivered = deliveredCount > 0 && kind != .dropped && kind != .turnedOff
        deliveredCount = 0
        sentInSession = false
        sessionHiddenAreas = []
        refreezeGeneration += 1
        // The comment taken back from its Undo seconds is the one kept (no other is being written).
        if let keptHeld, composer == nil { keptScreenshot = keptHeld }
        if let model = composer {
            defer { model.invalidate() }
            let sending = model.services.sending
            switch kind {
            case .cancelled, .appLeft, .turnedOff:
                // Closed before Send (×, Esc, the app leaving): a comment is kept for 24 hours, on
                // disk too, and offered back the next time pin mode opens.
                if model.trimmedComment.isEmpty {
                    sending.removeDraft(id: model.draftId)
                    keptScreenshot = nil
                } else {
                    keptScreenshot = keep(model, sending: sending)
                }
            case .sent, .dropped:
                keptScreenshot = nil
            }
        }
        composer = nil
        if let window = overlay {
            (window.rootViewController as? OverlayViewController)?.tearDown()
            window.isHidden = true
            window.rootViewController = nil
        }
        overlay = nil
        stopObservingScene()
        restoreKey()
        FloatingButtonController.shared.refresh()
        if kind == .cancelled || kind == .appLeft { PintivStore.shared.emit(.cancelled) }
        // The flow ends here, after its last event: what follows (the pick-screen pin coming back,
        // a tour tip) isn't part of it.
        closingUsageState = nil
        UsageAnalytics.shared.feedbackClosed(token: usageFlow)
        // Opened from "Go to the screen": its pin (and ×) come back, ready for more.
        entry.feedbackClosed(sent: delivered, appLeft: kind == .appLeft)
        // A where-to-find tip may show later (not now: pintiv's pin may be up).
        tour().feedbackDidClose()
    }

    /// Keeps the composer's draft for 24 hours and notes what restores it as it was. A screenshot
    /// whose new masks are still being painted is dropped from the draft rather than kept without
    /// them.
    private func keep(_ model: ComposerModel, sending: FeedbackSending) -> KeptState {
        var state = KeptState(draftId: model.draftId)
        if model.isPreparingScreenshot {
            sending.updateDraft(id: model.draftId) { draft in
                draft.screenshot = nil
                draft.capture = nil
                draft.pin = nil
                draft.anchor = nil
            }
        } else if let screenshot = model.screenshot {
            state.baseJPEG = screenshot.baseJPEG
            state.appMasks = screenshot.appMasks
            state.customerMasks = screenshot.customerMasks
        }
        if let email = model.signIn?.pendingCodeEmail {
            state.pendingCodeEmail = email
            state.pendingCodeSince = model.services.clock.now()
        }
        sending.keepDraft(id: model.draftId)
        return state
    }

    /// Forgets a kept draft's screenshot (`Pintiv.reset()`).
    func forgetKeptDraft() {
        keptScreenshot = nil
    }

    // MARK: Key window

    /// Makes the overlay key, so VoiceOver and the keyboard follow it, after noting what was key
    /// and which view had the keyboard, to give them back on Cancel. Done after the capture, so
    /// the screenshot shows the app exactly as it was.
    private func takeKey() {
        guard let overlay, !overlay.isKeyWindow else { return }
        let windows = overlay.windowScene?.windows ?? []
        previousKeyWindow = windows.first { $0.isKeyWindow && $0 !== overlay }
        previousFirstResponder = UIResponder.pintivCurrentFirstResponder()
        overlay.makeKey()
        (overlay.rootViewController as? OverlayViewController)?.takeFirstResponder()
    }

    private func restoreKey() {
        if let window = previousKeyWindow, !window.isHidden {
            window.makeKey()
        }
        if let responder = previousFirstResponder, responder.canBecomeFirstResponder {
            _ = responder.becomeFirstResponder()
        }
        previousKeyWindow = nil
        previousFirstResponder = nil
    }

    /// Closes any open session and drops the test seams. For tests.
    func resetForTests() {
        OverlayViewController.lastSeenKeyboard = 0
        OverlayViewController.lastSeenKeyboardSize = .zero
        OverlayViewController.keyboardBySize = []
        if isOpen { cancel() }
        // The threads' unsent words are one test's own.
        ThreadUnsent.shared.dropAll()
        SendToastWindow.shared.hide()
        lastOpenToVisibleMilliseconds = nil
        keptScreenshot = nil
        lastCloseKind = nil
        sessionEntry = .open
        pinHereEntrance = nil
        servicesProvider = { .live }
        sceneProvider = { PintivCapture.preferredScene() }
        captureProvider = { scene, onMasked in await FeedbackSession.liveCapture(scene, onMasked) }
        FeedbackSession.windowCapture = { options, scene, onMasked in
            await PintivCapture.capture(options, in: scene, onMasked: onMasked)
        }
        captureHiding = .standard
        decoder = { data in await ScreenshotDecoder.decode(data) }
        allowsWindowWithoutScene = false
        immediateDecision = { NetworkBridge.network.immediateOpenDecision() }
        awaitedDecision = { await NetworkBridge.network.openDecision() }
        freshDecision = FeedbackSession.liveFreshDecision
        placementDecisions = FeedbackSession.livePlacementDecisions
        followOnFreshDecision = FeedbackSession.liveFollowOnFreshDecision
        isWaitingForConfig = false
        hasAskedToOpen = false
        pinsGate = { PinsGate.isOn($0, environment: PinsGate.currentEnvironment) }
        reviewBuildKind = { NetworkBridge.currentBuildKind }
        anchorCapture = { point, window in PinAnchorCapture.capture(atNormalized: point, in: window) }
        appWindowProvider = nil
        keyboardVisibleProvider = { UIResponder.pintivCurrentFirstResponder() is UITextInput }
        pinsKeyboardAtOpen = false
        heldSend = nil
        heldUpvote = nil
        HeldUpvote.givingUp = []
        sentInSession = false
        deliveredCount = 0
        sessionHiddenAreas = []
        HeldSend.delay = 5
        PinsSessionState.shared.reset()
        entry.resetForTests()
        entry = .shared
        tour = { TourCoordinator.shared }
    }

    // MARK: The scene leaving the foreground

    /// While a session is open: the screenshot is covered as soon as the scene starts to leave the
    /// foreground (before iOS takes its app-switcher snapshot, so the screenshot never reaches
    /// that snapshot on disk), shown again when it comes back, and the session is closed when the
    /// scene goes to the background or disconnects.
    private func startObservingScene(_ scene: UIWindowScene?) {
        stopObservingScene()
        let center = NotificationCenter.default
        // `observe` runs here only (it holds `self` while this method runs); each observer holds the
        // session weakly.
        let observe = { [self] (name: Notification.Name, action: @escaping @MainActor (FeedbackSession) -> Void) in
            self.sceneObservers.append(center.addObserver(forName: name, object: scene, queue: .main) { [weak self] _ in
                PintivFailSafe.onMain(.sheet) {
                    guard let self else { return }
                    action(self)
                }
            })
        }
        observe(UIScene.willDeactivateNotification) { $0.overlayController?.setScreenshotCovered(true) }
        observe(UIScene.didActivateNotification) { $0.overlayController?.setScreenshotCovered(false) }
        observe(UIScene.didEnterBackgroundNotification) { $0.closeWithoutUser() }
        observe(UIScene.didDisconnectNotification) { $0.closeWithoutUser() }
    }

    private func stopObservingScene() {
        sceneObservers.forEach { NotificationCenter.default.removeObserver($0) }
        sceneObservers = []
    }

    var overlayController: OverlayViewController? { overlay?.rootViewController as? OverlayViewController }

    /// Closes the session when the app leaves it (background, scene closed): same as Cancel.
    private func closeWithoutUser() {
        guard isOpen else { return }
        PintivUILog.debug("scene left the foreground; closing")
        close(.appLeft)
    }

    // MARK: A fresh config, while feedback is open

    /// A fetched config changed what shows (`LiveConfig`): the overlay takes its Branding and
    /// `display` now. Feedback turned off, or pins, closes (or leaves pin mode) only once nobody
    /// is typing: until then it waits, and is looked at again when they send or close a thread
    /// (closing the overlay needs nothing more).
    func freshConfig(animated: Bool) {
        guard isOpen, let controller = overlayController else { return }
        let services = servicesProvider()
        let setup = services.features?.featuresSetup()
        let theme = PintivBranding.apply(setup?.branding ?? .none, to: PintivStore.shared.read(\.theme))
        var display = controller.display
        if case .open(_, _, let fresh, _) = immediateDecision() { display = fresh }
        controller.restyle(theme: theme, display: display, animated: animated)
        if let setup { composer?.apply(statuses: setup.statuses) }
        if let pins = services.pins?.pinsSetup() { controller.pinsMode?.apply(statuses: pins.statuses) }
        // On the main queue's next turn: never inside the thread's own close.
        controller.onThreadChanged = {
            DispatchQueue.main.async { PintivFailSafe.onMain(.config) { FeedbackSession.shared.applyFeaturesTurnedOff() } }
        }
        applyFeaturesTurnedOff()
    }

    /// Whether the person is writing something now: a comment or images in the dock, or a reply
    /// or an edit in a pin's thread.
    var isTyping: Bool {
        if let composer, !composer.trimmedComment.isEmpty || !composer.images.isEmpty { return true }
        if let thread = overlayController?.pinsMode?.threadModel {
            if !thread.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !thread.replyImages.isEmpty {
                return true
            }
            if thread.editState == .editing || thread.editState == .saving || thread.replyState == .sending { return true }
        }
        // App Review's thread: a reply being written.
        if let review = overlayController?.pinsMode?.reviewThreadModel,
           !review.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    /// Feedback or pins turned off by the config in use: done now unless someone is typing.
    func applyFeaturesTurnedOff() {
        guard isOpen, let controller = overlayController, !isTyping else { return }
        let services = servicesProvider()
        if services.features?.featuresSetup().remoteOff == true {
            PintivUILog.debug("feedback turned off while open; closing")
            close(.cancelled)
            return
        }
        if pinsActive, !pinsAvailable(services) {
            PintivUILog.debug("pins turned off while open")
            controller.pinsFeatureTurnedOff()
        }
    }
}

extension FeedbackSession: OverlayViewControllerDelegate {
    func overlayDidCancel() {
        // × after Send with no new comment open: the comments are on their way, so it closes as
        // sent (not counted as abandoned).
        if composer == nil, sentInSession {
            close(.sent)
            return
        }
        cancel()
    }

    func overlayDidChooseNoScreenshot() {
        guard phase == .screenshot else { return }
        (overlay?.rootViewController as? OverlayViewController)?.releaseScreenshot()
        showTextOnly(.userChoice, start: nil)
    }

    func overlayDidPlacePin() {
        guard phase == .screenshot, let controller = overlayController else { return }
        // Dropped again after the dock was swiped down: a re-drop, not a second pin.
        if let via = controller.pendingRedrop, composer != nil {
            CommentEvents.pinRedropped(via: via)
        } else {
            PintivStore.shared.emit(.pinPlaced)
        }
        if composer == nil {
            // A new comment: the one held for Undo sends now (the draft is read before the new
            // one replaces it), and one given up for an upvote goes for good.
            heldUpvote?.finish()
            heldSend?.commit()
            overlayController?.hideUndoToast()
            // A new comment: "Continue your comment?" goes (the kept draft stays for next time).
            controller.hideDraftOffer()
            let model = makeScreenshotComposer()
            model.setPin(controller.pin.position)
            updateAnchor(controller.pin.position)
            model.setDrawing(controller.drawingOutput)
            controller.showComposer(model)
            emitComposerShown()
            CommentEvents.fieldOpened()
        } else {
            composer?.setPin(controller.pin.position)
            updateAnchor(controller.pin.position)
            composer?.setDrawing(controller.drawingOutput)
        }
    }

    /// The drawing's Done: the composer gets the marks; without one (it went meanwhile), one opens
    /// as after a pin, with the marks and no pin (a submission with marks and no pin is valid).
    func overlayDidTapDrawingDone() {
        guard phase == .screenshot, let controller = overlayController else { return }
        if let composer {
            composer.setDrawing(controller.drawingOutput)
            return
        }
        heldUpvote?.finish()
        heldSend?.commit()
        controller.hideUndoToast()
        controller.hideDraftOffer()
        let model = makeScreenshotComposer()
        model.setDrawing(controller.drawingOutput)
        controller.showComposer(model)
        emitComposerShown()
        CommentEvents.fieldOpened()
    }

    /// "Comment on the whole screen": a new comment with no pin, about the whole screen (its
    /// screenshot, images and drawing as for a pinned one); or the comment whose pin was lifted to
    /// drop again turns into one.
    func overlayDidStartWholeScreen() {
        guard phase == .screenshot, let controller = overlayController else { return }
        if let composer {
            composer.setWholeScreen(true)
            updateAnchor(nil)
            return
        }
        heldUpvote?.finish()
        heldSend?.commit()
        controller.hideUndoToast()
        controller.hideDraftOffer()
        let model = makeScreenshotComposer()
        model.setWholeScreen(true)
        model.setDrawing(controller.drawingOutput)
        controller.showComposer(model)
        emitComposerShown()
        CommentEvents.fieldOpened()
    }

    /// A composer for the screenshot on show (its JPEG joins it when it is ready), with a pin placed.
    private func makeScreenshotComposer() -> ComposerModel {
        let services = servicesProvider()
        let draft = services.sending.createDraft(screenshot: capturedScreenshot?.baseJPEG,
                                                 capture: capturedScreenshot == nil ? nil : captureMetadata,
                                                 screenId: showsRestoredScreenshot
                                                     ? restoredScreenId : ScreenName.current(appWindow: appWindow()))
        let model = makeComposer(draft: draft, screenshot: capturedScreenshot, services: services)
        // The areas hidden for earlier comments on this screenshot stay hidden (painted before
        // this one can be sent).
        if !sessionHiddenAreas.isEmpty, model.screenshot != nil {
            model.applyReview(customerMasks: sessionHiddenAreas)
        }
        return model
    }

    func overlayPinDidChange(_ position: CGPoint?) {
        guard phase == .screenshot else { return }
        composer?.setPin(position)
        updateAnchor(position)
    }

    /// The app started to scroll under pin mode: the screenshot kept for the comment is no longer
    /// the screen (whatever starts a comment before the new one is ready gets the new one when it
    /// is), and a screenshot still being taken after an earlier scroll, or the first one's JPEG,
    /// is let go.
    @_optimize(size)
    func overlayDidStartAppScroll() {
        guard phase == .screenshot else { return }
        refreezeGeneration += 1
        screenshotJPEG = nil
        capturedScreenshot = nil
        captureMetadata = nil
    }

    /// The app scrolled under pin mode and settled: a new masked screenshot of where it is now
    /// takes the frozen one's place (and the composer's, for the comment the next tap starts). The
    /// masked bitmap shows as soon as it's painted; the JPEG follows. With none, text only.
    @_optimize(size)
    func overlayDidSettleAppScroll() {
        guard phase == .screenshot, let controller = overlayController else { return }
        let session = generation
        refreezeGeneration += 1
        let refreeze = refreezeGeneration
        let scene = overlay?.windowScene ?? sceneProvider()
        // The old screenshot is no longer what shows: a pin dropped before the new JPEG is ready
        // gets the new one when it is (never the old one).
        screenshotJPEG = nil
        capturedScreenshot = nil
        captureMetadata = nil
        let current = { [weak self] in
            guard let self else { return false }
            return self.generation == session && self.refreezeGeneration == refreeze && self.phase == .screenshot
        }
        // The overlay's controller is held weakly through the waits and the capture: a session closed
        // meanwhile frees it (and its frozen screenshot) at once, not when the capture returns.
        Task { @MainActor [weak self, weak controller] in
            guard let self else { return }
            var shown = false
            let onMasked: @MainActor (CGImage) -> Void = { [weak controller] bitmap in
                guard current(), let controller else { return }
                shown = true
                PintivFailSafe.run(.capture) {
                    controller.refreeze(UIImage(cgImage: bitmap), pixelSize: CGSize(width: bitmap.width, height: bitmap.height))
                }
            }
            // One capture at a time: a capture let go (an earlier scroll's, or the first JPEG) may
            // still hold the slot for a moment. Asked again, a bounded number of times.
            var outcome = PintivCaptureOutcome.unavailable(.busy)
            for attempt in 0...Self.refreezeBusyRetries {
                if attempt > 0 { try? await Task.sleep(nanoseconds: Self.refreezeBusyWait) }
                guard current() else { return }
                outcome = await self.captureProvider(scene, onMasked)
                guard case .unavailable(.busy) = outcome else { break }
            }
            guard current(), let controller else { return }
            guard let result = outcome.result else {
                PintivUILog.debug("no screenshot after the scroll; text-only")
                PintivFailSafe.run(.capture) {
                    controller.refreezeFailed()
                    controller.releaseScreenshot()
                    self.showTextOnly(.noScreenshot, start: nil)
                }
                return
            }
            // The masked bitmap shows as soon as it's painted (`onMasked`); a capture that gave it only
            // with the result (no early callback) shows it now. Never the JPEG decoded again.
            if !shown, let bitmap = result.maskedImage {
                PintivFailSafe.run(.capture) {
                    controller.refreeze(UIImage(cgImage: bitmap), pixelSize: CGSize(width: bitmap.width, height: bitmap.height))
                }
                shown = controller.canvas.imageView.image != nil
            }
            guard shown, let image = controller.canvas.imageView.image else {
                PintivFailSafe.run(.capture) {
                    controller.refreezeFailed()
                    controller.releaseScreenshot()
                    self.showTextOnly(.noScreenshot, start: nil)
                }
                return
            }
            guard current() else { return }
            self.screenshotJPEG = result.jpegData
            PintivFailSafe.run(.capture) {
                self.screenshotReady(result, image: image, scene: scene, keyboardVisible: false)
            }
        }
    }

    func overlayPinsDidTurnOff() {
        guard pinsActive else { return }
        // 0.2.0's pin mode from here: no Remove under the thumbnail and no anchor (one already
        // set is cleared); the next opens start that way too, while the answer holds.
        pinsActive = false
        let store = PintivStore.shared
        PinsSessionState.shared.recordFeatureOff(projectKey: store.read(\.projectKey), apiHost: store.read(\.apiHost),
                                                 feature: pinsSetup.feature)
        composer?.pinsOn = false
        composer?.setAnchor(nil)
    }
}

/// Decodes the masked JPEG for display, off the main thread. Memory only.
enum ScreenshotDecoder {
    private static let queue = DispatchQueue(label: "pintiv.feedback.decode", qos: .userInitiated)

    static func decode(_ data: Data) async -> UIImage? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let image = UIImage(data: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                // Decodes now, here, instead of on the main thread at first draw.
                continuation.resume(returning: image.preparingForDisplay() ?? image)
            }
        }
    }
}

extension UIResponder {
    private static weak var pintivFoundResponder: UIResponder?

    /// The current first responder (for example the text field with the keyboard up), found by
    /// sending a no-op action up the responder chain. Main thread only.
    static func pintivCurrentFirstResponder() -> UIResponder? {
        pintivFoundResponder = nil
        UIApplication.shared.sendAction(#selector(UIResponder.pintiv_noteFirstResponder(_:)), to: nil, from: nil, for: nil)
        let found = pintivFoundResponder
        pintivFoundResponder = nil
        return found
    }

    @objc func pintiv_noteFirstResponder(_ sender: Any?) {
        UIResponder.pintivFoundResponder = self
    }
}

// MARK: Send in the dock, Undo, Done

extension FeedbackSession: OverlaySentDelegate {
    /// The dock's Send: the keyboard drops, the pin becomes the person's own, and the toast says
    /// "Sent. Tap anywhere for another." (or, offline, "Saved on your device. We'll send it when
    /// you're back online.") with Undo for 5 seconds; the upload waits until then and runs out of
    /// sight (retries and saving for later included). Only a refusal is said after the fact. With a
    /// screenshot, pin mode stays on for the next comment.
    func dockSend(_ model: ComposerModel) {
        guard isOpen, let controller = overlayController else { return }
        heldSend?.commit()
        let offline = PintivReachability.shared.isOffline
        let held = HeldSend(model: model, pin: phase == .screenshot ? model.pin : nil, showedOffline: offline,
                            services: model.services)
        let session = generation
        // Its pin works at once: its thread from its own words, Edit and Delete.
        let record = held.pin.map { SentPin.sending(model, at: $0) }
        held.onCommitted = { [weak self, weak held] in
            held?.record?.committed()
            if let held { CommentEvents.sent(held.model, drawing: held.drawing) }
            // A test report is on its way: the sandbox samples are done for this key (the
            // server's `sandboxSamples` turns false; a cached config may still say true).
            SandboxSamples.noteReportSent(projectKey: PintivStore.shared.read(\.projectKey))
            guard let self, let held, self.generation == session else { return }
            if self.heldSend === held {
                // Text only: nothing more to point at; feedback closes once it is on its way, and
                // "Sent. Tap anywhere for another." stays a little longer in a window of its own
                // (the app is usable under it). The upload runs out of sight.
                if case .textOnly = self.phase {
                    if held.toastGeneration != nil {
                        held.toastGeneration = nil
                        let window = SendToastWindow.shared.show(DockStrings.sentTapAgain, scene: self.overlay?.windowScene)
                        held.windowToastGeneration = window
                        let clock = held.model.services.clock
                        Task {
                            try? await clock.sleep(seconds: Self.sentToastSeconds)
                            SendToastWindow.shared.hide(generation: window)
                        }
                    }
                    self.overlayController?.hideUndoToast()
                    self.heldSend = nil
                    self.close(.sent)
                } else {
                    // The toast goes with the hold, as before: nothing changes when pintiv answers.
                    self.overlayController?.hideUndoToast()
                }
            }
        }
        held.onResult = { [weak self, weak held] outcome in
            guard let held else { return }
            held.record?.ended(outcome)
            self?.heldSendFinished(held, outcome: outcome, session: session)
        }
        heldSend = held
        sentInSession = true
        if !offline { deliveredCount += 1 }
        if let hidden = model.screenshot?.customerMasks, !hidden.isEmpty {
            sessionHiddenAreas = CustomerMaskPainter.capped(sessionHiddenAreas + hidden.filter { !sessionHiddenAreas.contains($0) })
        }
        composer = nil
        // A feature the config turned off while they typed goes now (after this send).
        defer { DispatchQueue.main.async { PintivFailSafe.onMain(.config) { FeedbackSession.shared.applyFeaturesTurnedOff() } } }
        // "Sent. Tap anywhere for another." with Undo from the moment of Send (pin mode stays on;
        // text only carries it on in a window of its own); the upload and its retries run out of
        // sight, and nothing changes when pintiv answers. Offline, the saved line from the start.
        // Text only (What's sent turned the screenshot off) or about the whole screen: no spot,
        // so no "your comment" pin is left.
        let sent = controller.commentSent(toast: offline ? DockStrings.savedOffline : DockStrings.sentTapAgain,
                                          style: offline ? .sent : .flow,
                                          leavesPin: !model.isScreenshotOff && !model.wholeScreen, record: record)
        if sent.addedPin, let record {
            held.record = record
            record.held = held
        }
        if !offline { held.toastGeneration = controller.toastGeneration }
        // Told "Sent" (online): if pintiv can't take it now, it's kept quietly (no pill, now or
        // later). Offline, told it's saved: an earlier Send's mark (before an Undo) goes.
        model.services.sending.setQuiet(draftId: model.draftId, !offline)
        held.addedPin = sent.addedPin
        held.drawing = sent.drawing
        Haptics.feedbackSent()
        held.start()
    }

    @_optimize(size)
    private func heldSendFinished(_ held: HeldSend, outcome: SubmitOutcome, session: Int) {
        if heldSend === held { heldSend = nil }
        held.model.invalidate()
        // The toast this send put up, while it is still on show (only a refusal changes it).
        let toast = generation == session && isOpen ? held.toastGeneration : nil
        // Text only's "Sent" in its own window, once feedback closed.
        let windowToast = held.windowToastGeneration
        switch outcome {
        case .sent:
            // The server took a comment about the whole screen. Nothing on screen: it said "Sent".
            if held.model.wholeScreen { AnswersEvents.wholeScreenSent() }
        case .saved:
            // Kept for later, out of sight: the person was told "Sent" (or, offline at Send, that
            // it's saved); the outbox sends it when it can.
            OutboxCoordinator.shared.savedInBackground()
        case .savedRetryLater:
            // Online, but the server couldn't take it now: retried quietly from the outbox.
            OutboxCoordinator.shared.savedInBackground()
            OutboxCoordinator.shared.scheduleRetry()
        case .failed(.cancelled):
            break
        case .failed where held.record?.state == .deleted:
            // Deleted from its pin before it was refused: nothing to keep or say.
            held.model.services.sending.removeDraft(id: held.draftId)
        case .failed:
            // Refused for good: the only notice after the fact. Kept for 24 hours, in memory and
            // written to disk (`keepDraft`, off the main thread), so the next open offers it back,
            // even after the app was ended. When a newer draft took its place, the refused text
            // was set aside in memory (never written over the newer one) and is offered back once
            // nothing newer is open.
            let sending = held.model.services.sending
            let live = sending.liveDraft()?.id == held.draftId
            if live { sending.keepDraft(id: held.draftId) }
            let kept = live || sending.isSetAside(draftId: held.draftId)
            // Only this session's count (a late failure from a closed session never lowers the next's).
            if generation == session, !held.showedOffline, deliveredCount > 0 { deliveredCount -= 1 }
            // The app turned pintiv off (its comment kept, as above), or holds pintiv's prompts with
            // feedback closed: nothing of pintiv's shows over the app.
            guard PintivStore.shared.read(\.isEnabled),
                  isOpen || !PintivStore.shared.read(\.holdsPrompts) else {
                if let toast { overlayController?.hideSendToast(generation: toast) }
                return
            }
            Haptics.sendFailed()
            let text = kept ? DockStrings.notSent : DockStrings.notSentGone
            if let toast { overlayController?.hideSendToast(generation: toast) }
            // A newer comment's toast is on show: the notice is only announced.
            if generation == session, isOpen, overlayController?.showsOtherSendToast(than: toast) != true {
                overlayController?.showNoticeToast(text)
            } else if let windowToast,
                      let notice = SendToastWindow.shared.update(generation: windowToast, text: text, announce: true) {
                // Text only, feedback closed, its "Sent" still up: the window says it didn't go.
                let clock = held.model.services.clock
                Task {
                    try? await clock.sleep(seconds: Self.notSentWindowSeconds)
                    SendToastWindow.shared.hide(generation: notice)
                }
            } else if generation == session, isOpen {
                // This session is still open, a newer comment's toast on show: only announced.
                PintivAccessibility.announce(text)
            } else {
                // Feedback has closed (or another session is open): said on screen, in the pill
                // that floats over the app (VoiceOver reads it too).
                OutboxPillPresenter.shared.show(.notSent(kept: kept))
            }
        }
    }

    /// How long text only's "Sent. Tap anywhere for another." stays in its window once feedback closed.
    static let sentToastSeconds: TimeInterval = 3
    /// How long text only's window says a send didn't go (as the saved pill shows).
    static let notSentWindowSeconds: TimeInterval = 4

    @_optimize(size)
    func overlayDidTapUndo() {
        if let held = heldUpvote {
            bringBack(held, undone: true)
            return
        }
        // While the app scrolls (or the screen freezes again), Undo waits for the new screenshot,
        // and for its JPEG when the comment has a screenshot, so it never goes with the one from
        // before the scroll.
        guard let held = heldSend, let controller = overlayController, composer == nil, !controller.isAppLive,
              capturedScreenshot != nil || !held.model.holdsScreenshot || phase != .screenshot,
              held.undo() else { return }
        heldSend = nil
        CommentEvents.undone()
        // The field is open again (as the web counts it).
        CommentEvents.fieldOpened()
        if !held.showedOffline, deliveredCount > 0 { deliveredCount -= 1 }
        composer = held.model
        held.model.resumeSimilarAfterUndo()
        controller.commentUndone(held.model, pin: held.pin, addedPin: held.addedPin, drawing: held.drawing)
        // The app scrolled since Send: the comment takes the screenshot on show now, and its pin
        // where it sits on it.
        // None now (the capture after the scroll failed: text only): the old one is dropped.
        guard let shot = capturedScreenshot else {
            if held.model.holdsScreenshot { held.model.dropScreenshot() }
            return
        }
        if held.model.screenshot?.baseJPEG != shot.baseJPEG {
            held.model.retakeScreenshot(shot, capture: captureMetadata)
            overlayPinDidChange(controller.pin.position)
        }
    }

    /// Delete on a just-sent pin that hasn't landed. During Undo's seconds it's Undo (nothing is sent,
    /// `commentUndone`), but the comment goes instead of coming back to the field. On its way or saved on
    /// the device: the pin goes now, its report is never sent again (after a relaunch too) and is
    /// deleted on the server if it lands anyway. Refused: the pin goes.
    func overlayDeleteSent(_ sent: SentPin) -> Result<Void, APIFailure> {
        switch InstantPins.delete(sent.state, landedId: sent.landedId) {
        case .asUndo:
            guard let held = sent.held, held.undo() else { return .failure(.cancelled) }
            if heldSend === held { heldSend = nil }
            sent.deleteCountsAsDeleted = false
            sent.markDeleted()
            CommentEvents.undone()
            if !held.showedOffline, deliveredCount > 0 { deliveredCount -= 1 }
            held.model.services.sending.removeDraft(id: held.draftId)
            held.model.invalidate()
            overlayController?.hideUndoToast()
            return .success(())
        case .withdraw:
            sent.markDeleted()
            if let key = sent.idempotencyKey {
                let sending = sent.sending
                Task.detached(priority: .utility) { sending.withdraw(idempotencyKey: key) }
            }
            return .success(())
        case .removeOnly:
            sent.deleteCountsAsDeleted = false
            sent.markDeleted()
            return .success(())
        case .onServer, .none:
            // Landed: pin mode's client deletes it on the server (it never comes here).
            return .failure(.cancelled)
        }
    }

    func overlayDidDismissToast() {
        heldUpvote?.finish()
        heldSend?.commit()
        overlayController?.hideUndoToast()
    }
}

// MARK: Discard from the comment sheet

extension FeedbackSession: OverlayDiscardDelegate {
    /// The sheet swiped down and Discard chosen (or nothing in the comment): the comment goes, its
    /// draft too (on the device as well); pin mode stays on as it opens.
    func overlayDidDiscardComment() {
        guard let model = composer else { return }
        composer = nil
        model.services.sending.removeDraft(id: model.draftId)
        model.invalidate()
        updateAnchor(nil)
    }
}
