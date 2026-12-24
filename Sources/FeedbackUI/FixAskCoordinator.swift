import FeedbackCore
import FeedbackNetwork
import UIKit

// "Is this fixed for you?". The server serves a due ask with the
// config (`fixAsk`); this holds it and shows the card at the next eligible moment:
//   - never in pin mode, nor while feedback (or its chooser) is opening;
//   - never in a session's first `minSessionSeconds` (5) seconds; a session starts when the app
//     becomes active and ends when it goes to the background (a held ask goes with it: the config
//     offers it again);
//   - never on top of another pintiv screen (feedback's overlay, the chooser, the screenshot
//     banner, the intro tour).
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
    }

    @_optimize(size) static func check(_ ask: FixAsk, _ state: State) -> FixAskWait? {
        if !state.isEnabled || state.failSafeTripped { return .off }
        if !state.appActive { return .inactive }
        // Never less than the task's 5 seconds, whatever a server sends (it may ask for more).
        let minimum = TimeInterval(max(ask.minSessionSeconds, FixAskEligibility.minSessionSeconds))
        if !(state.sessionSeconds >= minimum) {
            let remaining = state.sessionSeconds.isFinite ? minimum - state.sessionSeconds : minimum
            return .sessionStart(remaining: max(0.1, remaining))
        }
        // Pin mode is feedback mode: never then, whatever the rule says (the rule only adds).
        if state.feedbackOpen { return .pinMode }
        if state.pintivScreenShowing { return .pintivScreen }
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
    private var flushing = false
    /// The "Still happening" screenshot being taken for the card on screen.
    private var captureTask: Task<Void, Never>?

    // MARK: Starting

    /// From `configure` (the main queue's next turn): the app's active and background
    /// notifications only. No disk, no network.
    /// (The saved reports' observers call `becameActive` and `enteredBackground`.)
    @_optimize(size) func start() {
        if isAppActive(), sessionStart == nil { sessionStart = now() }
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
        generation &+= 1
    }

    /// `identify` named someone else, or `reset()`: nothing of the last person's stays.
    @_optimize(size) func forget() {
        generation &+= 1
        held = nil
        shownOffer = nil
        lastCheck = nil
        handled = []
        captureTask?.cancel()
        captureTask = nil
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
                                       feedbackOpen: isFeedbackOpen(), pintivScreenShowing: isPintivScreenShowing())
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
        case nil:
            show(offer)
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
        model.onNotNow = { [weak self] in self?.answer(.notNow, dismissed: false) }
        model.onDismiss = { [weak self] in self?.answer(.notNow, dismissed: true) }
        model.onSend = { [weak self] in self?.sendStillHappening() }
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
            guard let self, let model, self.model === model else { return }
            model.screenshot = jpeg
            if jpeg == nil {
                // No screenshot (capture busy or refused): the switch goes, text only.
                model.canAttach = false
                model.attachScreen = false
            }
        }
    }

    @_optimize(size) private func sendStillHappening() {
        guard let model, model.stage == .reply, !model.sending else { return }
        model.sending = true
        let text = model.text
        let attach = model.canAttach && model.attachScreen
        let pending = captureTask
        Task { [weak self] in
            // The screenshot taken when the reply opened (a moment at most).
            await pending?.value
            guard let self, self.model === model else { return }
            // And once more at Send: never a screenshot of a screen excluded meanwhile.
            let image = attach && self.mayAttachNow() ? model.screenshot : nil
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
        captureTask?.cancel()
        captureTask = nil
        generation &+= 1
    }
}
