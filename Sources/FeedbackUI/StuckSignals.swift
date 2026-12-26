import FeedbackCore
import FeedbackCoreObjC
import FeedbackNetwork
import UIKit

// "Where people get stuck" on iOS: per screen and app version, the SDK counts
// rage taps, taps that do nothing and going back and forth between two screens, and sends the
// counts once a day. Counts only: no screenshot, recording, text, position or user. It counts
// only while the app's `usageAnalytics` and `isEnabled` are on and the project's config says
// `stuckSignals: true`; nothing of it runs at launch (it starts with the saved reports' look,
// once the app has been active 3 s). See "Where people get stuck" in the README.

/// One tap as the hook saw it before the app handled it: what the 600 ms check compares with.
struct StuckPendingTap {
    var tap: StuckTap
    /// Whether the tapped view looks tappable (a control, an image, a label or a cell in a list).
    var looksTappable: Bool
    /// The state before the app handled the tap (nil: not taken; no dead-tap check then).
    var before: StuckChangeProbe.Snapshot?
}

/// What "something changed" means for a tap: another screen or top view controller, the app's
/// windows' views and layers changed (shown, hidden, faded, moved, scrolled, resized, turned,
/// recolored, redrawn, added, removed), or a request started (through `URLSession.shared`). Main thread;
/// bounded (`maxLayers`).
enum StuckChangeProbe {
    /// The most layers looked at per window set: past it the state is unknown (no dead tap).
    static let maxLayers = 4000

    struct Snapshot: Equatable {
        var screen: String
        var topController: ObjectIdentifier?
        var layers: Int
        var requests: Int
    }

    /// The state now, or nil when it can't be told within the bounds.
    @MainActor
    static func snapshot(windows: [UIWindow], screen: String, topController: UIViewController?) -> Snapshot? {
        var hasher = Hasher()
        var count = 0
        for window in windows {
            hasher.combine(ObjectIdentifier(window))
            guard hashLayers(window.layer, into: &hasher, count: &count) else { return nil }
        }
        return Snapshot(screen: screen, topController: topController.map(ObjectIdentifier.init), layers: hasher.finalize(),
                        requests: StuckRequestProbe.count)
    }

    /// An opacity to the nearest 5 % (0...20). An app's layer can hold NaN or an infinite
    /// opacity (a fade worked out from a height that is still 0): read as 0 or 1, never a crash.
    static func opacityStep(_ opacity: Float) -> Int {
        PintivNumber.int(PintivNumber.unitFraction(opacity) * 20, rounding: .toNearestOrAwayFromZero, in: 0...20)
    }

    /// Adds `root`'s layer tree (depth first, the model values only: never what it shows) to
    /// `hasher`; false past `maxLayers`.
    @MainActor
    private static func hashLayers(_ root: CALayer, into hasher: inout Hasher, count: inout Int) -> Bool {
        var stack: [CALayer] = [root]
        while let layer = stack.popLast() {
            count += 1
            if count > maxLayers { return false }
            hasher.combine(ObjectIdentifier(layer))
            hasher.combine(layer.isHidden)
            // To the nearest 5 %: a dimmed or faded view is a change.
            hasher.combine(opacityStep(layer.opacity))
            let bounds = layer.bounds
            // The origin too: a scroll view's offset.
            hasher.combine(bounds.origin.x)
            hasher.combine(bounds.origin.y)
            hasher.combine(bounds.size.width)
            hasher.combine(bounds.size.height)
            hasher.combine(layer.position.x)
            hasher.combine(layer.position.y)
            let transform = layer.transform
            hasher.combine(transform.m11)
            hasher.combine(transform.m12)
            hasher.combine(transform.m21)
            hasher.combine(transform.m22)
            hasher.combine(transform.m41)
            hasher.combine(transform.m42)
            // Colors and drawn content: by identity (a new color or image is a change).
            if let color = layer.backgroundColor { hasher.combine(color.hashValue) }
            if let color = layer.borderColor { hasher.combine(color.hashValue) }
            hasher.combine(layer.borderWidth)
            if let contents = layer.contents { hasher.combine(ObjectIdentifier(contents as AnyObject)) }
            if let shape = layer as? CAShapeLayer {
                if let path = shape.path { hasher.combine(path.hashValue) }
                if let fill = shape.fillColor { hasher.combine(fill.hashValue) }
                if let stroke = shape.strokeColor { hasher.combine(stroke.hashValue) }
            }
            if layer.isHidden { continue }
            if let sublayers = layer.sublayers { stack.append(contentsOf: sublayers) }
        }
        return true
    }
}

/// Counts the requests started through `URLSession.shared` (and the URL loading system's other
/// default users) while counting is on: a `URLProtocol` that is asked whether it handles each
/// request, counts it and says no. It never sees or keeps the request beyond that question, and
/// never handles one. Registered only while "Where people get stuck" counts.
final class StuckRequestProbe: URLProtocol {
    private static let lock = NSLock()
    private static var started = 0
    private static var registered = false

    /// How many requests started since it was registered.
    static var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.lock()
        started &+= 1
        lock.unlock()
        return false
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    static func setRegistered(_ on: Bool) {
        lock.lock()
        let change = registered != on
        registered = on
        lock.unlock()
        guard change else { return }
        if on { URLProtocol.registerClass(StuckRequestProbe.self) } else { URLProtocol.unregisterClass(StuckRequestProbe.self) }
    }
}

/// Sees the app's taps: a one-time hook on `UIWindow.sendEvent(_:)` (as `ShakeHook` hooks
/// `motionEnded`). The app's own handling runs exactly as before, outside pintiv's guard; pintiv's
/// part (a few pointer reads per touch, and for a tap the checks above) is guarded, and does
/// nothing at all while counting is off.
@MainActor
enum StuckTapHook {
    private static var isInstalled = false

    static func installOnce() {
        guard !isInstalled else { return }
        isInstalled = true
        let selector = #selector(UIWindow.sendEvent(_:))
        guard let method = class_getInstanceMethod(UIWindow.self, selector),
              let types = method_getTypeEncoding(method) else { return }
        typealias Implementation = @convention(c) (AnyObject, Selector, UIEvent) -> Void
        let previous = unsafeBitCast(method_getImplementation(method), to: Implementation.self)
        let hook: @convention(block) (AnyObject, UIEvent) -> Void = { window, event in
            var pending: StuckPendingTap?
            if StuckSignalsCoordinator.isCounting, Thread.isMainThread, event.type == .touches,
               let window = window as? UIWindow {
                PintivFailSafe.run(.other) {
                    pending = MainActor.assumeIsolated { StuckSignalsCoordinator.shared.touchesBegin(window, event) }
                }
            }
            // The app's own handling: never inside pintiv's guard.
            previous(window, selector, event)
            if let pending {
                PintivFailSafe.run(.other) {
                    MainActor.assumeIsolated { StuckSignalsCoordinator.shared.tapHandled(pending) }
                }
            }
        }
        let implementation = imp_implementationWithBlock(hook)
        if !class_addMethod(UIWindow.self, selector, implementation, types) {
            method_setImplementation(method, implementation)
        }
    }
}

/// Runs "Where people get stuck" on the device: turns counting on and off, feeds the taps, screens
/// and sessions to `StuckSignalsDetector`, keeps the counts in `StuckSignalsStore` and sends the
/// finished days (`StuckSignalsSender`). Main thread; the disk and the network off it.
@MainActor
final class StuckSignalsCoordinator {
    static let shared = StuckSignalsCoordinator()

    /// How long after a tap on something that looks tappable the app has to change something.
    static let deadTapWait: TimeInterval = 0.6
    /// The longest a tap may move (in points) and still be a tap.
    static let tapSlop: CGFloat = 12
    /// The longest a tap may last.
    static let tapDuration: TimeInterval = 0.8
    /// How soon new counts are written after they change.
    static let saveDelay: TimeInterval = 30
    /// The most touches followed at once.
    static let maxTouches = 10
    /// The most views looked at walking up from the touched one.
    static let maxAncestors = 16

    /// Read by the hook on every event: whether counting is on (main thread only).
    nonisolated(unsafe) static var isCounting = false

    // Seams (tests replace them).
    var network: () -> PintivNetwork = { NetworkBridge.network }
    var store = StuckSignalsStore(directory: StuckSignalsStore.defaultDirectory())
    var now: () -> TimeInterval = { CACurrentMediaTime() }
    var date: () -> Date = { Date() }
    var schedule: (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
    }
    /// Runs disk and network work off the main thread.
    var background: (_ work: @escaping @Sendable () async -> Void) -> Void = { work in
        Task.detached(priority: .utility) { await work() }
    }
    var isPathUsable: @Sendable () async -> Bool = { await StuckSignalsSender.liveIsPathUsable() }
    var isAppActive: () -> Bool = { UIApplication.shared.applicationState == .active }
    var isFeedbackBusy: () -> Bool = {
        let session = FeedbackSession.shared
        return session.isOpen || session.isWaitingForConfig || EntryCoordinator.shared.isActive
    }
    var appVersion: String? = StuckSignalRules.versionText(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
    var appBuild: String? = StuckSignalRules.versionText(Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
    /// The app's windows a change is looked for in.
    var appWindows: () -> [UIWindow] = {
        guard let scene = PintivCapture.preferredScene() else { return [] }
        return scene.windows.filter { !$0.isHidden && !$0.pintivExcludedFromCapture && !StuckSignalsCoordinator.isKeyboardWindow($0) }
    }

    /// Unit tests set it to run the look.
    var runsInUnitTests = false

    private var detector = StuckSignalsDetector()
    /// The project and API the counts are kept for (set when counting turns on).
    private var countingScope: String?
    private var observers: [NSObjectProtocol] = []
    /// Where each finger went down: its start, for "is it a tap", and (the first finger's) what
    /// it went down on.
    private struct TouchStart {
        var location: CGPoint
        var time: TimeInterval
        var screen: String?
        var element: String?
        var looksTappable = false
        var before: StuckChangeProbe.Snapshot?
    }

    /// The fingers followed (at most `maxTouches`): each one's touch, and its start at the same index.
    private var touchIDs: [ObjectIdentifier] = []
    private var touchStarts: [TouchStart] = []
    private var saveScheduled = false
    /// Bumped whenever counting turns off: a check scheduled before it does nothing.
    private var generation = 0
    /// A look (load, config, send) is running.
    private var looking = false

    // MARK: Turning on and off

    /// The saved reports' look (the app active 3 s, or feedback opening): the counts are read,
    /// the config asked for once a day, finished days sent, and counting turned on or off.
    func gateLooked() {
        // Unit tests drive it through their own seams.
        guard !looking, !NetworkBridge.isUnitTestProcess || runsInUnitTests else { return }
        looking = true
        let consent = Self.consent()
        guard consent.usageAnalytics, consent.isEnabled, !PintivFailSafe.isTripped,
              PintivStore.shared.read(\.projectKey) != nil else {
            looking = false
            stop(dropping: true)
            return
        }
        let network = network()
        let store = store
        let isPathUsable = isPathUsable
        let lookScope = network.stuckScopeID()
        background {
            store.load()
            if !network.stuckSignalsState().fresh { await network.fetchConfigForStuckSignals() }
            var state = network.stuckSignalsState()
            if state.on {
                // One project and API for the whole run: a configure meanwhile stops it.
                let result = await StuckSignalsSender.sendDue(
                    store: store, credentials: network.credentials(),
                    isCurrent: { network.credentials()?.scope == $0.scope },
                    transport: network.transport, clock: network.clock,
                    consent: { StuckSignalsCoordinator.consent() },
                    excludedScreens: { StuckSignalsCoordinator.excludedNow(network) }, isPathUsable: isPathUsable)
                if case .stop(let refusedScope) = result {
                    network.stuckSignalsRefused(scope: refusedScope)
                    state.on = false
                }
            }
            let on = state.on
            await MainActor.run {
                PintivFailSafe.run(.other) {
                    let coordinator = StuckSignalsCoordinator.shared
                    coordinator.looking = false
                    coordinator.apply(on: on, scope: lookScope)
                }
            }
        }
    }

    /// The screens excluded now (the app's and the project's): never sent, even if counted before
    /// they were excluded.
    nonisolated static func excludedNow(_ network: PintivNetwork) -> Set<String> {
        PintivStore.shared.snapshot.excludedScreens.union(network.stuckExcludedScreens())
    }

    /// The consent the counts need: `usageAnalytics` and `isEnabled`.
    nonisolated static func consent() -> (usageAnalytics: Bool, isEnabled: Bool) {
        let settings = PintivStore.shared.snapshot
        return (settings.usageAnalytics, settings.isEnabled)
    }

    /// `configure`'s `usageAnalytics`, `isEnabled` or the fail-safe changed: off at once (and
    /// what was counted dropped) when the consent is gone. Turning it back on waits for the next
    /// look.
    func settingsChanged() {
        let consent = Self.consent()
        if !consent.usageAnalytics || !consent.isEnabled || PintivFailSafe.isTripped { stop(dropping: true) }
    }

    /// Another project or API: the counts were the old one's.
    func projectChanged() {
        stop(dropping: true)
    }

    /// Turns counting on when the look found it on for `scope`, still the current project and API.
    private func apply(on: Bool, scope lookScope: String?) {
        let consent = Self.consent()
        guard on, consent.usageAnalytics, consent.isEnabled, !PintivFailSafe.isTripped,
              PintivStore.shared.read(\.projectKey) != nil else {
            // The config said false (or consent went meanwhile): counting stops, unsent counts go.
            stop(dropping: true)
            return
        }
        // Another project or API configured during the look: its own look decides.
        guard !Self.isCounting, let scope = network().stuckScopeID(), scope == lookScope else { return }
        Self.isCounting = true
        countingScope = scope
        detector = StuckSignalsDetector()
        StuckTapHook.installOnce()
        StuckRequestProbe.setRegistered(true)
        installObservers()
        PintivUILog.debug("stuck signals: counting")
    }

    /// Stops counting; `dropping` also forgets every count not sent (in memory and on disk).
    @_optimize(size)
    func stop(dropping: Bool) {
        let wasCounting = Self.isCounting
        Self.isCounting = false
        generation += 1
        clearTouches()
        detector.endSession()
        StuckRequestProbe.setRegistered(false)
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if dropping {
            let store = store
            store.dropAll()
            background { store.save() }
        } else {
            saveSoon(immediately: true)
        }
        if wasCounting { PintivUILog.debug("stuck signals: stopped") }
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            PintivFailSafe.onMain(.other) { StuckSignalsCoordinator.shared.enteredBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            PintivFailSafe.onMain(.other) { StuckSignalsCoordinator.shared.becameActive() }
        })
    }

    func enteredBackground() {
        // The wall clock: the gap includes the time the device slept.
        detector.enteredBackground(at: date().timeIntervalSince1970)
        clearTouches()
        saveSoon(immediately: true)
    }

    func becameActive() {
        detector.becameActive(at: date().timeIntervalSince1970)
    }

    // MARK: Screens

    /// The app named the screen on show (`Pintiv.screen`).
    func screenNamed() {
        guard Self.isCounting, !isFeedbackBusy(), let screen = currentScreen(window: nil) else { return }
        record(detector.screenShown(screen, at: now(), day: today()))
    }

    /// The screen on show as counted: `Pintiv.screen`, else the top view controller's class name
    /// (SwiftUI's hosting controllers aside: they would all be one screen). Nil when it isn't a
    /// name the API takes, or the screen is excluded from capture.
    func currentScreen(window: UIWindow?) -> String? {
        let settings = PintivStore.shared.snapshot
        if settings.isCurrentScreenExcluded { return nil }
        let projectExcluded = network().stuckExcludedScreens()
        let name: String?
        if let named = settings.screen, !named.isEmpty {
            name = named
        } else {
            let appWindow = window ?? appWindows().first(where: \.isKeyWindow)
            if let root = appWindow?.rootViewController, Self.isHosting(ScreenName.topViewController(from: root)) { return nil }
            name = ScreenName.fallback(appWindow: appWindow).map(Self.screenClassName)
        }
        guard let name, !projectExcluded.contains(name),
              !settings.excludedScreens.contains(name), StuckSignalRules.isValidScreen(name) else { return nil }
        return name
    }

    /// The system keyboard's windows (as capture tells them apart).
    nonisolated static func isKeyboardWindow(_ window: UIWindow) -> Bool {
        let name = NSStringFromClass(type(of: window))
        return name.hasSuffix("TextEffectsWindow") || name.hasSuffix("RemoteKeyboardWindow")
    }

    /// Whether a view controller is one of SwiftUI's hosting controllers (`UIHostingController`,
    /// a subclass of it, or SwiftUI's own navigation and presentation hosts): their class name
    /// would be one name for every SwiftUI screen.
    static func isHosting(_ controller: UIViewController) -> Bool {
        var current: AnyClass? = type(of: controller)
        var steps = 0
        while let cls = current, steps < 16 {
            let name = NSStringFromClass(cls)
            if name.contains("HostingController") || name.hasPrefix("SwiftUI.") || name.hasPrefix("_TtGC7SwiftUI") { return true }
            current = class_getSuperclass(cls)
            steps += 1
        }
        return false
    }

    /// A class name as a screen: without generic parameters.
    static func screenClassName(_ name: String) -> String {
        guard let generic = name.firstIndex(of: "<") else { return name }
        return String(name[..<generic])
    }

    private func topController(window: UIWindow) -> UIViewController? {
        guard let root = window.rootViewController else { return nil }
        return ScreenName.topViewController(from: root)
    }

    // MARK: Taps

    /// Before the app handles a touch event: follows fingers going down, and for a finger lifted
    /// after a tap, takes what the 600 ms check needs. O(1) for moves; nil unless it is a tap.
    func touchesBegin(_ window: UIWindow, _ event: UIEvent) -> StuckPendingTap? {
        guard !(window is PintivOverlayWindow), !(window is PintivPassThroughWindow), !window.pintivExcludedFromCapture,
              !StuckSignalsCoordinator.isKeyboardWindow(window), let touches = event.allTouches else { return nil }
        var ended: UITouch?
        for touch in touches where touch.window === window {
            let id = ObjectIdentifier(touch)
            switch touch.phase {
            case .began:
                if touchStarts.count >= Self.maxTouches { clearTouches() }
                let start = began(touch, in: window, first: touchStarts.isEmpty)
                _ = takeTouchStart(id)
                touchIDs.append(id)
                touchStarts.append(start)
            case .ended:
                if touches.count == 1 { ended = touch } else { _ = takeTouchStart(id) }
            case .cancelled:
                _ = takeTouchStart(id)
            default:
                break
            }
        }
        guard let touch = ended, let start = takeTouchStart(ObjectIdentifier(touch)),
              let screen = start.screen else { return nil }
        let location = touch.location(in: window)
        let time = now()
        guard StuckSignalsDetector.distance(location, start.location) <= Self.tapSlop,
              time - start.time <= Self.tapDuration, !isFeedbackBusy() else { return nil }
        let tap = StuckTap(time: time, location: location, screen: screen, element: start.element)
        return StuckPendingTap(tap: tap, looksTappable: start.looksTappable, before: start.before)
    }

    /// Forgets the finger `id` and returns where it went down (nil when it isn't followed).
    private func takeTouchStart(_ id: ObjectIdentifier) -> TouchStart? {
        guard let index = touchIDs.firstIndex(of: id) else { return nil }
        touchIDs.remove(at: index)
        return touchStarts.remove(at: index)
    }

    private func clearTouches() {
        touchIDs = []
        touchStarts = []
    }

    /// A finger went down, before the app sees it: the screen it is on is seen (an edge swipe
    /// back starts there), and for the first finger on something that looks tappable, the state
    /// the 600 ms check compares with is taken now, before the app (or the control's highlight,
    /// or a touch-down action) changes anything.
    private func began(_ touch: UITouch, in window: UIWindow, first: Bool) -> TouchStart {
        var start = TouchStart(location: touch.location(in: window), time: now())
        guard first, !isFeedbackBusy(), let screen = currentScreen(window: window) else { return start }
        record(detector.screenShown(screen, at: start.time, day: today()))
        let target = Self.target(of: touch.view)
        start.screen = screen
        start.element = target.element
        start.looksTappable = target.looksTappable
        if target.looksTappable {
            start.before = StuckChangeProbe.snapshot(windows: appWindows(), screen: screen, topController: topController(window: window))
        }
        return start
    }

    /// After the app handled the tap: counted, and a dead-tap check scheduled for a tap on
    /// something that looks tappable (not part of a burst).
    func tapHandled(_ pending: StuckPendingTap) {
        guard Self.isCounting else { return }
        if !network().stuckSignalsState().on {
            // A config fetched since said false: counting stops, unsent counts go.
            stop(dropping: true)
            return
        }
        let result = detector.tap(pending.tap, day: today())
        record(result.signals)
        guard !result.inBurst, pending.looksTappable, let before = pending.before else { return }
        let generation = generation
        schedule(Self.deadTapWait) { [weak self] in
            PintivFailSafe.run(.other) { self?.checkDeadTap(pending, before: before, generation: generation) }
        }
    }

    /// 600 ms after a tap: a dead tap when nothing changed.
    func checkDeadTap(_ pending: StuckPendingTap, before: StuckChangeProbe.Snapshot, generation: Int) {
        guard generation == self.generation, Self.isCounting, isAppActive(), !isFeedbackBusy(),
              !detector.isBurst(since: pending.tap.time) else { return }
        let windows = appWindows()
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.last,
              let screen = currentScreen(window: window) else { return }
        record(detector.screenShown(screen, at: now(), day: today()))
        guard let after = StuckChangeProbe.snapshot(windows: windows, screen: screen, topController: topController(window: window)),
              after == before else { return }
        record([.deadTap(screen: pending.tap.screen, element: pending.tap.element)])
    }

    /// What a tap hit: its element ID (an accessibility identifier, else the type of the nearest
    /// control, cell or image), and whether it looks tappable: a control (but not a text field or
    /// text view: they react by taking the keyboard), an image, or a label or image in a table or
    /// collection view's cell. Reads only identifiers and class names, never text.
    static func target(of view: UIView?) -> (element: String?, looksTappable: Bool) {
        guard let view else { return (nil, false) }
        var identifier: String?
        var typed: UIView?
        var looksTappable = false
        var inCell = false
        var current: UIView? = view
        var steps = 0
        while let candidate = current, steps < maxAncestors {
            if identifier == nil, let id = candidate.accessibilityIdentifier, !id.isEmpty,
               StuckSignalRules.isValidElement("id:" + id) {
                identifier = id
            }
            if candidate is UITextField || candidate is UITextView || candidate is UISearchBar {
                return (StuckSignalRules.elementID(identifier: identifier, typeName: className(candidate)), false)
            }
            if typed == nil, candidate is UIControl {
                typed = candidate
                looksTappable = true
            }
            if candidate is UITableViewCell || candidate is UICollectionViewCell {
                inCell = true
                if typed == nil { typed = candidate }
                break
            }
            if candidate is UIScrollView || candidate is UIWindow { break }
            current = candidate.superview
            steps += 1
        }
        if !looksTappable {
            if view is UIImageView {
                looksTappable = true
                typed = typed ?? view
            } else if inCell, view is UILabel || view is UIImageView {
                looksTappable = true
            } else if inCell {
                looksTappable = true
            }
        }
        let element = StuckSignalRules.elementID(identifier: identifier, typeName: className(typed ?? view))
        return (element, looksTappable)
    }

    private static func className(_ object: AnyObject) -> String {
        String(describing: type(of: object))
    }

    // MARK: Counts

    private func today() -> String { StuckSignalRules.utcDay(date()) }

    private func record(_ signals: [StuckSignal]) {
        guard !signals.isEmpty else { return }
        store.record(signals, day: today(), appVersion: appVersion, appBuild: appBuild, scope: countingScope)
        saveSoon(immediately: false)
    }

    /// Writes the counts off the main thread: within `saveDelay`, or at once (the background).
    private func saveSoon(immediately: Bool) {
        let store = store
        if immediately {
            background { store.save() }
            return
        }
        guard !saveScheduled else { return }
        saveScheduled = true
        schedule(Self.saveDelay) { [weak self] in
            self?.saveScheduled = false
            self?.background { store.save() }
        }
    }

    // MARK: Tests

    func resetForTests() {
        stop(dropping: false)
        looking = false
        saveScheduled = false
        detector = StuckSignalsDetector()
    }
}
