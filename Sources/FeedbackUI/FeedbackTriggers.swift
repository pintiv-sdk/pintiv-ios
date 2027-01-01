import FeedbackCore
import FeedbackNetwork
import ObjectiveC
import QuartzCore
import UIKit

// The screenshot prompt and shake (features `screenshotPrompt` and `shake`).
//
// - After a system screenshot (`userDidTakeScreenshotNotification`), a banner offers to send
//   feedback about this screen for 6 seconds. Accepting opens the capture flow on the screen on
//   show: pintiv's own masked capture, taken once the banner is gone (its window is excluded from
//   capture anyway). The system's screenshot is never read: nothing here touches Photos.
// - Shaking the device opens feedback as `Pintiv.open()` does.
//
// Cost: `configure` (and `isEnabled`) only add two notification observers and, once, a hook on
// `UIWindow.motionEnded(_:with:)` (see `ShakeHook`). Neither does anything until a screenshot or a
// shake happens; then the config decides as for an open: asked for again (600 ms at most, off the
// main thread, within the config requests' bounds), or, with none cached yet, one fetch off the
// main thread (the one `open()` makes). Coming back to the foreground, a config in use a minute
// old or more is asked for again in the background (nothing before feedback was first asked to
// open in the process). A feature that is off
// does nothing at all. No polling, no CoreMotion. Main thread only.

@MainActor
final class FeedbackTriggers {
    static let shared = FeedbackTriggers()

    /// How long the banner stays without a tap.
    static let bannerLifetime: TimeInterval = 6

    /// The banner's lifetime in this process: `bannerLifetime`, except in debug builds, where UI
    /// tests that look inside the banner may stretch it with `-pintivDebugPromptSeconds <1…120>`
    /// (each query can take seconds on a slow simulator), as `-pintivDebugUndoSeconds` does for
    /// Undo. Anything else (absent, not a number, out of range) keeps 6 s.
    static func currentBannerLifetime(debugSeconds: Double? = nil) -> TimeInterval {
        #if DEBUG
        let value = debugSeconds ?? UserDefaults.standard.double(forKey: "pintivDebugPromptSeconds")
        if value.isFinite, value >= 1, value <= 120 { return value }
        #endif
        return bannerLifetime
    }
    /// Shakes closer together than this count once.
    static let shakeCooldown: TimeInterval = 1.5

    // Seams for the tests. The defaults are pintiv's window, a main-queue timer, the session's
    // config and the real tester rule.
    var presenterProvider: @MainActor () -> ScreenshotPromptPresenting = { ScreenshotPromptWindowPresenter.shared }
    var scheduleTimeout: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> EntryCancellable = {
        delay, action in MainQueueTimeout(delay: delay, part: .shortcut, action: action)
    }
    /// What `open()` could decide now from the cached config (nil: none cached yet).
    var immediateDecision: @MainActor () -> OpenDecision? = { FeedbackSession.shared.immediateDecision() }
    /// The same after fetching the config (off the main thread; 3 seconds at most).
    var awaitedDecision: @MainActor () -> @Sendable () async -> OpenDecision = { FeedbackSession.shared.awaitedDecision }
    /// With a config in use: the wait for the fresh one (600 ms at most), or nil when no request
    /// is due. As an open's.
    var freshDecision: @MainActor () -> (@Sendable () async -> OpenDecision?)? = { FeedbackSession.shared.freshDecision() }
    /// The app came back to the foreground: the config is asked for again, whatever its age, off
    /// the main thread. Never from a unit-test process.
    var foregroundRefresh: @MainActor () -> Void = { FeedbackTriggers.liveForegroundRefresh() }
    /// Whether feedback was asked to open in this process: before that (and with nothing of
    /// pintiv's on screen), the foreground asks nothing.
    var feedbackAskedToOpen: @MainActor () -> Bool = { FeedbackSession.shared.hasAskedToOpen }
    /// Whether something of pintiv's that follows the config shows (the floating button).
    var pintivShown: @MainActor () -> Bool = { FeedbackTriggers.floatingButtonWanted }
    /// The config's feature levels (nil: no features client, so every feature is off).
    var featuresSetup: @MainActor () -> FeaturesSetup? = { FeedbackSession.shared.servicesProvider().features?.featuresSetup() }
    var environment: @MainActor () -> PinsGate.Environment = { PinsGate.currentEnvironment }
    /// Whether feedback (the overlay, the chooser or its pin) is open or about to open.
    var isFeedbackBusy: @MainActor () -> Bool = {
        let session = FeedbackSession.shared
        return session.isOpen || session.isWaitingForConfig || EntryCoordinator.shared.isActive
    }
    /// `Pintiv.open()`, for a shake.
    var openFeedback: @MainActor () -> Void = { FeedbackSession.shared.open(FeedbackOpenRequest(entry: .shake, origin: nil, button: .shake)) }
    /// The capture flow on the screen on show, for an accepted banner.
    var startCapture: @MainActor () -> Void = { FeedbackSession.shared.startCapture(entry: .screenshotPrompt) }
    /// The banner's thumbnail: pintiv's own masked capture, small, in memory only.
    var captureThumbnail: @MainActor () async -> UIImage? = { await FeedbackTriggers.liveThumbnail() }
    /// Whether this shake is the system's shake to undo (typing that can be undone): then it's left
    /// to the system.
    var isShakeToUndo: @MainActor () -> Bool = { ShakeHook.isSystemShakeToUndo() }
    var now: @MainActor () -> CFTimeInterval = { CACurrentMediaTime() }

    /// Listening for screenshots and shakes (configured and enabled).
    private(set) var isArmed = false
    private var screenshotObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var presenter: ScreenshotPromptPresenting?
    private var timeout: EntryCancellable?
    /// The banner is on screen.
    private(set) var isShowingBanner = false
    /// Features waiting for a first config (one fetch each at most).
    private var pending: Set<PintivFeature> = []
    private var lastShake: CFTimeInterval?
    /// Bumped on every banner shown or removed, so a late tap or timeout of an old one is dropped.
    private var bannerGeneration = 0
    /// Bumped on every disarm, so a config answer still on its way is dropped.
    private var armGeneration = 0
    /// The banner's thumbnail capture, and whether it has started (and not finished).
    private var thumbnailTask: Task<Void, Never>?
    private var isThumbnailCapturing = false

    // MARK: Arming

    /// Listens while the SDK is configured and enabled; otherwise stops and removes the banner.
    /// Called from `configure`, `isEnabled` and `reset`: cheap, idempotent.
    func refresh() {
        // The change signal follows the same settings (configured, on, not stopped by an error).
        ConfigChangeSignal.shared.settingsChanged()
        let settings = PintivStore.shared.snapshot
        if settings.isEnabled, settings.projectKey != nil, !PintivFailSafe.isTripped {
            arm()
        } else {
            if PintivFailSafe.isTripped {
                PintivUILog.debug("shake and screenshot prompt off: pintiv is off until the next launch")
            }
            disarm()
        }
    }

    /// `Pintiv.reset()`: the banner and any decision still waiting go; listening starts afresh.
    func reset() {
        disarm()
        refresh()
    }

    private func arm() {
        guard !isArmed else { return }
        isArmed = true
        screenshotObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main) { _ in
            PintivFailSafe.onMain(.shortcut) { FeedbackTriggers.shared.screenshotTaken() }
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            PintivFailSafe.onMain(.config) { FeedbackTriggers.shared.cameToForeground() }
        }
        ShakeHook.installOnce()
    }

    /// The app came back to the foreground: the config is asked for again, whatever its age, when
    /// something of pintiv's shows (the floating button) or feedback was asked to open in this
    /// process; a change restyles what shows (`LiveConfig`).
    func cameToForeground() {
        if feedbackAskedToOpen() || pintivShown() { foregroundRefresh() }
    }

    /// The app shows pintiv's floating button (`showsFloatingButton`), even while the config in use
    /// hides it (feedback off): its return asks again, so turning feedback back on shows it.
    static var floatingButtonWanted: Bool {
        PintivStore.shared.read(\.showsFloatingButton) || FloatingButtonController.shared.isVisible
    }

    /// The live foreground refresh: the bounds' check and the request start off the main thread.
    static func liveForegroundRefresh() {
        LiveConfig.shared.refresh(.moment)
    }

    private func disarm() {
        if let screenshotObserver { NotificationCenter.default.removeObserver(screenshotObserver) }
        screenshotObserver = nil
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        foregroundObserver = nil
        isArmed = false
        pending = []
        lastShake = nil
        armGeneration += 1
        // A banner on screen goes without a tap: dismissed, as when feedback opens.
        let wasShowing = isShowingBanner
        removeBanner(animated: false)
        if wasShowing { PintivStore.shared.emit(.screenshotPromptDismissed) }
    }

    // MARK: Gating

    /// Whether anything may start now: enabled, configured, feedback not open, screen not excluded.
    private func canTrigger() -> Bool {
        let settings = PintivStore.shared.snapshot
        return isArmed && settings.isEnabled && settings.projectKey != nil && !settings.isCurrentScreenExcluded
            && !PintivFailSafe.isTripped && !isFeedbackBusy()
    }

    /// Whether `decision` lets `feature` run for this install on this screen.
    private func allows(_ feature: PintivFeature, _ decision: OpenDecision) -> Bool {
        guard case .open(let serverExcluded, _, _, _) = decision else { return false }
        if let screen = PintivStore.shared.read(\.screen), serverExcluded.contains(screen) { return false }
        guard let setup = featuresSetup() else { return false }
        return FeatureGate.isOn(feature, setup, environment: environment())
    }

    /// Runs `action` when `feature` is on, as an open decides: with a config in use, after asking
    /// for it again (600 ms at most; at once when no request is due), from the newest config; with
    /// none, after one fetch. Both off the main thread; then the state is checked again.
    private func whenOn(_ feature: PintivFeature, _ action: @escaping @MainActor () -> Void) {
        let provider: @Sendable () async -> OpenDecision
        let usesNewest: Bool
        if let decision = immediateDecision() {
            guard let fresh = freshDecision() else {
                if allows(feature, decision) { action() }
                return
            }
            provider = { await fresh() ?? decision }
            usesNewest = true
        } else {
            provider = awaitedDecision()
            usesNewest = false
        }
        guard !pending.contains(feature) else { return }
        pending.insert(feature)
        let generationAtStart = armGeneration
        Task { @MainActor [weak self] in
            let awaited = await provider()
            guard let self, self.armGeneration == generationAtStart else { return }
            self.pending.remove(feature)
            // The newest config now (with none for the project and host in use any more, a switch
            // during the wait: nothing).
            guard let decision = usesNewest ? self.immediateDecision() : awaited,
                  self.canTrigger(), self.allows(feature, decision) else { return }
            action()
        }
    }

    // MARK: Shake

    /// A wrapper's development build owns the shake (React Native's dev menu): pintiv's shake to
    /// report stays off while it's true, whatever the project's setting (`Pintiv.identifyWrapper`).
    var shakeOwnedByHost = false

    /// The device was shaken (from `ShakeHook`).
    func shaken() {
        guard canTrigger(), !shakeOwnedByHost else { return }
        let time = now()
        if let lastShake, time - lastShake >= 0, time - lastShake < Self.shakeCooldown { return }
        guard !isShakeToUndo() else { return }
        lastShake = time
        whenOn(.shake) { [weak self] in
            guard let self else { return }
            self.openFeedback()
            // Counted only when feedback really opened (or is opening).
            if self.isFeedbackBusy() { PintivStore.shared.emit(.shakeOpened) }
        }
    }

    // MARK: The screenshot prompt

    /// The person took a system screenshot.
    func screenshotTaken() {
        guard canTrigger(), !isShowingBanner else { return }
        whenOn(.screenshotPrompt) { [weak self] in self?.showBanner() }
    }

    private func showBanner() {
        // Not while the app holds pintiv's own prompts (`Pintiv.holdsPrompts`): dropped, not kept.
        guard !isShowingBanner, !PintivStore.shared.read(\.holdsPrompts) else { return }
        let presenter = presenterProvider()
        bannerGeneration += 1
        let session = bannerGeneration
        let shown = presenter.show(theme: PintivBranding.current(),
                                   onAccept: { [weak self] in self?.accept(session: session) },
                                   onClose: { [weak self] in self?.dismiss(session: session) })
        guard shown else {
            PintivUILog.debug("screenshot prompt not shown: no foreground scene")
            return
        }
        self.presenter = presenter
        isShowingBanner = true
        timeout = scheduleTimeout(Self.currentBannerLifetime()) { [weak self] in self?.dismiss(session: session) }
        PintivStore.shared.emit(.screenshotPromptShown)
        // The banner's window is excluded from capture, so the thumbnail is the app's screen. A
        // capture that fails (or a banner gone by then) leaves the blank tile.
        let capture = captureThumbnail
        thumbnailTask?.cancel()
        thumbnailTask = Task { [weak self] in
            // A Send before this started: the real capture goes first, this one never runs.
            guard !Task.isCancelled, let self else { return }
            self.isThumbnailCapturing = true
            let image = await capture()
            self.isThumbnailCapturing = false
            guard let image, session == self.bannerGeneration, self.isShowingBanner else { return }
            self.presenter?.setThumbnail(image)
        }
    }

    /// The longest side of the banner's thumbnail capture, in pixels (its 72 pt tall tile at 3x).
    static let thumbnailLongEdge: CGFloat = 216

    /// A small masked capture of the screen on show: masks painted before the bitmap leaves the
    /// capture, the JPEG (tiny at this size) encoded off the main thread and dropped; nothing is
    /// written anywhere. Nil when there's no capture (capture off, no scene, one already running).
    /// Masked at the project's Hide in screenshots, from the cached config (`standard` without one).
    static func maskedThumbnail(hiding: ScreenshotHiding = .standard) async -> UIImage? {
        let options = thumbnailOptions(hiding: hiding)
        let outcome = await PintivCapture.capture(options, in: nil, onMasked: nil)
        guard let masked = outcome.result?.maskedImage else { return nil }
        return UIImage(cgImage: masked)
    }

    /// The thumbnail's capture options: small, the bitmap kept, masked at `hiding`.
    static func thumbnailOptions(hiding: ScreenshotHiding) -> PintivCaptureOptions {
        var options = PintivCaptureOptions(maxLongEdgePixels: thumbnailLongEdge, jpegQuality: 0.5)
        options.keepsMaskedImage = true
        options.hiding = hiding
        return options
    }

    /// The level of the config in use (`standard` without one), for the thumbnail.
    static func liveThumbnailHiding() -> ScreenshotHiding {
        FeedbackSession.hiding(FeedbackSession.shared.servicesProvider().features?.featuresSetup())
    }

    /// `maskedThumbnail` at the level in the config in use.
    static func liveThumbnail() async -> UIImage? {
        await maskedThumbnail(hiding: liveThumbnailHiding())
    }

    /// The banner was tapped: it goes at once (its window gone before the capture starts), then
    /// the capture flow opens on this screen. A thumbnail capture still running (encoding its tiny
    /// JPEG) is waited for first: one capture runs at a time, and the real one would be refused as
    /// busy and open text-only feedback.
    private func accept(session: Int) {
        guard session == bannerGeneration, isShowingBanner else { return }
        removeBanner(animated: false)
        PintivStore.shared.emit(.screenshotPromptAccepted)
        let thumbnail = thumbnailTask
        thumbnail?.cancel()
        thumbnailTask = nil
        guard isThumbnailCapturing, let thumbnail else {
            startCapture()
            return
        }
        let generationAtStart = armGeneration
        Task { [weak self] in
            await thumbnail.value
            // Dropped when pintiv was turned off or feedback opened another way meanwhile.
            guard let self, self.isArmed, self.armGeneration == generationAtStart, !self.isFeedbackBusy() else { return }
            self.startCapture()
        }
    }

    /// ✕ or the 6 seconds ran out.
    private func dismiss(session: Int) {
        guard session == bannerGeneration, isShowingBanner else { return }
        removeBanner(animated: true)
        PintivStore.shared.emit(.screenshotPromptDismissed)
    }

    /// Feedback is opening another way (the floating button, `open()`, a shake): the banner goes
    /// without a tap, so it never shows over pin mode, a thread or the filters.
    func feedbackWillOpen() {
        guard isShowingBanner else { return }
        removeBanner(animated: false)
        PintivStore.shared.emit(.screenshotPromptDismissed)
    }

    private func removeBanner(animated: Bool) {
        timeout?.cancel()
        timeout = nil
        let wasShowing = isShowingBanner
        isShowingBanner = false
        if wasShowing { bannerGeneration += 1 }
        presenter?.hide(animated: animated)
        presenter = nil
    }

    /// Stops listening and drops the seams. For tests.
    func resetForTests() {
        disarm()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        isThumbnailCapturing = false
        presenterProvider = { ScreenshotPromptWindowPresenter.shared }
        scheduleTimeout = { delay, action in MainQueueTimeout(delay: delay, part: .shortcut, action: action) }
        immediateDecision = { FeedbackSession.shared.immediateDecision() }
        awaitedDecision = { FeedbackSession.shared.awaitedDecision }
        freshDecision = { FeedbackSession.shared.freshDecision() }
        foregroundRefresh = { FeedbackTriggers.liveForegroundRefresh() }
        feedbackAskedToOpen = { FeedbackSession.shared.hasAskedToOpen }
        pintivShown = { FeedbackTriggers.floatingButtonWanted }
        featuresSetup = { FeedbackSession.shared.servicesProvider().features?.featuresSetup() }
        environment = { PinsGate.currentEnvironment }
        isFeedbackBusy = {
            let session = FeedbackSession.shared
            return session.isOpen || session.isWaitingForConfig || EntryCoordinator.shared.isActive
        }
        openFeedback = { FeedbackSession.shared.open(FeedbackOpenRequest(entry: .shake, origin: nil, button: .shake)) }
        captureThumbnail = { await FeedbackTriggers.liveThumbnail() }
        startCapture = { FeedbackSession.shared.startCapture(entry: .screenshotPrompt) }
        isShakeToUndo = { ShakeHook.isSystemShakeToUndo() }
        now = { CACurrentMediaTime() }
    }
}

/// Detects a shake with no polling: a one-time hook on `UIWindow.motionEnded(_:with:)`. UIKit
/// sends a shake to the first responder, and each responder passes it up the chain unless it
/// handles it; the app's window is on that chain. The hook calls the implementation it replaces
/// first (so the app, and the system's shake to undo, see the shake exactly as before), then
/// tells `FeedbackTriggers`, which does nothing unless the `shake` feature is on.
///
/// Safe by construction: it is added on `UIWindow` itself (`class_addMethod`) when `UIWindow` only
/// inherits the method, so no other responder changes; it never throws and never removes itself.
/// A responder (or a window subclass) that handles shakes without passing them on keeps them.
@MainActor
enum ShakeHook {
    private static var isInstalled = false

    static func installOnce() {
        guard !isInstalled else { return }
        isInstalled = true
        let selector = #selector(UIResponder.motionEnded(_:with:))
        guard let method = class_getInstanceMethod(UIWindow.self, selector),
              let types = method_getTypeEncoding(method) else { return }
        typealias Implementation = @convention(c) (AnyObject, Selector, UIEvent.EventSubtype, UIEvent?) -> Void
        let previous = unsafeBitCast(method_getImplementation(method), to: Implementation.self)
        let hook: @convention(block) (AnyObject, UIEvent.EventSubtype, UIEvent?) -> Void = { window, motion, event in
            previous(window, selector, motion, event)
            guard motion == .motionShake, Thread.isMainThread else { return }
            // Only pintiv's part is guarded: the app's own handling above is the app's.
            PintivFailSafe.onMain(.shortcut) { FeedbackTriggers.shared.shaken() }
        }
        let implementation = imp_implementationWithBlock(hook)
        // `UIWindow` has its own: replaced in place. Otherwise added to `UIWindow` only.
        if !class_addMethod(UIWindow.self, selector, implementation, types) {
            method_setImplementation(method, implementation)
        }
    }

    /// Whether the system shows its "Undo Typing" alert for this shake: the app allows shake to
    /// edit and the text field with the keyboard has something to undo or redo.
    static func isSystemShakeToUndo() -> Bool {
        guard UIApplication.shared.applicationSupportsShakeToEdit,
              let responder = UIResponder.pintivCurrentFirstResponder(), responder is UITextInput,
              let undo = responder.undoManager else { return false }
        return undo.canUndo || undo.canRedo
    }
}
