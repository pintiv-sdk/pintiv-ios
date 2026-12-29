import FeedbackCore
import ImageIO
import FeedbackNetwork
import UIKit

// The question after a release: "The team changed this in X. Does it work for you?", with "Yes, it
// works" and "Not yet". The server serves a due ask with the config (`fixAsk`); this holds it and shows the card at the next eligible moment:
//   - never in pin mode, nor while feedback (or its chooser) is opening;
//   - never in a session's first `minSessionSeconds` (5) seconds; a session starts when the app
//     becomes active and ends when it goes to the background (a held ask goes with it: the config
//     offers it again);
//   - never on top of another pintiv screen (feedback's overlay, the chooser, the screenshot
//     banner, the intro tour);
//   - never while the app holds it (`Pintiv.holdsPrompts`: the change looks again, no polling),
//     nor while the app shows something over its screen (a view controller it presented, in any
//     of the scene's app windows) or the person types in it (looked at once a second); once
//     nothing holds it, it waits one more second, so it never opens between two screens. A held
//     ask was never shown: the server doesn't count it, and offers it again in a later session.
//     A card on screen stays when a hold starts.
// The config is asked for it once the app has been active 3 s (the saved reports' look: never at
// launch), at most every `minCheckInterval`, and only on an install that sent feedback, or where
// the app identified a person or a pintiv session is kept. Any config fetched meanwhile (an open's)
// offers its ask too. Main thread; the disk, the Keychain, capture's encoding and the network
// go off it.

/// Why an ask can't show now (`FixAskEligibility.check`), or nil when it can.
enum FixAskWait: Equatable {
    /// pintiv is off for now (`isEnabled`, the fail-safe): the ask goes.
    case off
    /// The app isn't in front.
    case inactive
    /// The session's first seconds: this many are left.
    case sessionStart(remaining: TimeInterval)
    /// Pin mode (feedback open), or feedback opening.
    case pinMode
    /// Another pintiv screen shows.
    case pintivScreen
    /// The app holds pintiv's prompts (`Pintiv.holdsPrompts`).
    case held
    /// The app shows something over its screen, or the person types in it.
    case appBusy
}

/// The eligibility rules, as plain values (unit-tested).
enum FixAskEligibility {
    /// The shortest wait at a session's start ("never in the first 5 seconds").
    static let minSessionSeconds = 5

    struct State: Equatable {
        var isEnabled = true
        var failSafeTripped = false
        var appActive = true
        /// Seconds since the session started.
        var sessionSeconds: TimeInterval = 0
        var feedbackOpen = false
        var pintivScreenShowing = false
        var holdsPrompts = false
        var appBusy = false
    }

    @_optimize(size) static func check(_ ask: FixAsk, _ state: State) -> FixAskWait? {
        if !state.isEnabled || state.failSafeTripped { return .off }
        if !state.appActive { return .inactive }
        if state.holdsPrompts { return .held }
        // Never less than the task's 5 seconds, whatever a server sends (it may ask for more).
        let minimum = TimeInterval(max(ask.minSessionSeconds, FixAskEligibility.minSessionSeconds))
        if !(state.sessionSeconds >= minimum) {
            let remaining = state.sessionSeconds.isFinite ? minimum - state.sessionSeconds : minimum
            return .sessionStart(remaining: max(0.1, remaining))
        }
        // Pin mode is feedback mode: never then, whatever the rule says (the rule only adds).
        if state.feedbackOpen { return .pinMode }
        if state.pintivScreenShowing { return .pintivScreen }
        if state.appBusy { return .appBusy }
        return nil
    }
}

@MainActor
final class FixAskCoordinator {
    static let shared = FixAskCoordinator()

    /// The least time between two background checks in one process (the config's own cache and
    /// bounds apply too).
    static let minCheckInterval: TimeInterval = 15 * 60
    /// How often a held ask looks again while pin mode or another pintiv screen is up.
    static let busyRecheck: TimeInterval = 1
    /// How long the thanks toast stays.
    nonisolated static let toastDuration: TimeInterval = 3
    /// The longest edge of a "Still happening" screenshot, and its JPEG quality.
    static let maxImageEdge: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.7

    // Seams (tests replace them).
    var network: () -> PintivNetwork = { NetworkBridge.network }
    var now: () -> TimeInterval = { CACurrentMediaTime() }
    var schedule: (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }
    var isAppActive: () -> Bool = { UIApplication.shared.applicationState == .active }
    var isFeedbackOpen: () -> Bool = {
        let session = FeedbackSession.shared
        return session.isOpen || session.isWaitingForConfig || EntryCoordinator.shared.isActive
    }
    var isPintivScreenShowing: () -> Bool = { FixAskCoordinator.pintivWindowShowing() }
    /// The app shows something over its screen, or the person types in it.
    var isAppBusy: () -> Bool = { FixAskCoordinator.appBusy() }
    var isScreenExcluded: (_ projectExcluded: Set<String>) -> Bool = { projectExcluded in
        let settings = PintivStore.shared.snapshot
        guard let screen = settings.screen else { return false }
        return settings.excludedScreens.contains(screen) || projectExcluded.contains(screen)
    }
    /// The "Still happening" screenshot: FeedbackCore's capture, masked in memory before it is
    /// encoded (never written unmasked).
    var capture: (_ options: PintivCaptureOptions) async -> Data? = { options in
        await PintivCapture.capture(options).result?.jpegData
    }
    var presenter: FixAskPresenting = FixAskWindowPresenter.shared
    /// Loads the quote's thumbnail (My feedback's ephemeral, bounded loader).
    var thumbnailFetcher: ThumbnailFetching = URLSessionThumbnailFetcher()
    var showToast: () -> Void = { OutboxPillPresenter.shared.show(.fixConfirmed) }
    var showSavedPill: (_ retryLater: Bool) -> Void = { retryLater in
        OutboxPillPresenter.shared.show(retryLater ? .savedRetryLater : .saved)
    }
    var appVersion: String? = AppBuild.current?.version
        ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    /// Unit tests set it to run the background check.
    var runsInUnitTests = false

    /// The ask waiting for its moment, with its config's masking settings.
    private(set) var held: FixAskOffer?
    /// The card on screen (its model).
    private(set) var model: FixAskModel?
    /// Asks shown, answered or closed in this process: never shown again in it.
    private(set) var handled: Set<String> = []
    private var sessionStart: TimeInterval?
    private var lastCheck: TimeInterval?
    private var checking = false
    /// Bumped when a session ends or the person changes: work started before lands nowhere.
    private var generation = 0
    private var evaluateScheduled = false
    /// The held ask waited for the app (`.held`, `.appBusy`): one more second once nothing holds it.
    private var waitedForApp = false
    private var keyboardObservers: [NSObjectProtocol] = []
    /// The keyboard is up (its show and hide notifications, observed from `start`).
    private(set) var keyboardUp = false
    private var flushing = false
    /// The "Not yet" screenshot being taken for the card on screen.
    private var captureTask: Task<Void, Never>?
    /// "Hide something"'s boxes being painted into that screenshot (Send waits for it).
    private var paintTask: Task<Void, Never>?
    /// The preview's picture: the longest side, in pixels, of the small copy made off the main thread.
    nonisolated static let previewPixels = 480
    /// The largest screenshot the preview decodes (far above a 1,600-pixel JPEG's size).
    nonisolated static let previewMaxBytes = 32 * 1024 * 1024
    /// Makes the hide tool for the attached screen (tests replace it).
    var makeHideTool: (_ image: UIImage, _ theme: PintivTheme, _ onAreaHidden: @escaping () -> Void,
                       _ onDone: @escaping ([CGRect]) -> Void, _ onRemove: @escaping () -> Void,
                       _ onCancel: @escaping () -> Void) -> UIViewController = { image, theme, hidden, done, remove, cancel in
        ScreenshotReviewViewController(theme: theme, image: image, pin: nil, appMasks: [], customerMasks: [],
                                       onAreaHidden: hidden, onDone: done, onRemove: remove, onCancel: cancel)
    }

    // MARK: Starting

    /// From `configure` (the main queue's next turn): the app's active and background
    /// notifications only. No disk, no network.
    /// (The saved reports' observers call `becameActive` and `enteredBackground`.)
    @_optimize(size) func start() {
        if isAppActive(), sessionStart == nil { sessionStart = now() }
        guard keyboardObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for (name, up) in [(UIResponder.keyboardWillShowNotification, true), (UIResponder.keyboardWillHideNotification, false)] {
            keyboardObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                PintivFailSafe.onMain(.other) { FixAskCoordinator.shared.keyboardUp = up }
            })
        }
    }

    /// `Pintiv.holdsPrompts` was set back to false: a held ask looks again (and, as it waited, a
    /// second later shows).
    @_optimize(size) func holdEnded() {
        guard held != nil else { return }
        // Held, even if no look saw it: the second's wait comes first.
        waitedForApp = true
        scheduleEvaluate(after: 0)
    }

    @_optimize(size) func becameActive() {
        // A return from Control Center or an alert keeps the session; one from the background
        // starts a new one.
        if sessionStart == nil { sessionStart = now() }
        if held != nil { scheduleEvaluate(after: 0) }
    }

    /// The session ends: a held ask goes (the config offers it again in the next one).
    @_optimize(size) func enteredBackground() {
        sessionStart = nil
        held = nil
        waitedForApp = false
        generation &+= 1
    }

    /// `identify` named someone else, or `reset()`: nothing of the last person's stays.
    @_optimize(size) func forget() {
        generation &+= 1
        held = nil
        waitedForApp = false
        shownOffer = nil
        lastCheck = nil
        handled = []
        captureTask?.cancel()
        captureTask = nil
        paintTask?.cancel()
        paintTask = nil
        hideTool = nil
        if model != nil {
            model = nil
            presenter.hide(animated: false)
        }
    }

    /// Feedback (or its chooser) is opening over the card: the card goes without an answer (it
    /// was shown; the server offers it again a day later at the earliest).
    @_optimize(size) func feedbackOpening() {
        guard model != nil else { return }
        model = nil
        shownOffer = nil
        captureTask?.cancel()
        captureTask = nil
        paintTask?.cancel()
        paintTask = nil
        hideTool = nil
        presenter.hide(animated: false)
    }

    // MARK: Finding an ask

    /// The saved reports' look (the app active 3 s, or feedback opening): the saved answers go,
    /// and the config is asked for a due ask, at most every `minCheckInterval`.
    @_optimize(size)
    func gateLooked() {
        guard !NetworkBridge.isUnitTestProcess || runsInUnitTests else { return }
        let settings = PintivStore.shared.snapshot
        guard settings.isEnabled, settings.projectKey != nil, !PintivFailSafe.isTripped else { return }
        flushAnswers()
        let time = now()
        if let lastCheck, time - lastCheck < Self.minCheckInterval { return }
        guard !checking, model == nil else { return }
        checking = true
        lastCheck = time
        let network = network()
        let started = generation
        Self.background {
            let offer = network.mayHaveFixAsk() ? await network.fetchFixAsk() : nil
            let answered = offer.map { network.hasSavedFixAnswer(askId: $0.ask.id) } ?? false
            FixAskCoordinator.onMain {
                let coordinator = FixAskCoordinator.shared
                coordinator.checking = false
                guard coordinator.generation == started, let offer, !answered,
                      offer.scope == nil || offer.scope == network.currentScope else { return }
                coordinator.offer(offer)
            }
        }
    }

    /// A config fetched in this launch (any: an open's too) carried an ask. Off the main thread.
    @_optimize(size) nonisolated static func configFetched(_ config: RemoteConfig, scope: String, network: PintivNetwork) {
        guard let offer = FixAskOffer(config, scope: scope) else { return }
        let answered = network.hasSavedFixAnswer(askId: offer.ask.id)
        guard !answered else { return }
        onMain {
            // Only while it is still the current project's and person's: a fetch that ran across
            // an `identify` of someone else, a `reset()` or a switch kept none.
            guard network.keptFixAsk()?.id == offer.ask.id, network.currentScope == scope else { return }
            FixAskCoordinator.shared.offer(offer)
        }
    }

    /// Holds the ask until it can show (a newer one replaces one not shown yet).
    @_optimize(size) func offer(_ offer: FixAskOffer) {
        guard !PintivFailSafe.isTripped, !handled.contains(offer.ask.id), model == nil,
              sessionStart != nil || isAppActive() else { return }
        if sessionStart == nil { sessionStart = now() }
        held = offer
        scheduleEvaluate(after: 0)
    }

    // MARK: Showing

    @_optimize(size) private func scheduleEvaluate(after delay: TimeInterval) {
        guard !evaluateScheduled else { return }
        evaluateScheduled = true
        let started = generation
        schedule(delay) {
            PintivFailSafe.run(.other) {
                let coordinator = FixAskCoordinator.shared
                coordinator.evaluateScheduled = false
                guard coordinator.generation == started else {
                    if coordinator.held != nil { coordinator.scheduleEvaluate(after: 0) }
                    return
                }
                coordinator.evaluate()
            }
        }
    }

    /// The rules' state now.
    @_optimize(size) func eligibilityState() -> FixAskEligibility.State {
        let settings = PintivStore.shared.snapshot
        let elapsed = sessionStart.map { now() - $0 } ?? 0
        return FixAskEligibility.State(isEnabled: settings.isEnabled, failSafeTripped: PintivFailSafe.isTripped,
                                       appActive: isAppActive(), sessionSeconds: elapsed,
                                       feedbackOpen: isFeedbackOpen(), pintivScreenShowing: isPintivScreenShowing(),
                                       holdsPrompts: settings.holdsPrompts, appBusy: isAppBusy())
    }

    /// Shows the held ask when the rules allow it now; otherwise looks again when they might.
    @_optimize(size)
    func evaluate() {
        guard let offer = held, model == nil else { return }
        guard !handled.contains(offer.ask.id) else {
            held = nil
            return
        }
        switch FixAskEligibility.check(offer.ask, eligibilityState()) {
        case .off?:
            held = nil
        case .inactive?:
            // The app becoming active looks again.
            break
        case .sessionStart(let remaining)?:
            scheduleEvaluate(after: remaining)
        case .pinMode?, .pintivScreen?:
            scheduleEvaluate(after: Self.busyRecheck)
        case .held?:
            // No polling: `holdEnded` looks again.
            waitedForApp = true
        case .appBusy?:
            waitedForApp = true
            scheduleEvaluate(after: Self.busyRecheck)
        case nil:
            if waitedForApp {
                // Nothing holds it now: once more in a second, never between two screens.
                waitedForApp = false
                scheduleEvaluate(after: Self.busyRecheck)
            } else {
                show(offer)
            }
        }
    }

    @_optimize(size)
    private func show(_ offer: FixAskOffer) {
        let ask = offer.ask
        let model = FixAskModel(ask: ask, appVersion: appVersion)
        model.canAttach = !isScreenExcluded(offer.excludedScreenIds)
        shownOffer = offer
        model.attachScreen = model.canAttach
        model.onFixed = { [weak self] in self?.answer(.fixed, dismissed: false) }
        model.onStillHappening = { [weak self] in self?.stillHappening() }
        model.onDismiss = { [weak self] in self?.answer(.notNow, dismissed: true) }
        model.onSend = { [weak self] in self?.sendStillHappening() }
        model.onHideSomething = { [weak self] in self?.hideSomething() }
        // Counted the first time it shows, however it comes (the image ready, or the switch on again).
        model.onPreviewShown = { PintivStore.shared.emit(.reporterAskPreviewShown) }
        guard presenter.show(model: model, theme: PintivBranding.current()) else {
            // No foreground scene: it stays held for the next look.
            scheduleEvaluate(after: Self.busyRecheck)
            return
        }
        held = nil
        handled.insert(ask.id)
        self.model = model
        PintivStore.shared.emit(.reporterAskShown)
        let network = network()
        Self.background { await network.markFixAskShown(askId: ask.id) }
        loadQuote(for: model, offer: offer, network: network)
    }

    /// The offer of the card on screen: its config's Hide in screenshots, excluded screens and scope.
    private var shownOffer: FixAskOffer?

    /// Whether the screen on show now may be attached: not excluded by the app or the project.
    @_optimize(size) private func mayAttachNow() -> Bool {
        guard let shownOffer else { return false }
        return !isScreenExcluded(shownOffer.excludedScreenIds)
    }

    /// The quote's thumbnail and date, from My feedback (the person's own list, which carries
    /// the thumbnail's link). Nothing when My feedback is off or the item isn't in it.
    @_optimize(size)
    private func loadQuote(for model: FixAskModel, offer: FixAskOffer, network: PintivNetwork) {
        let ask = model.ask
        // The ask's own details first: a null one shows nothing and is never looked up.
        if case .some(let at) = ask.reportedAt { model.sentAt = at }
        if case .some(let version) = ask.reportedVersion { model.reportedVersion = version }
        if case .some(let screen) = ask.screenName { model.screenName = screen }
        let needsDate = ask.reportedAt == nil
        // A link that isn't on the API's own base (scheme, host and port) is malformed: as absent.
        var ownLink: FixAskThumbnail?? = ask.thumbnail
        if case .some(.some(let thumbnail)) = ask.thumbnail, !Self.isAPIHost(thumbnail.url, network: network) { ownLink = nil }
        let needsThumbnail = ownLink == nil
        // My feedback only for what an older server left out, and only when it's on.
        let readsList = offer.myFeedback && (needsDate || needsThumbnail)
        var link: URL?
        // The ask's own link, once per ask shown: never past its expiry, only on the API's own host.
        if case .some(.some(let thumbnail)) = ownLink, thumbnail.expiresAt > Date() {
            link = thumbnail.url
        }
        guard readsList || link != nil else { return }
        let fetcher = thumbnailFetcher
        let askLink = link
        Self.background {
            var link = askLink
            var sentAt: Date?
            if readsList, case .success(let items) = await network.myFeedback(),
               let item = items.first(where: { $0.id == ask.reportId }) {
                if needsDate { sentAt = item.createdAt }
                if needsThumbnail { link = item.thumbnailURL }
            }
            // No credentials, no retry: a 404, a 503 or a failed load leaves the card without it.
            var image: UIImage?
            if let link, let data = await fetcher.data(for: link) {
                image = MyFeedbackThumbnails.decode(data, maxPixelSize: MyFeedbackThumbnails.maxPixelSize)
            }
            let thumbnail = image
            let date = sentAt
            FixAskCoordinator.onMain {
                guard let model = FixAskCoordinator.shared.model, model.ask.id == ask.id else { return }
                if let date { model.sentAt = date }
                if let thumbnail { model.thumbnail = thumbnail }
            }
        }
    }

    /// Whether `url` is on the API's own base: its scheme, host and port (or, in debug builds, the
    /// stub's thumbnail host).
    nonisolated static func isAPIHost(_ url: URL, network: PintivNetwork) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        #if DEBUG
        if host == DebugThumbnails.host { return true }
        #endif
        guard let base = URL(string: network.currentBase.urlString) else { return false }
        return host == base.host?.lowercased() && url.scheme?.lowercased() == base.scheme?.lowercased()
            && url.port == base.port
    }


    // MARK: Answering

    /// "Still happening": the card turns into the reply, and this screen is captured now (the
    /// card's own window is never in it), masked at the project's Hide in screenshots, without the
    /// keyboard. Memory only until it is sent (or saved, masked, to send later).
    @_optimize(size)
    private func stillHappening() {
        guard let model, model.stage == .ask else { return }
        model.stage = .reply
        // Checked again now: the app may have moved to an excluded screen while the card was up.
        if !mayAttachNow() {
            model.canAttach = false
            model.attachScreen = false
        }
        guard model.canAttach else { return }
        var options = PintivCaptureOptions(maxLongEdgePixels: Self.maxImageEdge, jpegQuality: Self.jpegQuality)
        options.hiding = ScreenshotHiding(serverValue: shownOffer?.screenshotHiding)
        options.leavesOutKeyboard = true
        let capture = capture
        captureTask = Task { [weak self, weak model] in
            let jpeg = await capture(options)
            // The preview's small copy, made off the main thread.
            let preview = await Self.previewImage(jpeg)
            guard let self, let model, self.model === model else { return }
            model.screenshot = jpeg
            if jpeg == nil {
                // No screenshot (capture busy or refused): the switch goes, text only.
                model.canAttach = false
                model.attachScreen = false
            }
            self.setPreview(preview, on: model)
        }
    }

    /// A small copy of `jpeg` for the preview, decoded off the main thread; nil for nil.
    @_optimize(size) nonisolated static func previewImage(_ jpeg: Data?) async -> UIImage? {
        guard let jpeg else { return nil }
        return await Task.detached(priority: .userInitiated) {
            // Any size the capture makes (not My feedback's thumbnail cap): no preview, no image.
            MyFeedbackThumbnails.decode(jpeg, maxPixelSize: previewPixels, maxBytes: previewMaxBytes)
        }.value
    }

    /// The preview shows `image` (the exact bytes that would be sent). When no preview can be
    /// made of the bytes, no image goes: the person never sends what they couldn't see.
    @_optimize(size) private func setPreview(_ image: UIImage?, on model: FixAskModel) {
        model.preview = image
        if image == nil, model.screenshot != nil {
            model.screenshot = nil
            model.canAttach = false
            model.attachScreen = false
        }
    }
    /// The hide tool on show over the card.
    private weak var hideTool: UIViewController?

    // MARK: Hide something

    /// "Hide something": the screenshot opens large in the hide tool (the one feedback's own review
    /// uses). Its boxes are painted into the JPEG off the main thread at Done, and the painted bytes
    /// take the place of the others in memory: the uncovered image is never sent or kept.
    @_optimize(size)
    private func hideSomething() {
        guard let model, model.stage == .reply, model.showsPreview, !model.hiding, !model.sending, hideTool == nil,
              let jpeg = model.screenshot else { return }
        model.hiding = true
        Task { [weak self, weak model] in
            // Decoded whole off the main thread (the hide tool shows it large).
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                      let decoded = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                else { return nil }
                return UIImage(cgImage: decoded)
            }.value
            guard let self, let model, self.model === model else { return }
            model.hiding = false
            guard let image, model.screenshot == jpeg else { return }
            self.openHideTool(image, model: model)
        }
    }

    @_optimize(size)
    private func openHideTool(_ image: UIImage, model: FixAskModel) {
        let tool = makeHideTool(
            image, PintivBranding.current(), {},
            { [weak self, weak model] masks in
                guard let self, let model else { return }
                self.closeHideTool()
                self.applyBoxes(masks, to: model)
            },
            { [weak self, weak model] in
                // "Remove screenshot": the switch goes off, the words go alone.
                self?.closeHideTool()
                model?.attachScreen = false
            },
            { [weak self] in self?.closeHideTool() })
        guard presenter.present(tool) else { return }
        hideTool = tool
        PintivStore.shared.emit(.reporterAskHideOpened)
    }

    @_optimize(size) private func closeHideTool() {
        guard hideTool != nil else { return }
        hideTool = nil
        presenter.dismissPresented()
    }

    /// Paints the hide tool's boxes into the screenshot (off the main thread). The painted bytes
    /// replace the screenshot and its preview; when painting fails, the screenshot goes (never an
    /// image without the boxes the person drew) and the words go alone.
    @_optimize(size)
    private func applyBoxes(_ masks: [CGRect], to model: FixAskModel) {
        let boxes = CustomerMaskPainter.capped(masks)
        guard !boxes.isEmpty, let jpeg = model.screenshot, self.model === model else { return }
        model.hiding = true
        PintivStore.shared.emit(.reporterAskHideUsed)
        paintTask = Task { [weak self, weak model] in
            let painted = await CustomerMaskPainter.paint(jpeg: jpeg, masks: boxes)
            let preview = await Self.previewImage(painted?.jpeg)
            guard let self, let model, self.model === model else { return }
            defer { model.hiding = false }
            guard let painted else {
                PintivUILog.debug("fix ask: boxes could not be painted; screenshot dropped")
                model.screenshot = nil
                model.preview = nil
                model.canAttach = false
                model.attachScreen = false
                return
            }
            model.screenshot = painted.jpeg
            self.setPreview(preview, on: model)
        }
    }

    @_optimize(size) private func sendStillHappening() {
        guard let model, model.stage == .reply, !model.sending else { return }
        model.sending = true
        let text = model.text
        let attach = model.canAttach && model.attachScreen
        let pending = captureTask
        let painting = paintTask
        Task { [weak self] in
            // The screenshot taken when the reply opened (a moment at most), and any boxes being
            // painted into it.
            await pending?.value
            await painting?.value
            guard let self, self.model === model else { return }
            // And once more at Send: never a screenshot of a screen excluded meanwhile.
            let image = attach && model.attachScreen && model.canAttach && self.mayAttachNow() ? model.screenshot : nil
            self.finish(.stillHappening, dismissed: false, text: text, image: image)
        }
    }

    @_optimize(size) private func answer(_ answer: FixAskAnswer, dismissed: Bool) {
        finish(answer, dismissed: dismissed, text: nil, image: nil)
    }

    /// Closes the card, counts the answer, and sends it (saved on the device when it can't go now).
    @_optimize(size)
    private func finish(_ answer: FixAskAnswer, dismissed: Bool, text: String?, image: Data?) {
        guard let model else { return }
        let askId = model.ask.id
        let scope = shownOffer?.scope
        self.model = nil
        shownOffer = nil
        captureTask?.cancel()
        captureTask = nil
        paintTask?.cancel()
        paintTask = nil
        hideTool = nil
        presenter.hide(animated: true)
        // Not now, ✕ and a tap outside are one count, as the web's (answers: fixed, still_happening).
        if dismissed || answer == .notNow {
            PintivStore.shared.emit(.reporterAskDismissed)
        } else {
            PintivStore.shared.emit(.reporterAskAnswered, properties: PintivEventProperties(answer: answer.rawValue))
        }
        if answer == .fixed { showToast() }
        let network = network()
        let started = generation
        Self.background {
            let outcome = await network.answerFixAsk(askId: askId, answer: answer, text: text, image: image, scope: scope)
            FixAskCoordinator.onMain {
                FixAskCoordinator.shared.answered(answer, outcome: outcome, generation: started)
            }
        }
    }

    @_optimize(size) private func answered(_ answer: FixAskAnswer, outcome: FixAnswerOutcome, generation started: Int) {
        guard started == generation else { return }
        switch outcome {
        case .saved(let retryLater):
            // Saved on the device: the network coming back sends it (the toast already said thanks).
            PintivReachability.shared.start("fixAnswers")
            if answer == .stillHappening { showSavedPill(retryLater) }
            if retryLater { flushWhenDue() }
        case .sent:
            if answer == .stillHappening { PintivAccessibility.announce(FixAskStrings.stillSent) }
        case .dropped:
            break
        }
    }

    // MARK: Saved answers

    /// Sends the answers saved on the device that are due (off the main thread), one flush at a time.
    @_optimize(size)
    func flushAnswers() {
        guard !flushing, PintivStore.shared.read(\.isEnabled), !PintivFailSafe.isTripped else { return }
        flushing = true
        let network = network()
        Self.background {
            await network.flushFixAnswers()
            let waiting = network.hasSavedFixAnswers
            FixAskCoordinator.onMain {
                let coordinator = FixAskCoordinator.shared
                coordinator.flushing = false
                if waiting {
                    // The network coming back sends them (after a relaunch too), as does the
                    // app's next return to the front (the saved reports' look).
                    PintivReachability.shared.start("fixAnswers")
                    coordinator.flushWhenDue()
                } else {
                    PintivReachability.shared.stop("fixAnswers")
                }
            }
        }
    }

    /// Runs disk and network work off the main thread.
    nonisolated static func background(_ work: @escaping @Sendable () async -> Void) {
        Task.detached(priority: .utility) { await work() }
    }

    /// Back on the main thread, inside pintiv's guard.
    nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        PintivMain.run { PintivFailSafe.run(.other) { body() } }
    }

    /// One flush when the soonest saved answer's wait is over (the device is online, so the
    /// network coming back won't send it): one timer at a time, dropped with the session.
    @_optimize(size)
    private func flushWhenDue() {
        guard !flushScheduled else { return }
        flushScheduled = true
        let network = network()
        let started = generation
        Self.background {
            let wait = network.nextFixAnswerTry().map { min(max($0.timeIntervalSince(network.clock.now()), 0), PintivNetwork.maxFixAnswerBackoff) + 1 }
            FixAskCoordinator.onMain {
                let coordinator = FixAskCoordinator.shared
                guard let wait, coordinator.generation == started else {
                    coordinator.flushScheduled = false
                    return
                }
                coordinator.schedule(wait) {
                    PintivFailSafe.run(.other) {
                        let coordinator = FixAskCoordinator.shared
                        coordinator.flushScheduled = false
                        guard coordinator.generation == started, coordinator.isAppActive() else { return }
                        coordinator.flushAnswers()
                    }
                }
            }
        }
    }

    private var flushScheduled = false

    // MARK: Other pintiv screens

    /// Whether one of pintiv's own screens shows in the app's scene: feedback's overlay, or a
    /// pintiv window other than the floating button and the bottom pills.
    @_optimize(size) static func pintivWindowShowing() -> Bool {
        guard let scene = PintivCapture.preferredScene() else { return false }
        return pintivWindowShowing(in: scene.windows)
    }

    /// `pintivWindowShowing()` for these windows.
    @_optimize(size) static func pintivWindowShowing(in windows: [UIWindow]) -> Bool {
        windows.contains { window in
            guard !window.isHidden, window.alpha > 0.01, !(window is FixAskWindow) else { return false }
            if window is PintivOverlayWindow { return true }
            if let pass = window as? PintivPassThroughWindow {
                return pass.pintivPart != .button && pass.pintivPart != .outbox
            }
            return false
        }
    }

    // MARK: The app's own screens

    /// Whether the app shows something over its screen (a view controller it presented: a sheet,
    /// a full-screen cover, an alert, SwiftUI's too, in any of the scene's app windows) or the
    /// person types in it (a text field or an editable text view of the app's has the focus, or
    /// another text input with the keyboard up). Main thread; a few reads.
    @_optimize(size) static func appBusy() -> Bool {
        guard let scene = PintivCapture.preferredScene() else { return false }
        if shared.appScreenShowing(in: scene.windows) { return true }
        PintivFirstResponder.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.pintivReportFirstResponder), to: nil, from: nil, for: nil)
        defer { PintivFirstResponder.found = nil }
        guard let view = PintivFirstResponder.found as? UIView, let window = view.window, !isPintivWindow(window) else {
            return false
        }
        if view is UITextField { return true }
        if let text = view as? UITextView { return text.isEditable }
        return shared.keyboardUp && view is UITextInput
    }

    /// How long a full-screen presented view controller stays up, unchanged, in active use before
    /// it counts as the app's own screen (an app whose main screen is itself presented).
    static let ownScreenSeconds: TimeInterval = 180

    /// A full-screen presented view controller the looks saw, and its seconds up in active use.
    private struct FullScreen {
        weak var controller: UIViewController?
        var seconds: TimeInterval
        var last: TimeInterval
    }

    /// Those seen in the last look only (bounded by what is on screen).
    private var fullScreens: [FullScreen] = []

    /// `appBusy()`'s presented view controller, for these windows: in one of the app's windows on
    /// show, its root presents one. A full-screen one (`coversWindow`) up, unchanged,
    /// `ownScreenSeconds` in active use is the app's own screen: what it presents counts instead.
    /// Sheets, alerts and anything not full screen count for as long as they're up. Active use: the
    /// time between two looks (once a second while something waits to show), 2 seconds at most
    /// each, so time in the background or with nothing waiting doesn't count. Every full-screen one
    /// in a stack counts its time at each look, so stacked ones end their 3 minutes together.
    @_optimize(size) func appScreenShowing(in windows: [UIWindow]) -> Bool {
        let time = now()
        var seen: [FullScreen] = []
        var busy = false
        for window in windows where !window.isHidden && window.alpha > 0.01 && !Self.isPintivWindow(window) {
            var below = window.rootViewController
            while let shown = below?.presentedViewController {
                below = shown
                guard Self.coversWindow(shown, window) else {
                    busy = true
                    continue
                }
                var entry = fullScreens.first { $0.controller === shown } ?? FullScreen(controller: shown, seconds: 0, last: time)
                entry.seconds += min(max(time - entry.last, 0), 2)
                entry.last = time
                seen.append(entry)
                if entry.seconds < Self.ownScreenSeconds { busy = true }
            }
        }
        fullScreens = seen
        return busy
    }

    /// Whether a presented view controller is full screen: presented `.fullScreen`, or its view
    /// covers the whole window with an opaque background (a custom transition's main UI). A dimmed
    /// or see-through one (a custom alert or bottom sheet) isn't.
    @_optimize(size) static func coversWindow(_ controller: UIViewController, _ window: UIWindow) -> Bool {
        if controller.modalPresentationStyle == .fullScreen { return true }
        guard let view = controller.viewIfLoaded, view.window === window,
              let color = view.backgroundColor?.resolvedColor(with: view.traitCollection),
              color.cgColor.alpha > 0.99 else { return false }
        return view.convert(view.bounds, to: window).contains(window.bounds)
    }

    @_optimize(size) static func isPintivWindow(_ window: UIWindow) -> Bool {
        window is PintivOverlayWindow || window is PintivPassThroughWindow || window is FixAskWindow
    }

    // MARK: Tests

    /// For tests: the session started `seconds` ago.
    @_optimize(size) func setSessionStartForTests(_ start: TimeInterval?) { sessionStart = start }

    /// For tests: the card on screen's model.
    var modelForTests: FixAskModel? { model }

    @_optimize(size) func resetForTests() {
        held = nil
        model = nil
        shownOffer = nil
        handled = []
        sessionStart = nil
        lastCheck = nil
        checking = false
        flushing = false
        flushScheduled = false
        evaluateScheduled = false
        waitedForApp = false
        keyboardUp = false
        fullScreens = []
        captureTask?.cancel()
        captureTask = nil
        paintTask?.cancel()
        paintTask = nil
        hideTool = nil
        generation &+= 1
    }
}

/// The first responder `FixAskCoordinator.appBusy()` asked for (cleared after each look).
@MainActor enum PintivFirstResponder {
    static weak var found: UIResponder?
}

extension UIResponder {
    /// The first responder answers `appBusy()`'s action sent to nobody in particular.
    @objc @MainActor func pintivReportFirstResponder() {
        PintivFirstResponder.found = self
    }
}
