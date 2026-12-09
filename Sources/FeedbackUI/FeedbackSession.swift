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
        /// Feedback mode on the frozen screenshot (states 2 and 3).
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
        /// Cancel: the draft is dropped (unless a send is running, which can't be taken back).
        case cancelled
        /// The app left (background, scene gone): a draft with a comment is kept for 24 hours.
        case appLeft
        /// Sent: the server answered `2xx`.
        case sent
        /// "Close" after a failure: the draft is kept for 24 hours.
        case keptDraft
        /// The draft went away under the composer (`Pintiv.reset()`).
        case dropped
        /// A drag in pin mode (before any pin) left the frozen screen to scroll (114:4571): "Go to
        /// the screen" takes over, its pin flying from `origin`.
        case leftToScroll(origin: CGRect?)
    }

    private(set) var phase: Phase = .idle
    private(set) var overlay: PintivOverlayWindow?
    /// The masked JPEG shown in feedback mode, kept in memory for the composer.
    private(set) var screenshotJPEG: Data?
    /// The time from `open()` to the overlay being on screen, in milliseconds, for the last open.
    private(set) var lastOpenToVisibleMilliseconds: Double?
    /// The composer, from the first pin (or the text-only sheet) to the close.
    private(set) var composer: ComposerModel?
    /// The captured screenshot as the composer takes it (the JPEG, its bitmap and the app's masks).
    private var capturedScreenshot: ComposerScreenshot?
    private var captureMetadata: CaptureMetadata?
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
    /// An email code lives 10 minutes: its step comes back only within them.
    static let codeLifetime: TimeInterval = 10 * 60
    /// How the last session closed. For tests.
    private(set) var lastCloseKind: CloseKind?
    /// The network, the clock and the app's URL scheme. Tests give fakes.
    var servicesProvider: @MainActor () -> FeedbackServices = { .live }

    private weak var previousKeyWindow: UIWindow?
    private weak var previousFirstResponder: UIResponder?
    /// Bumped on every open and close, so work still running from a closed session is dropped.
    private var generation = 0

    // Seams for the tests. The defaults are the real capture, decoder and scene.
    var sceneProvider: @MainActor () -> UIWindowScene? = { PintivCapture.preferredScene() }
    /// Captures the scene. The second argument is called with the masked bitmap as soon as it is
    /// drawn (before the JPEG is encoded), so the overlay shows it at once.
    var captureProvider: @MainActor (UIWindowScene?, @escaping @MainActor (CGImage) -> Void) async -> CaptureOutcome = {
        scene, onMasked in
        await PintivCapture.capture(FeedbackSession.captureOptions, in: scene, onMasked: onMasked)
    }

    /// The default options, keeping the masked bitmap for display.
    static var captureOptions: CaptureOptions {
        var options = CaptureOptions()
        options.keepsMaskedImage = true
        return options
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

    /// Pins on: the overlay shows the pins already left on this screen.
    private func startPins(on controller: OverlayViewController, services: FeedbackServices) {
        guard pinsActive, let client = services.pins else { return }
        let context = PinsModeController.Context(
            client: client, setup: pinsSetup, screen: PintivStore.shared.read(\.screen),
            runningVersion: Self.runningVersion,
            appWindow: { [weak self] in self?.appWindow() },
            placeByScreen: pinsKeyboardAtOpen)
        controller.startPinsMode(context)
    }

    /// Drawing on (`features.drawing`, read when pin mode opens): the overlay shows the pencil.
    /// Off (or no features client): pin mode as before.
    private func startDrawing(on controller: OverlayViewController, services: FeedbackServices) {
        guard DrawingGate.isOn(services.features?.featuresSetup(), environment: PinsGate.currentEnvironment) else { return }
        controller.startDrawing()
    }

    /// Pins on: the anchor of the person's pin at `position` goes on the draft (nil clears it).
    private func updateAnchor(_ position: CGPoint?) {
        guard pinsActive, let composer else { return }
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
    /// True while `open()` waits for a config (the first one, or the fresh one): nothing of
    /// pintiv's is on screen yet, and the app stays usable.
    private(set) var isWaitingForConfig = false
    /// Whether anything asked feedback to open in this process: until then, coming back to the
    /// foreground asks the API nothing (nothing runs until feedback opens).
    private(set) var hasAskedToOpen = false

    /// `Pintiv.open()`: what the project's config says comes first (`entry`): the chooser, or
    /// capture on the screen on show (today's behavior, and the fallback).
    func open() {
        open(.open)
    }

    /// `open()`, `pointOut(from:)`, `pinHere(from:)` or a shake: the same checks as `open()` (the
    /// first config, enabled, configured, already open), then `EntryRouting` decides.
    func open(_ request: FeedbackOpenRequest) {
        open(allowsChooser: true, request: request)
    }

    /// The capture flow on the screen on show, without the chooser: the chooser's pin was tapped,
    /// its "this screen" option chosen, or the screenshot banner accepted. Excluded screens still
    /// go text-only. `entry`: how feedback was opened (nil: the chooser flow's own).
    func startCapture(entry: FeedbackEntry? = nil) {
        open(allowsChooser: false, request: FeedbackOpenRequest(entry: entry ?? self.entry.flowEntry, origin: nil))
    }

    /// Set while the session closes after Send saved the report offline.
    private var closingSavedOffline = false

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
        // A where-to-find tip on show goes: pintiv's own UI takes over.
        tour().feedbackWillOpen()
        // Reports saved offline get another try (a folder listing off the main thread first).
        OutboxCoordinator.shared.feedbackOpened()
        hasAskedToOpen = true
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
            let ask = allowsChooser ? freshDecision : followOnFreshDecision
            guard request.entry != .shake, let fresh = ask() else {
                open(decision: decision, allowsChooser: allowsChooser, request: request)
                return
            }
            provider = { await fresh() ?? decision }
            usesNewest = true
        } else {
            // No config yet (the first open, never at launch): ask for it first, so the remote off
            // switch and the server's excluded screens hold from the first open.
            provider = awaitedDecision
            usesNewest = false
        }
        // The app stays usable meanwhile; a second open() while waiting does nothing.
        isWaitingForConfig = true
        let generationAtStart = generation
        let firstConfig = awaitedDecision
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
            guard self.phase == .idle, !self.entry.isShowingUI else {
                if !allowsChooser, !self.isOpen { self.entry.feedbackClosed(sent: false) }
                return
            }
            self.open(decision: decision, allowsChooser: allowsChooser, request: request)
            // Opened from the waiting pin, and nothing opened after all: the pin comes back.
            if !allowsChooser, !self.isOpen { self.entry.feedbackClosed(sent: false) }
        }
    }

    private func open(decision: OpenDecision, allowsChooser: Bool, request: FeedbackOpenRequest) {
        let settings = PintivStore.shared.snapshot
        guard settings.isEnabled, phase == .idle else { return }
        // The config this open read: the tour keeps its `tour` or its off switch (for this open's
        // tips and the next launches). Memory only: the config is cached by now.
        tour().rememberConfig()
        guard case .open(let serverExcluded, let entryConfig, let display) = decision else {
            // The remote off switch: nothing opens and nothing is said (a waiting pin goes too).
            PintivUILog.debug("open ignored: feedback is off for this project")
            entry.tearDown()
            FloatingButtonController.shared.refresh()
            return
        }
        var pinHere: PinHereEntrance?
        if allowsChooser {
            let excluded = settings.isCurrentScreenExcluded || settings.screen.map(serverExcluded.contains) == true
            let route = EntryRouting.route(request.entry, pinWaiting: entry.state == .pinWaiting,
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
                entry.pointOut(from: request.origin, scene: scene)
                return
            case .pinHere:
                pinHere = PinHereEntrance(origin: request.origin)
            case .asOpen:
                if entryConfig.mode == .choose {
                    entry.open(entryConfig, scene: sceneProvider(), entry: request.entry)
                    return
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
        phase = .capturing
        startObservingScene(scene)

        let window = PintivOverlayWindow(scene: scene)
        let controller = OverlayViewController(theme: settings.theme, display: display,
                                               orientation: scene?.interfaceOrientation ?? .portrait)
        controller.delegate = self
        window.rootViewController = controller
        // Shown at once, still transparent: it holds touches so the app can't change under the
        // capture. It is excluded from capture, so it never appears in the screenshot.
        window.isHidden = false
        overlay = window
        FloatingButtonController.shared.refresh()

        // A draft kept from before (a failed send closed, or the app left): offered back as it was.
        if let draft = services.sending.liveDraft(), !services.sending.isSubmitting(draftId: draft.id) {
            restore(draft, services: services, start: start)
            return
        }
        if keptScreenshot != nil { keptScreenshot = nil }

        if settings.isCurrentScreenExcluded || settings.screen.map(serverExcluded.contains) == true {
            showTextOnly(.excludedScreen, start: start)
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            PintivUILog.debug("capture starts \(Int((CACurrentMediaTime() - start) * 1000)) ms after open")
            var shownEarly = false
            let outcome = await self.captureProvider(scene) { [weak self] bitmap in
                // The masked bitmap, before the JPEG is encoded: show it now.
                guard let self, self.generation == session, self.phase == .capturing else { return }
                shownEarly = true
                PintivUILog.debug("masked image shown \(Int((CACurrentMediaTime() - start) * 1000)) ms after open")
                self.showScreenshot(UIImage(cgImage: bitmap), controller: controller, start: start, session: session,
                                    services: services)
            }
            guard self.generation == session else { return }
            if shownEarly {
                guard self.phase == .screenshot else { return }
                if let result = outcome.result {
                    self.screenshotJPEG = result.jpegData
                    self.screenshotReady(result, image: controller.canvas.imageView.image, scene: scene,
                                         keyboardVisible: keyboardVisible)
                } else {
                    // The image was drawn but couldn't be encoded: nothing could be sent with it.
                    controller.releaseScreenshot()
                    self.showTextOnly(.noScreenshot, start: nil)
                }
                return
            }
            guard self.phase == .capturing else { return }
            guard let result = outcome.result else {
                PintivUILog.debug("no screenshot; text-only")
                self.showTextOnly(.noScreenshot, start: start)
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
                self.showTextOnly(.noScreenshot, start: start)
                return
            }
            self.showScreenshot(image, controller: controller, start: start, session: session, services: services)
            self.screenshotJPEG = result.jpegData
            self.screenshotReady(result, image: image, scene: scene, keyboardVisible: keyboardVisible)
        }
    }

    /// The masked JPEG is ready: kept for the composer (and given to it if the pin came first).
    private func screenshotReady(_ result: CaptureResult, image: UIImage?, scene: UIWindowScene?, keyboardVisible: Bool) {
        guard phase == .screenshot, let image else { return }
        let width = CGFloat(max(1, result.width)), height = CGFloat(max(1, result.height))
        let appMasks = result.maskRects.map {
            CGRect(x: $0.minX / width, y: $0.minY / height, width: $0.width / width, height: $0.height / height)
        }
        let screenshot = ComposerScreenshot(baseJPEG: result.jpegData, baseImage: image, appMasks: appMasks)
        let metadata = Self.captureMetadata(width: result.width, height: result.height, scene: scene,
                                            keyboardVisible: keyboardVisible)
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

    private func makeComposer(draft: Draft, screenshot: ComposerScreenshot?, expanded: Bool,
                              services: FeedbackServices) -> ComposerModel {
        let model = ComposerModel(services: services, draft: draft, screenshot: screenshot, expanded: expanded)
        model.pinsOn = pinsActive
        let session = generation
        model.onClose = { [weak self] reason in
            guard let self, self.generation == session else { return }
            switch reason {
            case .sent: self.close(.sent)
            case .savedOffline:
                // Closes as when sent (it will be), then O2's pill. Not "sent" for "Go to the
                // screen" (no "Sent!" tip, not counted as sent): it was only saved.
                self.closingSavedOffline = true
                self.close(.sent)
                self.closingSavedOffline = false
                OutboxCoordinator.shared.reportSaved()
            case .keptDraft: self.close(.keptDraft)
            case .dropped: self.close(.dropped)
            }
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
    private func restore(_ draft: Draft, services: FeedbackServices, start: CFTimeInterval) {
        let kept = keptScreenshot?.draftId == draft.id ? keptScreenshot : nil
        keptScreenshot = nil
        let model = makeComposer(draft: draft, screenshot: nil, expanded: true, services: services)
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
        PintivStore.shared.emit(.draftRestored)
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
        // pinHere: the tint and border spread from the app's button, then the prompt points at it.
        if let pinHereEntrance { controller.startPinHere(origin: pinHereEntrance.origin) }
        // T2 shows the first time pin mode opens.
        controller.offerTapTip()
        didBecomeVisible(start: start, session: session)
    }

    private func showTextOnly(_ reason: TextOnlyReason, start: CFTimeInterval?) {
        guard let controller = overlay?.rootViewController as? OverlayViewController else { return }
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
            let draft = services.sending.createDraft(screenshot: nil, capture: nil, screenId: PintivStore.shared.read(\.screen))
            model = makeComposer(draft: draft, screenshot: nil, expanded: true, services: services)
        }
        controller.showComposer(model)
        controller.raiseSheet()
        if !wasVisible, let start { didBecomeVisible(start: start, session: generation) }
        // Queued on the main queue, so it comes after `opened` (sent once the overlay's frame is on
        // screen, possibly still queued): once per session.
        let session = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == session, self.isOpen else { return }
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
                                                                                haptics: Haptics.isEnabled))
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
        if composer?.isSending == true { return .sending }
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
        guard phase != .idle else {
            // Nothing on screen, but an open may be waiting for its config: a drop (`reset()`, a
            // host switch) drops it too, so it never opens afterwards.
            if kind == .dropped {
                generation += 1
                // So a new open isn't turned away while the dropped one's wait runs out.
                isWaitingForConfig = false
            }
            return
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
        pinsActive = false
        pinsSetup = PinsSetup()
        lastCloseKind = kind
        // Sent, for "Go to the screen": the server took it (the Thanks stage, however the sheet
        // then closed), or a send still running that carries on in the network layer. A drop
        // (`reset()`, a host switch) never counts.
        var delivered = kind == .sent && !closingSavedOffline
        var leftToScroll: CGRect??
        if case let .leftToScroll(origin) = kind { leftToScroll = .some(origin) }
        if let model = composer, kind != .dropped, leftToScroll == nil, !closingSavedOffline,
           model.stage == .success || model.isSending {
            delivered = true
        }
        let scene = overlay?.windowScene
        if let model = composer {
            defer { model.invalidate() }
            let sending = model.services.sending
            switch kind {
            case .cancelled:
                // A send that already started can't be taken back; it finishes in the network layer.
                if !model.isSending { sending.removeDraft(id: model.draftId) }
                keptScreenshot = nil
            case .appLeft:
                if model.isSending {
                    keptScreenshot = nil
                } else if model.trimmedComment.isEmpty || model.isUpvotingOrUpvoted {
                    // An upvote that may already have reached the server: the draft is never sent.
                    sending.removeDraft(id: model.draftId)
                    keptScreenshot = nil
                } else {
                    keptScreenshot = keep(model, sending: sending)
                }
            case .keptDraft:
                if model.isUpvotingOrUpvoted {
                    sending.removeDraft(id: model.draftId)
                    keptScreenshot = nil
                } else {
                    keptScreenshot = keep(model, sending: sending)
                }
            case .sent, .dropped:
                keptScreenshot = nil
            case .leftToScroll:
                // No pin yet, so no comment either: nothing to keep.
                if !model.isSending { sending.removeDraft(id: model.draftId) }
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
        if let leftToScroll {
            // "Go to the screen" opens (or its pin comes back), the pin flying from where the
            // finger lifted, with the hint to scroll first.
            let entryOfSession = sessionEntry
            entry.leaveToScroll(from: leftToScroll, scene: scene, entry: entryOfSession)
        } else {
            // Opened from "Go to the screen": its pin (and ×) come back, ready for more.
            entry.feedbackClosed(sent: delivered, appLeft: kind == .appLeft)
        }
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
        if isOpen { cancel() }
        lastOpenToVisibleMilliseconds = nil
        keptScreenshot = nil
        lastCloseKind = nil
        sessionEntry = .open
        pinHereEntrance = nil
        servicesProvider = { .live }
        sceneProvider = { PintivCapture.preferredScene() }
        captureProvider = { scene, onMasked in
            await PintivCapture.capture(FeedbackSession.captureOptions, in: scene, onMasked: onMasked)
        }
        decoder = { data in await ScreenshotDecoder.decode(data) }
        allowsWindowWithoutScene = false
        immediateDecision = { NetworkBridge.network.immediateOpenDecision() }
        awaitedDecision = { await NetworkBridge.network.openDecision() }
        freshDecision = FeedbackSession.liveFreshDecision
        followOnFreshDecision = FeedbackSession.liveFollowOnFreshDecision
        isWaitingForConfig = false
        hasAskedToOpen = false
        pinsGate = { PinsGate.isOn($0, environment: PinsGate.currentEnvironment) }
        anchorCapture = { point, window in PinAnchorCapture.capture(atNormalized: point, in: window) }
        appWindowProvider = nil
        keyboardVisibleProvider = { UIResponder.pintivCurrentFirstResponder() is UITextInput }
        pinsKeyboardAtOpen = false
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
        let observe = { (name: Notification.Name, action: @escaping @MainActor (FeedbackSession) -> Void) in
            self.sceneObservers.append(center.addObserver(forName: name, object: scene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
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

    private var overlayController: OverlayViewController? { overlay?.rootViewController as? OverlayViewController }

    /// Closes the session when the app leaves it (background, scene closed): same as Cancel.
    private func closeWithoutUser() {
        guard isOpen else { return }
        PintivUILog.debug("scene left the foreground; closing")
        close(.appLeft)
    }
}

extension FeedbackSession: OverlayViewControllerDelegate {
    func overlayDidCancel() { cancel() }

    func overlayDidChooseNoScreenshot() {
        guard phase == .screenshot else { return }
        (overlay?.rootViewController as? OverlayViewController)?.releaseScreenshot()
        showTextOnly(.userChoice, start: nil)
    }

    func overlayDidPlacePin() {
        guard phase == .screenshot, let controller = overlayController else { return }
        PintivStore.shared.emit(.pinPlaced)
        if composer == nil {
            let model = makeScreenshotComposer()
            model.setPin(controller.pin.position)
            updateAnchor(controller.pin.position)
            model.setDrawing(controller.drawingOutput)
            controller.showComposer(model)
            emitComposerShown()
            // The comment box opened: T3, near the pin, after this layout pass.
            DispatchQueue.main.async { [weak controller] in controller?.offerAdjustTip() }
        } else {
            composer?.setPin(controller.pin.position)
            updateAnchor(controller.pin.position)
            composer?.setDrawing(controller.drawingOutput)
        }
    }

    /// The drawing's Next: the composer opens as after a pin, with the marks and no pin (a
    /// submission with marks and no pin is valid).
    func overlayDidTapDrawingNext() {
        guard phase == .screenshot, let controller = overlayController else { return }
        if let composer {
            composer.setDrawing(controller.drawingOutput)
            return
        }
        let model = makeScreenshotComposer()
        model.setDrawing(controller.drawingOutput)
        controller.showComposer(model)
        emitComposerShown()
    }

    /// A composer for the screenshot on show (its JPEG joins it when it is ready), in state 3.
    private func makeScreenshotComposer() -> ComposerModel {
        let services = servicesProvider()
        let draft = services.sending.createDraft(screenshot: capturedScreenshot?.baseJPEG,
                                                 capture: capturedScreenshot == nil ? nil : captureMetadata,
                                                 screenId: PintivStore.shared.read(\.screen))
        return makeComposer(draft: draft, screenshot: capturedScreenshot, expanded: false, services: services)
    }

    func overlayPinDidChange(_ position: CGPoint?) {
        guard phase == .screenshot else { return }
        composer?.setPin(position)
        updateAnchor(position)
    }

    func overlayDidLeaveToScroll(from origin: CGRect?) {
        guard phase == .screenshot, composer == nil || composer?.pin == nil else { return }
        PintivStore.shared.emit(.pinModeLeftToScroll)
        close(.leftToScroll(origin: origin))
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
