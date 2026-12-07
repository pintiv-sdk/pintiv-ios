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

    /// The chooser flow (`entry.mode == choose`). Tests give one with fakes.
    var entry: EntryCoordinator = .shared

    // MARK: Opening

    /// Asks the project's config what `open()` may do. The default: the cached config (a stale
    /// one is refreshed in the background), or else a fetch that waits 3 seconds at most.
    var immediateDecision: @MainActor () -> OpenDecision? = { NetworkBridge.network.immediateOpenDecision() }
    var awaitedDecision: @Sendable () async -> OpenDecision = { await NetworkBridge.network.openDecision() }
    /// True while `open()` waits for the first config (nothing is on screen yet).
    private(set) var isWaitingForConfig = false

    /// `Pintiv.open()`: what the project's config says comes first (`entry`): the chooser, or
    /// capture on the screen on show (today's behavior, and the fallback).
    func open() {
        open(allowsChooser: true)
    }

    /// The capture flow on the screen on show, without the chooser: the chooser's pin was tapped,
    /// or its "this screen" option chosen. Excluded screens still go text-only.
    func startCapture() {
        open(allowsChooser: false)
    }

    private func open(allowsChooser: Bool) {
        let settings = PintivStore.shared.snapshot
        guard settings.isEnabled, phase == .idle, !isWaitingForConfig, !entry.isShowingUI else { return }
        if let decision = immediateDecision() {
            open(decision: decision, allowsChooser: allowsChooser)
            return
        }
        // No config yet (the first open, never at launch): ask for it first, so the remote off
        // switch and the server's excluded screens hold from the first open. The app stays
        // usable meanwhile; a second open() while waiting does nothing.
        isWaitingForConfig = true
        let generationAtStart = generation
        let provider = awaitedDecision
        Task { @MainActor [weak self] in
            let decision = await provider()
            guard let self else { return }
            self.isWaitingForConfig = false
            guard self.generation == generationAtStart, self.phase == .idle, !self.entry.isShowingUI else { return }
            self.open(decision: decision, allowsChooser: allowsChooser)
        }
    }

    private func open(decision: OpenDecision, allowsChooser: Bool) {
        let settings = PintivStore.shared.snapshot
        guard settings.isEnabled, phase == .idle else { return }
        guard case .open(let serverExcluded, let entryConfig, let display) = decision else {
            // The remote off switch: nothing opens and nothing is said (a waiting pin goes too).
            PintivUILog.debug("open ignored: feedback is off for this project")
            entry.tearDown()
            FloatingButtonController.shared.refresh()
            return
        }
        if allowsChooser {
            if entryConfig.mode == .choose {
                // The chooser (a waiting pin is removed and the sheet shows again).
                entry.open(entryConfig, scene: sceneProvider())
                return
            }
            // Capture mode now: a pin left from an earlier chooser goes, and capture runs as today.
            entry.removePinIfWaiting()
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
        let keyboardVisible = UIResponder.pintivCurrentFirstResponder() is UITextInput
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
                self.showScreenshot(UIImage(cgImage: bitmap), controller: controller, start: start, session: session)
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
            self.showScreenshot(image, controller: controller, start: start, session: session)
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
        let session = generation
        model.onClose = { [weak self] reason in
            guard let self, self.generation == session else { return }
            switch reason {
            case .sent: self.close(.sent)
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
                                session: Int) {
        guard let cgImage = image.cgImage else {
            showTextOnly(.noScreenshot, start: start)
            return
        }
        phase = .screenshot
        takeKey()
        controller.showScreenshot(image, pixelSize: CGSize(width: cgImage.width, height: cgImage.height))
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
            PintivStore.shared.emit(.opened)
        }
    }

    // MARK: Closing

    func cancel() {
        close(.cancelled)
    }

    /// Closes the session: the overlay goes, the screenshot is freed, and the draft is dropped or
    /// kept as `kind` says. Back to where the person was (the app's key window and keyboard).
    func close(_ kind: CloseKind) {
        guard phase != .idle else { return }
        generation += 1
        phase = .idle
        screenshotJPEG = nil
        capturedScreenshot = nil
        captureMetadata = nil
        lastCloseKind = kind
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
                } else if model.trimmedComment.isEmpty {
                    sending.removeDraft(id: model.draftId)
                    keptScreenshot = nil
                } else {
                    keptScreenshot = keep(model, sending: sending)
                }
            case .keptDraft:
                keptScreenshot = keep(model, sending: sending)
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
        servicesProvider = { .live }
        sceneProvider = { PintivCapture.preferredScene() }
        captureProvider = { scene, onMasked in
            await PintivCapture.capture(FeedbackSession.captureOptions, in: scene, onMasked: onMasked)
        }
        decoder = { data in await ScreenshotDecoder.decode(data) }
        allowsWindowWithoutScene = false
        immediateDecision = { NetworkBridge.network.immediateOpenDecision() }
        awaitedDecision = { await NetworkBridge.network.openDecision() }
        isWaitingForConfig = false
        entry.resetForTests()
        entry = .shared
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
            let services = servicesProvider()
            let draft = services.sending.createDraft(screenshot: capturedScreenshot?.baseJPEG,
                                                     capture: capturedScreenshot == nil ? nil : captureMetadata,
                                                     screenId: PintivStore.shared.read(\.screen))
            let model = makeComposer(draft: draft, screenshot: capturedScreenshot, expanded: false, services: services)
            model.setPin(controller.pin.position)
            controller.showComposer(model)
            emitComposerShown()
        } else {
            composer?.setPin(controller.pin.position)
        }
    }

    func overlayPinDidChange(_ position: CGPoint?) {
        guard phase == .screenshot else { return }
        composer?.setPin(position)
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
