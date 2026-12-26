import FeedbackCore
import FeedbackNetwork
import UIKit
import UIKit.UIGestureRecognizerSubclass

// App Review: in tester builds, while the project's config says so, the SDK
// saves each screen once per build, always masked at least at Hide in screenshots' `standard`
// level, and which tap led to the next screen, so the team can click through the build in pintiv's web app.
//
// Nothing runs at launch: the recorder starts only when, after feedback was asked to open in this
// launch, a config fetched in it says `reviewBuild.capture` for this build,
// and only in a tester build (Debug, TestFlight or internal: never an App Store install). It
// stops when the app turns `isEnabled` off, on `reset()`, when a later config says no, when the
// server refuses, and when pintiv's fail-safe tripped.

/// Why a screen wasn't saved: `buildReviewCaptureSkipped`'s `reason`. Fixed values only.
enum BuildReviewSkipReason: String, CaseIterable, Sendable {
    /// The device is in Low Data Mode.
    case lowData
    /// The screen is excluded (`Pintiv.excludedScreens`, or the project's excluded screen IDs).
    case excludedScreen
    /// No image could be made (masking or drawing failed): never an unmasked one instead.
    case captureFailed
    /// The person left the screen before its image was taken.
    case screenChanged
    /// The server's limits (screens per build, builds per app, image size).
    case limit
    /// The server refused it (the setting off, the plan, not a tester build).
    case refused
}

/// Whether this launch saves its screens, from what the SDK knows. Pure; unit-tested.
enum BuildReviewGate {
    /// The build to save screens for, or nil: the config (fetched in this launch, the project's
    /// off switch not on) says `capture`, `isEnabled` is on, pintiv's fail-safe hasn't tripped,
    /// the build is a tester build (Debug, TestFlight or internal; never `store`, whatever an
    /// identity token says: the server refuses store builds too; App Store, ad hoc and enterprise
    /// installs are `store`, even on the staging host: see `BuildFacts`), and the app's version and
    /// build number are valid.
    static func ref(config: RemoteConfig?, isEnabled: Bool, isTripped: Bool, buildKind: BuildKind,
                    app: AppBuild?) -> BuildReviewRef? {
        guard let config, config.enabled, config.buildReview.capture, isEnabled, !isTripped,
              buildKind != .store, let app else { return nil }
        return BuildReviewRef(app: app, kind: buildKind)
    }
}

/// The tapped element, for the tap that led to the next screen. Main thread.
enum BuildReviewTapTarget {
    /// The side of the area marked when no element is found (Apple's smallest tap target).
    static let fallbackSide: CGFloat = 44
    /// An element covering more of the window than this is a container, not what was tapped.
    static let maxShareOfWindow: CGFloat = 0.5
    /// The most views followed up from the one hit.
    static let maxDepth = 24

    /// The frame, in window coordinates, of what was tapped at `point`: the nearest control,
    /// table or collection cell, or accessibility element up from the view hit; else a 44-pt
    /// square around the point. Reads frames only, never text.
    @MainActor
    static func frame(at point: CGPoint, in window: UIWindow) -> CGRect {
        let bounds = window.bounds
        var view = window.hitTest(point, with: nil)
        var depth = 0
        while let current = view, current !== window, depth < maxDepth {
            if isElement(current) {
                return choose(current.convert(current.bounds, to: window), point: point, windowBounds: bounds)
            }
            view = current.superview
            depth += 1
        }
        return fallback(point: point, windowBounds: bounds)
    }

    @MainActor
    static func isElement(_ view: UIView) -> Bool {
        view is UIControl || view is UITableViewCell || view is UICollectionViewCell || view.isAccessibilityElement
    }

    /// `candidate` when it holds the point and isn't most of the window; the fallback square
    /// otherwise.
    static func choose(_ candidate: CGRect, point: CGPoint, windowBounds: CGRect) -> CGRect {
        let windowArea = windowBounds.width * windowBounds.height
        guard candidate.width.isFinite, candidate.height.isFinite, candidate.width > 0, candidate.height > 0,
              windowArea > 0, candidate.insetBy(dx: -1, dy: -1).contains(point),
              candidate.width * candidate.height <= windowArea * maxShareOfWindow else {
            return fallback(point: point, windowBounds: windowBounds)
        }
        return candidate
    }

    /// A 44-pt square centred on the point, kept inside the window.
    static func fallback(point: CGPoint, windowBounds: CGRect) -> CGRect {
        let side = min(fallbackSide, windowBounds.width, windowBounds.height)
        var x = point.x - side / 2
        var y = point.y - side / 2
        x = min(max(windowBounds.minX, x), windowBounds.maxX - side)
        y = min(max(windowBounds.minY, y), windowBounds.maxY - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }
}

/// Watches for taps on the app's window without taking part in them: it never recognizes (it
/// fails at the end of every touch), never delays or cancels touches, and recognizes
/// simultaneously with every other recognizer. A touch that moved more than `slop` (a scroll or a
/// drag) isn't a tap.
final class BuildReviewTapRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    static let slop: CGFloat = 10

    /// Called with the tap's point in the recognizer's view, on the main thread.
    var onTap: (@MainActor (CGPoint) -> Void)?
    private var start: CGPoint?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        PintivFailSafe.run(.capture) {
            if touches.count == 1, (event.allTouches?.count ?? 1) == 1, let touch = touches.first {
                start = touch.location(in: view)
            } else {
                start = nil
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        PintivFailSafe.run(.capture) {
            guard let start, let touch = touches.first else { return }
            let point = touch.location(in: view)
            if hypot(point.x - start.x, point.y - start.y) > Self.slop { self.start = nil }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        PintivFailSafe.run(.capture) {
            if let start, let touch = touches.first {
                let point = touch.location(in: view)
                if hypot(point.x - start.x, point.y - start.y) <= Self.slop {
                    MainActor.assumeIsolated { onTap?(point) }
                }
            }
            self.start = nil
        }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        start = nil
        state = .failed
    }

    override func reset() {
        super.reset()
        start = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// What the recorder sends through: the SDK's network (a fake in tests).
protocol BuildReviewSending: AnyObject, Sendable {
    func buildReviewCredentials() -> RequestCredentials?
    func sendBuildReviewScreen(credentials: RequestCredentials, ref: BuildReviewRef, screenKey: String,
                               image: Data?) async -> Result<BuildReviewScreenStatus, BuildReviewFailure>
    func sendBuildReviewTaps(credentials: RequestCredentials, ref: BuildReviewRef, fromScreenKey: String,
                             taps: [BuildReviewTap]) async -> Result<Int, BuildReviewFailure>
}

extension PintivNetwork: BuildReviewSending {}

/// Saves the screens and taps of a tester build. Main thread; the network, the JPEG encoding
/// and the outbox's disk work run off it. Bounded: one screen in flight, at most one image a
/// second, at most `maxScreensPerBuild` screens a launch, at most `maxPendingTaps` taps waiting.
@MainActor
final class BuildReviewRecorder {
    static let shared = BuildReviewRecorder()

    /// How long a screen must stay on show before its image is taken.
    static let settleDelay: TimeInterval = 1.0
    /// The least time between two images.
    static let minCaptureGap: TimeInterval = 1.0
    /// How often the screen on show is checked while recording.
    static let tickInterval: TimeInterval = 0.5
    /// A tap counts as the one that led to the next screen when that screen shows within this.
    static let tapWindow: TimeInterval = 3.0
    /// Taps waiting for their screen to be saved, at most (the oldest dropped first).
    static let maxPendingTaps = 200
    /// The outbox is looked at again at most this often while recording.
    static let flushInterval: TimeInterval = 60
    /// After a `429` or `5xx` without `Retry-After`, nothing is sent for this long.
    static let defaultBackoff: TimeInterval = 60

    // MARK: Seams (tests replace them)

    /// A monotonic clock, in seconds.
    var now: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
    /// The app's window (never pintiv's).
    var appWindow: @MainActor () -> UIWindow? = { BuildReviewRecorder.liveAppWindow() }
    /// The key of the screen on show, or nil.
    var screenKey: @MainActor (UIWindow?) -> String? = { BuildReviewKey.clean(ScreenName.current(appWindow: $0)) }
    /// Whether a screen is excluded (`Pintiv.excludedScreens`, the project's excluded screen IDs).
    var isExcluded: @MainActor (String, RemoteConfig) -> Bool = { key, config in
        BuildReviewRecorder.liveIsExcluded(key, config)
    }
    /// Whether the device is in Low Data Mode.
    var isLowData: @MainActor () -> Bool = { PintivReachability.shared.isConstrained }
    /// Whether the person is scrolling or dragging (the main run loop is tracking): no image then.
    var isScrolling: @MainActor () -> Bool = { RunLoop.main.currentMode == .tracking }
    /// The view controller on top of the app's window (nil: none), to tell after an image is taken
    /// that the same screen was on show the whole time, even when its name didn't change yet.
    var topScreen: @MainActor (UIWindow?) -> ObjectIdentifier? = { BuildReviewRecorder.liveTopScreen($0) }
    /// Whether a screen is coming or going (a push, a pop, a sheet presented or dismissed): no image then.
    var isTransitioning: @MainActor (UIWindow?) -> Bool = { BuildReviewRecorder.liveIsTransitioning($0) }
    /// Whether the app may record now: active, feedback not open.
    var isQuiet: @MainActor () -> Bool = {
        UIApplication.shared.applicationState == .active && !FeedbackSession.shared.isOpen
    }
    /// Takes the masked image.
    var capture: @MainActor (PintivCaptureOptions) async -> Data? = { options in
        await PintivCapture.capture(options).result?.jpegData
    }
    /// Whether `isEnabled` is on and the fail-safe hasn't tripped.
    var isAllowed: @MainActor () -> Bool = {
        PintivStore.shared.read(\.isEnabled) && !PintivFailSafe.isTripped
    }
    /// Where events go.
    var emit: @MainActor (PintivEvent, PintivEventProperties) -> Void = { event, properties in
        PintivStore.shared.emit(event, properties: properties)
    }
    /// Whether feedback was asked to open in this launch: only an open's config starts recording
    /// (the intro tour's background fetch alone never does).
    var hasOpened: @MainActor () -> Bool = { FeedbackSession.shared.hasAskedToOpen }
    /// Whether the recorder runs its own timer and tap recognizer (tests drive `tick()`).
    var usesTimer = true
    /// The outbox of screens that couldn't be sent (nil: none, in tests unless set).
    var outbox: BuildReviewOutbox? = BuildReviewOutbox.defaultDirectory().map { BuildReviewOutbox(directory: $0) }

    // MARK: State

    struct Session {
        var ref: BuildReviewRef
        var scope: String
        var config: RemoteConfig
        weak var network: (any BuildReviewSending)?
    }

    private(set) var session: Session?
    /// The screen on show, and since when.
    private(set) var currentKey: String?
    private var currentSince: TimeInterval = 0
    /// The screens done in this launch, per build: saved, already on the server, waiting in the
    /// outbox, or given up on. Each is asked about at most once a launch.
    private(set) var handled: [BuildReviewRef: Set<String>] = [:]
    /// The screens the server has (stored or exists), so their taps may be sent.
    private(set) var onServer: [BuildReviewRef: Set<String>] = [:]
    /// The screen being asked about or sent.
    private(set) var inFlight: String?
    private var lastCaptureAt: TimeInterval = -.infinity
    private var pausedUntil: TimeInterval = -.infinity
    /// Low Data Mode skips, counted once per screen.
    private var lowDataSkipped: Set<String> = []
    /// The last tap on the screen on show.
    private var lastTap: (fromKey: String, area: CGRect, bounds: CGRect, at: TimeInterval)?
    /// Taps waiting until their screen is on the server, per build and screen.
    private(set) var pendingTaps: [BuildReviewRef: [String: [BuildReviewTap]]] = [:]
    /// Links already recorded this launch (from, to), per build: each is sent once.
    private var links: [BuildReviewRef: Set<String>] = [:]
    private var flushingOutbox = false
    private var lastFlushAt: TimeInterval = -.infinity
    /// The outbox's disk work, in order (a delete queued after a save runs after it).
    private let diskQueue = DispatchQueue(label: "pintiv.buildreview.disk", qos: .utility)
    private var sendingTaps = false
    /// Bumped by `stop()`: work that started before it drops its result.
    private var generation = 0

    private var timer: Timer?
    private var recognizer: BuildReviewTapRecognizer?
    private var keyboardFrame: CGRect?
    private var keyboardObservers: [NSObjectProtocol] = []

    var isRecording: Bool { session != nil }

    // MARK: Starting and stopping

    /// A config was fetched in this launch (any thread). Starts, keeps or stops recording.
    nonisolated static func configFetched(_ config: RemoteConfig, scope: String, network: any BuildReviewSending,
                                          buildKind: BuildKind) {
        PintivFailSafe.onMain(.capture) {
            BuildReviewRecorder.shared.configArrived(config, scope: scope, network: network, buildKind: buildKind)
        }
    }

    func configArrived(_ config: RemoteConfig, scope: String, network: any BuildReviewSending,
                       buildKind: BuildKind, app: AppBuild? = .current) {
        guard let ref = BuildReviewGate.ref(config: config, isEnabled: isAllowed(), isTripped: false,
                                            buildKind: buildKind, app: app) else {
            if session != nil { PintivUILog.debug("App Review: off for this build") }
            stop()
            return
        }
        // Another project key or API host: nothing of the old one goes on (work in flight drops its
        // result, its taps and what this launch did for it are forgotten).
        if let old = session, old.scope != scope {
            stop()
            handled = [:]
            onServer = [:]
            links = [:]
            pausedUntil = -.infinity
        }
        let wasRecording = session != nil
        guard wasRecording || hasOpened() else { return }
        session = Session(ref: ref, scope: scope, config: config, network: network)
        guard !wasRecording else { return }
        PintivUILog.debug("App Review: recording this tester build")
        if usesTimer {
            startObserving()
            // Low Data Mode is read from the path monitor, which runs while someone needs it.
            PintivReachability.shared.start(Self.reachabilityUser)
        }
        flushOutbox()
    }

    /// Stops recording (`isEnabled` off, a config saying no, a refusal). What's in the outbox
    /// stays for a later launch.
    func stop() {
        generation &+= 1
        session = nil
        currentKey = nil
        inFlight = nil
        lastTap = nil
        pendingTaps = [:]
        // The links whose taps were waiting go with them, so a later visit can record them again.
        links = [:]
        lowDataSkipped = []
        flushingOutbox = false
        sendingTaps = false
        timer?.invalidate()
        timer = nil
        if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        recognizer = nil
        for observer in keyboardObservers { NotificationCenter.default.removeObserver(observer) }
        keyboardObservers = []
        keyboardFrame = nil
        if PintivReachability.shared.usersForTests.contains(Self.reachabilityUser) {
            PintivReachability.shared.stop(Self.reachabilityUser)
        }
    }

    static let reachabilityUser = "buildReview"

    /// `Pintiv.reset()`: stops, forgets what this launch did and deletes the outbox (off the main
    /// thread).
    func reset() {
        stop()
        handled = [:]
        onServer = [:]
        links = [:]
        lastCaptureAt = -.infinity
        pausedUntil = -.infinity
        if let outbox { diskQueue.async { outbox.removeAll() } }
    }

    /// `isEnabled` was set (any thread): turned off, every waiting App Review image is deleted, off
    /// the main thread (after any save already queued).
    nonisolated static func enabledChanged(_ isEnabled: Bool) {
        guard !isEnabled else { return }
        PintivFailSafe.onMain(.capture) { BuildReviewRecorder.shared.deleteWaitingImages() }
    }

    /// The launch check that also deletes old kept drafts (any thread): App Review images older
    /// than 7 days go, whatever the build; in an App Store build, or with pintiv turned off, they
    /// all go (none can ever be sent from it).
    nonisolated static func launchCheck() {
        PintivFailSafe.onMain(.capture) {
            BuildReviewRecorder.shared.launchCheck(buildKind: NetworkBridge.currentBuildKind,
                                                   isEnabled: PintivStore.shared.read(\.isEnabled))
        }
    }

    func launchCheck(buildKind: BuildKind, isEnabled: Bool) {
        guard let outbox else { return }
        if buildKind == .store || !isEnabled {
            deleteWaitingImages()
            return
        }
        // Listing the items drops those past `BuildReviewOutbox.maxAge`.
        diskQueue.async { _ = outbox.items() }
    }

    /// Deletes every waiting App Review image, off the main thread.
    func deleteWaitingImages() {
        if let outbox { diskQueue.async { outbox.removeAll() } }
    }

    /// Waits for the queued disk work (tests).
    func waitForDiskForTests() {
        diskQueue.sync {}
    }

    private func startObserving() {
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { _ in
            // Default run-loop mode only: no ticks while the person scrolls.
            PintivFailSafe.onMain(.capture) { BuildReviewRecorder.shared.tick() }
        }
        timer.tolerance = Self.tickInterval / 2
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
        let center = NotificationCenter.default
        keyboardObservers = [
            center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { note in
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                PintivFailSafe.onMain(.capture) { BuildReviewRecorder.shared.keyboardFrame = frame }
            },
            center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { _ in
                PintivFailSafe.onMain(.capture) { BuildReviewRecorder.shared.keyboardFrame = nil }
            },
        ]
    }

    /// The tap recognizer sits on the app's window on show (moved when that window changes).
    private func attachRecognizer(to window: UIWindow?) {
        guard usesTimer, let window else { return }
        if let recognizer, recognizer.view === window { return }
        if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        let recognizer = BuildReviewTapRecognizer()
        recognizer.onTap = { [weak window] point in
            guard let window else { return }
            BuildReviewRecorder.shared.tapped(at: point, in: window)
        }
        window.addGestureRecognizer(recognizer)
        self.recognizer = recognizer
    }

    static func liveAppWindow() -> UIWindow? {
        guard let scene = PintivCapture.preferredScene() else { return nil }
        let windows = scene.windows.filter {
            !$0.isHidden && $0.alpha > 0.01 && !$0.pintivExcludedFromCapture && !PintivCapture.isKeyboardWindow($0)
        }
        return windows.first(where: \.isKeyWindow) ?? windows.last
    }

    // MARK: Each tick

    /// Checks the screen on show: a new one starts its settle time (and takes the last tap as
    /// the one that led to it); one that has settled is asked about, then captured.
    func tick() {
        guard let session else { return }
        guard isAllowed() else {
            stop()
            return
        }
        guard isQuiet() else {
            // Feedback open, or the app not active: start over when it's back.
            currentKey = nil
            return
        }
        let window = appWindow()
        attachRecognizer(to: window)
        let key = screenKey(window)
        let time = now()
        if key != currentKey {
            if let key { linkLastTap(to: key, at: time, ref: session.ref, config: session.config) }
            currentKey = key
            currentSince = time
            lastTap = nil
            return
        }
        // Taps and saved screens that couldn't go earlier in this launch are tried again.
        if inFlight == nil, time >= pausedUntil, !isLowData() {
            sendTaps()
            if time - lastFlushAt >= Self.flushInterval { flushOutbox() }
        }
        guard let key, time - currentSince >= Self.settleDelay, inFlight == nil, time >= pausedUntil,
              time - lastCaptureAt >= Self.minCaptureGap else { return }
        var done = handled[session.ref] ?? []
        guard !done.contains(key) else { return }
        guard done.count < session.config.buildReview.maxScreensPerBuild else { return }
        if isExcluded(key, session.config) {
            done.insert(key)
            handled[session.ref] = done
            emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.excludedScreen.rawValue))
            return
        }
        if isLowData() {
            if lowDataSkipped.insert(key).inserted {
                emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.lowData.rawValue))
            }
            return
        }
        ask(key, session: session)
    }

    // MARK: A screen

    private func ask(_ key: String, session: Session) {
        guard let network = session.network, let credentials = network.buildReviewCredentials(),
              credentials.scope == session.scope else {
            stop()
            return
        }
        inFlight = key
        let started = generation
        let ref = session.ref
        Task { @MainActor in
            // Off the main thread: the request is built and sent by the network layer.
            let answer = await network.sendBuildReviewScreen(credentials: credentials, ref: ref, screenKey: key, image: nil)
            guard started == self.generation else { return }
            switch answer {
            case .success(.imageNeeded):
                await self.captureAndSend(key, ref: ref, network: network, credentials: credentials, started: started)
            case .success:
                self.saved(key, ref: ref, stored: false)
            case .failure(.offline):
                // No connection: the image is taken now and waits in the outbox.
                await self.captureAndSend(key, ref: ref, network: nil, credentials: credentials, started: started)
            case .failure(let failure):
                self.failed(key, ref: ref, failure: failure)
            }
            if started == self.generation { self.inFlight = nil }
        }
    }

    /// Takes the screen's image, if it's still on show and settled, and sends it (or keeps it in
    /// the outbox when `network` is nil or the send can't go now).
    private func captureAndSend(_ key: String, ref: BuildReviewRef, network: (any BuildReviewSending)?,
                                credentials: RequestCredentials, started: Int) async {
        guard let session, started == generation, session.ref == ref else { return }
        guard !isScrolling() else {
            // Mid-scroll: not now. The screen is asked about again on a later quiet tick.
            return
        }
        let window = appWindow()
        guard !isTransitioning(window) else {
            // A screen coming or going: its name may still be the previous screen's. Asked again
            // on a later quiet tick.
            return
        }
        guard isQuiet(), screenKey(window) == key else {
            emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.screenChanged.rawValue))
            return
        }
        let topBefore = topScreen(window)
        lastCaptureAt = now()
        let jpeg = await capture(Self.captureOptions(config: session.config, keyboardFrame: keyboardFrame))
        guard started == generation else { return }
        // Checked again after the image: the same name, the same top screen, still not excluded and
        // no transition under way. Otherwise the image is dropped, never kept or sent.
        let windowAfter = appWindow()
        guard isQuiet(), !isTransitioning(windowAfter), screenKey(windowAfter) == key,
              topScreen(windowAfter) == topBefore, !isExcluded(key, session.config) else {
            emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.screenChanged.rawValue))
            return
        }
        guard let jpeg else {
            markHandled(key, ref: ref)
            emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.captureFailed.rawValue))
            return
        }
        guard let network else {
            keep(jpeg, key: key, ref: ref, scope: credentials.scope)
            return
        }
        let answer = await network.sendBuildReviewScreen(credentials: credentials, ref: ref, screenKey: key, image: jpeg)
        guard started == generation else { return }
        switch answer {
        case .success(let status):
            saved(key, ref: ref, stored: status == .stored)
            flushOutbox()
        case .failure(.offline), .failure(.retryLater), .failure(.unauthorized):
            if case .failure(.retryLater(let after)) = answer { pause(after) }
            if case .failure(.unauthorized) = answer { pause(Self.defaultBackoff) }
            keep(jpeg, key: key, ref: ref, scope: credentials.scope)
        case .failure(let failure):
            failed(key, ref: ref, failure: failure)
        }
    }

    /// How an App Review image is taken: at most `maxImageEdge` (1,600) pixels on its longest
    /// edge, as JPEG, always masked at `standard` whatever the project's Hide in screenshots says
    /// (the tester didn't choose what's on screen: secure, password, one-time code and card fields,
    /// and the app's marked views are always blanked, and web views unless the app opted them
    /// out; `standard` is the strictest level),
    /// without the keyboard's windows and with the keyboard's last frame painted over.
    static func captureOptions(config: RemoteConfig, keyboardFrame: CGRect?) -> PintivCaptureOptions {
        var options = PintivCaptureOptions(maxLongEdgePixels: CGFloat(config.buildReview.maxImageEdge), jpegQuality: 0.7)
        options.hiding = minimumHiding(ScreenshotHiding(serverValue: config.screenshotHiding))
        options.leavesOutKeyboard = true
        // Never holds the one capture slot: a feedback opened meanwhile still gets its screenshot.
        options.holdsCaptureSlot = false
        if let keyboardFrame, MaskGeometry.isUsableRect(keyboardFrame) { options.extraMasks = [keyboardFrame] }
        return options
    }

    /// The level an App Review image is masked at: at least `standard`. `standard` masks the most
    /// of the three, so it is always `standard`; a stricter level, if one is ever added, would
    /// apply as it is.
    static func minimumHiding(_ project: ScreenshotHiding) -> ScreenshotHiding {
        switch project {
        case .standard, .secureFieldsOnly, .none: return .standard
        }
    }

    /// Keeps the masked JPEG in the outbox (off the main thread), for a later send.
    private func keep(_ jpeg: Data, key: String, ref: BuildReviewRef, scope: String) {
        markHandled(key, ref: ref)
        guard let outbox else { return }
        diskQueue.async {
            outbox.save(scope: scope, ref: ref, screenKey: key, jpeg: jpeg)
        }
    }

    private func saved(_ key: String, ref: BuildReviewRef, stored: Bool) {
        markHandled(key, ref: ref)
        onServer[ref, default: []].insert(key)
        if stored { emit(.buildReviewCaptureSaved, .none) }
        sendTaps()
    }

    private func failed(_ key: String, ref: BuildReviewRef, failure: BuildReviewFailure) {
        switch failure {
        case .refused:
            emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.refused.rawValue))
            // The server's gates said no (the setting off, the plan, …): nothing more this launch,
            // until a config says yes again.
            stop()
        case .limit:
            markHandled(key, ref: ref)
            emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.limit.rawValue))
        case .retryLater(let after):
            pause(after)
        case .unauthorized:
            // The app's identity token was refused: asked again with the next one.
            pause(Self.defaultBackoff)
        case .offline, .screenNotSaved, .failed:
            // Asked again on a later visit (or launch); never more than once a tick.
            markHandled(key, ref: ref)
        }
    }

    private func markHandled(_ key: String, ref: BuildReviewRef) {
        handled[ref, default: []].insert(key)
    }

    private func pause(_ seconds: TimeInterval?) {
        let wait = min(3600, max(1, seconds ?? Self.defaultBackoff))
        pausedUntil = now() + wait
    }

    // MARK: Taps

    /// A tap on the app's window (main thread): kept as the last one on the screen on show.
    func tapped(at point: CGPoint, in window: UIWindow) {
        guard session != nil else { return }
        let frame = BuildReviewTapTarget.frame(at: point, in: window)
        tapped(area: frame, bounds: window.bounds, onScreen: screenKey(window))
    }

    /// A tap on `key`, the screen it landed on: when the ticks haven't seen that screen yet, the
    /// change is taken first (the tap before it led there), so the tap is never credited to the
    /// screen before.
    private func tapped(area: CGRect, bounds: CGRect, onScreen key: String?) {
        guard let session, let key else { return }
        let time = now()
        if key != currentKey {
            linkLastTap(to: key, at: time, ref: session.ref, config: session.config)
            currentKey = key
            currentSince = time
        }
        lastTap = (fromKey: key, area: area, bounds: bounds, at: time)
    }

    /// For tests: a tap with its element's frame already found.
    func tappedForTests(area: CGRect, bounds: CGRect, onScreen key: String? = nil) {
        tapped(area: area, bounds: bounds, onScreen: key ?? currentKey)
    }

    /// The screen changed to `key`: the last tap on the screen before it, if recent, led here.
    private func linkLastTap(to key: String, at time: TimeInterval, ref: BuildReviewRef, config: RemoteConfig) {
        guard let tap = lastTap, tap.fromKey != key, time - tap.at <= Self.tapWindow,
              !isExcluded(tap.fromKey, config), !isExcluded(key, config),
              let area = BuildReviewArea.fractions(of: tap.area, in: tap.bounds) else { return }
        let link = tap.fromKey + "\u{0}" + key
        guard links[ref, default: []].insert(link).inserted else { return }
        var waiting = pendingTaps[ref] ?? [:]
        waiting[tap.fromKey, default: []].append(BuildReviewTap(toScreenKey: key, x: area.x, y: area.y,
                                                                width: area.width, height: area.height))
        pendingTaps[ref] = Self.capped(waiting)
        sendTaps()
    }

    /// At most `maxPendingTaps` in all: the oldest screens' taps go first.
    static func capped(_ waiting: [String: [BuildReviewTap]]) -> [String: [BuildReviewTap]] {
        var total = waiting.values.reduce(0) { $0 + $1.count }
        guard total > maxPendingTaps else { return waiting }
        var kept = waiting
        for key in waiting.keys.sorted() where total > maxPendingTaps {
            var list = kept[key] ?? []
            while !list.isEmpty, total > maxPendingTaps {
                list.removeFirst()
                total -= 1
            }
            kept[key] = list.isEmpty ? nil : list
        }
        return kept
    }

    /// Sends the taps of screens the server has (one request at a time, up to 20 taps each).
    private func sendTaps() {
        guard !sendingTaps, let session, let network = session.network, !isLowData(),
              now() >= pausedUntil else { return }
        let ref = session.ref
        let ready = onServer[ref] ?? []
        guard let (fromKey, taps) = pendingTaps[ref]?.first(where: { ready.contains($0.key) && !$0.value.isEmpty }),
              let credentials = network.buildReviewCredentials(), credentials.scope == session.scope else { return }
        let batch = Array(taps.prefix(20))
        sendingTaps = true
        let started = generation
        Task { @MainActor in
            let answer = await network.sendBuildReviewTaps(credentials: credentials, ref: ref, fromScreenKey: fromKey,
                                                           taps: batch)
            guard started == self.generation else { return }
            self.sendingTaps = false
            switch answer {
            case .failure(.offline):
                return
            case .failure(.retryLater(let after)):
                self.pause(after)
                return
            case .failure(.refused):
                self.stop()
                return
            case .failure(.unauthorized):
                self.pause(Self.defaultBackoff)
                return
            case .success, .failure:
                // Sent, or refused for good (`screen_not_saved`, a limit): these go either way.
                var waiting = self.pendingTaps[ref] ?? [:]
                let rest = Array((waiting[fromKey] ?? []).dropFirst(batch.count))
                waiting[fromKey] = rest.isEmpty ? nil : rest
                self.pendingTaps[ref] = waiting
                self.sendTaps()
            }
        }
    }

    // MARK: The outbox

    /// Sends what the outbox keeps for this scope, oldest first, one at a time: asked first,
    /// the image only when the server needs it. Stops at the first that can't go now.
    func flushOutbox() {
        guard !flushingOutbox, let session, let network = session.network, let outbox, !isLowData(),
              now() >= pausedUntil else { return }
        flushingOutbox = true
        lastFlushAt = now()
        let scope = session.scope
        let started = generation
        Task { @MainActor in
            defer { if started == self.generation { self.flushingOutbox = false } }
            let items = await Task.detached(priority: .utility) { outbox.items().filter { $0.scope == scope } }.value
            for item in items {
                guard started == self.generation, self.isAllowed(), !self.isLowData(),
                      let credentials = network.buildReviewCredentials(), credentials.scope == scope else { return }
                var answer = await network.sendBuildReviewScreen(credentials: credentials, ref: item.ref,
                                                                 screenKey: item.screenKey, image: nil)
                if case .success(.imageNeeded) = answer {
                    guard let image = await Task.detached(priority: .utility, operation: { outbox.image(item) }).value else {
                        outbox.removeOffMain(item.id)
                        continue
                    }
                    answer = await network.sendBuildReviewScreen(credentials: credentials, ref: item.ref,
                                                                 screenKey: item.screenKey, image: image)
                }
                guard started == self.generation else { return }
                switch answer {
                case .success(let status):
                    outbox.removeOffMain(item.id)
                    self.onServer[item.ref, default: []].insert(item.screenKey)
                    if status == .stored { self.emit(.buildReviewCaptureSaved, .none) }
                case .failure(.offline), .failure(.unauthorized):
                    // Kept: tried again later (a new identity token, the connection back).
                    return
                case .failure(.retryLater(let after)):
                    self.pause(after)
                    return
                case .failure(.limit):
                    outbox.removeOffMain(item.id)
                    self.emit(.buildReviewCaptureSkipped, PintivEventProperties(reason: BuildReviewSkipReason.limit.rawValue))
                case .failure(.refused):
                    // Kept: the setting may be on again in a later launch (it expires after 7 days).
                    return
                case .failure:
                    outbox.removeOffMain(item.id)
                }
            }
            if started == self.generation { self.sendTaps() }
        }
    }

    // MARK: Tests

    /// The view controller on top of `window` (nil: none, or one of pintiv's windows).
    static func liveTopScreen(_ window: UIWindow?) -> ObjectIdentifier? {
        guard let root = ScreenName.appRoot(window) else { return nil }
        return ObjectIdentifier(ScreenName.topViewController(from: root))
    }

    /// Whether any view controller from `window`'s root to its top is in a transition: a push or
    /// pop animating, a sheet being presented or dismissed. A few pointer reads, bounded.
    static func liveIsTransitioning(_ window: UIWindow?) -> Bool {
        guard let root = ScreenName.appRoot(window) else { return false }
        var current = root
        for _ in 0..<ScreenName.maxDepth {
            if current.transitionCoordinator != nil || current.isBeingPresented || current.isBeingDismissed
                || current.isMovingToParent || current.isMovingFromParent {
                return true
            }
            if let presented = current.presentedViewController {
                if presented.isBeingPresented || presented.isBeingDismissed { return true }
                current = presented
            } else if let navigation = current as? UINavigationController, let top = navigation.topViewController {
                current = top
            } else if let tabs = current as? UITabBarController, let selected = tabs.selectedViewController {
                current = selected
            } else {
                return false
            }
        }
        return false
    }

    /// `key` is excluded, or, while a sheet with no name of its own is up, the name of the screen
    /// under it is (`ScreenName.nameUnderSheet`): a sheet over an excluded screen has a key of its
    /// own and stays excluded, as before it had one.
    static func liveIsExcluded(_ key: String, _ config: RemoteConfig, appWindow: UIWindow? = nil) -> Bool {
        let excluded = PintivStore.shared.read(\.excludedScreens)
        let under = ScreenName.nameUnderSheet(named: PintivStore.shared.read(\.screen),
                                              appWindow: appWindow ?? liveAppWindow())
        // An unnamed sheet's old shared class key (from before sheets were keyed by their content)
        // still excludes it.
        let oldKey = ScreenName.sharedClassKey(named: PintivStore.shared.read(\.screen),
                                               appWindow: appWindow ?? liveAppWindow())
        return [key, under, oldKey].contains { name in
            guard let name else { return false }
            return excluded.contains(name) || config.excludedScreenIds.contains(name)
        }
    }

    func resetForTests() {
        reset()
        handled = [:]
        now = { CACurrentMediaTime() }
        appWindow = { BuildReviewRecorder.liveAppWindow() }
        screenKey = { BuildReviewKey.clean(ScreenName.current(appWindow: $0)) }
        isExcluded = { key, config in BuildReviewRecorder.liveIsExcluded(key, config) }
        isLowData = { PintivReachability.shared.isConstrained }
        isQuiet = { UIApplication.shared.applicationState == .active && !FeedbackSession.shared.isOpen }
        capture = { options in await PintivCapture.capture(options).result?.jpegData }
        isAllowed = { PintivStore.shared.read(\.isEnabled) && !PintivFailSafe.isTripped }
        hasOpened = { FeedbackSession.shared.hasAskedToOpen }
        isScrolling = { RunLoop.main.currentMode == .tracking }
        topScreen = { BuildReviewRecorder.liveTopScreen($0) }
        isTransitioning = { BuildReviewRecorder.liveIsTransitioning($0) }
        lastFlushAt = -.infinity
        emit = { event, properties in PintivStore.shared.emit(event, properties: properties) }
        usesTimer = true
        outbox = BuildReviewOutbox.defaultDirectory().map { BuildReviewOutbox(directory: $0) }
    }

    var lastCaptureAtForTests: TimeInterval {
        get { lastCaptureAt }
        set { lastCaptureAt = newValue }
    }

    var keyboardFrameForTests: CGRect? {
        get { keyboardFrame }
        set { keyboardFrame = newValue }
    }
}

extension BuildReviewOutbox {
    /// Removes an item off the main thread.
    func removeOffMain(_ id: String) {
        DispatchQueue.global(qos: .utility).async { self.remove(id) }
    }
}

extension MaskGeometry {
    /// Whether a rect is finite and non-empty.
    static func isUsableRect(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite &&
            rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }
}
