import FeedbackNetwork
import UIKit

// The intro tour (the where-to-find tips and the three step tips), built into the SDK. Every tip
// uses the dark tip bubble, shows once per install (`Pintiv.reset()` starts over) and is counted,
// never its text. The pure parts (the visit rule, each tip's gate, the events) live here so they
// are tested without windows; the bubbles are in TourViews.swift.
//
// Nothing here touches the network. At `configure` it only reads and writes its small state
// (visits, tips seen) in the app's user defaults, off the main thread, and adds two app-lifecycle
// observers; the where-to-find tips check the screen once a second, and only while one of them is
// due (from the third visit, until it showed).

/// The tour's tips, by the name their events carry (`tip`).
enum TourTip: String, CaseIterable, Sendable, Codable {
    /// The anchored where-to-find tip: a bubble pointing at the app's own Send feedback row
    /// (`Pintiv.tour.anchor(_:)`).
    case whereToFind = "where_to_find"
    /// The unanchored where-to-find tip: no anchor, the config's `whereToFindText`: a bubble at
    /// the bottom.
    case whereToFindText = "where_to_find_text"
    /// The pin-mode tip: pin mode's first opening ("Tap the spot your feedback is about…").
    case tap
    /// The comment-box tip: the comment box's first opening ("Drag the pin to move it…").
    case adjust
    /// The after-send tip: the pintiv pin back after the first send ("Sent! You're still giving
    /// feedback…").
    case afterSend = "after_send"

    /// The three step tips: "Skip tips" ends them (not the where-to-find tips).
    var isPinModeTip: Bool { self == .tap || self == .adjust || self == .afterSend }
}

/// What the tour keeps per install.
struct TourState: Equatable, Codable {
    /// Visits counted on this install: launches, and returns after 30 minutes or more away.
    var visits = 0
    /// The tips already shown.
    var seen: Set<TourTip> = []
    /// "Skip tips" was tapped: the step tips are over (until `Pintiv.tour.resetPinModeTips()` or `reset()`).
    var skipped = false
    /// The last config's `tour` (nil until a config was read), for the next launches: the
    /// where-to-find tips show before feedback ever opens, with no network. Used only for the
    /// project and host it was read for (`scope`).
    var config: StoredTourConfig?
    /// The last config's `features.shake` let this install shake to open feedback (the unanchored
    /// tip's line).
    var shakeOn = false

    struct StoredTourConfig: Equatable, Codable {
        /// The project and host the config was read for (`TourCoordinator.currentScope`).
        var scope: String?
        /// False when the project's config turned feedback off (the remote off switch): no tips.
        var enabled = true
        var tips: Bool
        var whereToFind: Bool
        var whereToFindText: String?
        /// When the config was read (nil: unknown): a day later it is fetched again for the
        /// unanchored tip.
        var fetchedAt: Date?

        init(_ config: TourConfig, scope: String? = nil, enabled: Bool = true, fetchedAt: Date? = nil) {
            self.scope = scope
            self.enabled = enabled
            self.fetchedAt = fetchedAt
            tips = config.tips
            whereToFind = config.whereToFind
            whereToFindText = config.whereToFindText
        }

        var tourConfig: TourConfig {
            TourConfig(tips: tips, whereToFind: whereToFind, whereToFindText: whereToFindText)
        }
    }

    init(visits: Int = 0, seen: Set<TourTip> = [], skipped: Bool = false, config: StoredTourConfig? = nil,
         shakeOn: Bool = false) {
        self.visits = visits
        self.seen = seen
        self.skipped = skipped
        self.config = config
        self.shakeOn = shakeOn
    }

    private enum CodingKeys: String, CodingKey { case visits, seen, skipped, config, shakeOn }

    /// Each field on its own: a missing or unreadable one takes its default (an unknown tip name
    /// is dropped), so a newer or older saved state never loses the rest.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        visits = (try? container.decodeIfPresent(Int.self, forKey: .visits)) ?? 0
        let names = (try? container.decodeIfPresent([String].self, forKey: .seen)) ?? []
        seen = Set(names.compactMap(TourTip.init(rawValue:)))
        skipped = (try? container.decodeIfPresent(Bool.self, forKey: .skipped)) ?? false
        config = try? container.decodeIfPresent(StoredTourConfig.self, forKey: .config)
        shakeOn = (try? container.decodeIfPresent(Bool.self, forKey: .shakeOn)) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(visits, forKey: .visits)
        try container.encode(seen.map(\.rawValue).sorted(), forKey: .seen)
        try container.encode(skipped, forKey: .skipped)
        try container.encodeIfPresent(config, forKey: .config)
        try container.encode(shakeOn, forKey: .shakeOn)
    }

    /// The most bytes of saved state read back (a few hundred in practice).
    static let maxStoredBytes = 4_096
}

/// The tour's rules: pure, unit-tested.
enum TourRules {
    /// A return to the foreground after this long in the background is a new visit.
    static let visitGap: TimeInterval = 30 * 60
    /// The where-to-find tips show from this visit on.
    static let whereToFindFromVisit = 3
    /// The unanchored where-to-find tip shows this long after the app comes to the foreground.
    static let textDelay: TimeInterval = 5
    /// The anchored view must be at least this much on screen for the anchored tip.
    static let minimumVisibleFraction: CGFloat = 0.5
    /// The most visits counted (the count only needs to reach 3).
    static let maxVisits = 1_000

    /// Whether a return to the foreground is a new visit: after `visitGap` or more in the
    /// background. A clock that went backwards doesn't count. (A launch always counts.)
    static func isNewVisit(backgroundedAt: Date?, now: Date) -> Bool {
        guard let backgroundedAt else { return false }
        let away = now.timeIntervalSince(backgroundedAt)
        return away.isFinite && away >= visitGap
    }

    static func addingVisit(_ state: TourState) -> TourState {
        var state = state
        state.visits = min(maxVisits, max(0, state.visits) + 1)
        return state
    }

    /// The where-to-find tip due now, if any: the anchored one with an anchor, else the unanchored
    /// one with the config's text. Neither an anchor nor text: none.
    static func whereToFindTip(state: TourState, config: TourConfig, hasAnchor: Bool) -> TourTip? {
        guard config.whereToFind, state.visits >= whereToFindFromVisit else { return nil }
        if hasAnchor { return state.seen.contains(.whereToFind) ? nil : .whereToFind }
        guard config.whereToFindText != nil, !state.seen.contains(.whereToFindText) else { return nil }
        return .whereToFindText
    }

    /// How old a kept config may get before the unanchored tip's fetch reads it again.
    static let keptConfigLifetime: TimeInterval = 24 * 60 * 60
    /// The fetch for the unanchored tip starts from this visit.
    static let configFetchFromVisit = 2

    /// Whether to fetch the config for the unanchored where-to-find tip: from the 2nd visit, no
    /// anchor, that tip not seen yet, and no config kept for this project (`kept`), or one a day
    /// old or more (or from a clock that went back).
    static func needsConfigFetch(state: TourState, kept: TourState.StoredTourConfig?, hasAnchor: Bool,
                                 now: Date) -> Bool {
        guard !hasAnchor, state.visits >= configFetchFromVisit, !state.seen.contains(.whereToFindText) else { return false }
        guard let kept else { return true }
        guard let fetchedAt = kept.fetchedAt else { return true }
        let age = now.timeIntervalSince(fetchedAt)
        return !age.isFinite || age < 0 || age >= keptConfigLifetime
    }

    /// Whether a step tip (pin mode, comment box, after send) may show: `tips` on, not skipped,
    /// not seen.
    static func showsPinModeTip(_ tip: TourTip, state: TourState, config: TourConfig) -> Bool {
        guard tip.isPinModeTip else { return false }
        return config.tips && !state.skipped && !state.seen.contains(tip)
    }

    /// `Pintiv.tour.resetPinModeTips()`: the step tips show again (seen and skipped forgotten); the
    /// where-to-find tips keep their state.
    static func showingAgain(_ state: TourState) -> TourState {
        var state = state
        state.seen.subtract(TourTip.allCases.filter(\.isPinModeTip))
        state.skipped = false
        return state
    }

    /// How much of `frame` lies inside `visible` (0 to 1); 0 for an empty or broken frame.
    static func visibleFraction(of frame: CGRect, in visible: CGRect) -> CGFloat {
        guard frame.width.isFinite, frame.height.isFinite, frame.minX.isFinite, frame.minY.isFinite,
              frame.width > 0, frame.height > 0 else { return 0 }
        let overlap = frame.intersection(visible)
        guard !overlap.isNull, !overlap.isEmpty else { return 0 }
        return (overlap.width * overlap.height) / (frame.width * frame.height)
    }

    /// The unanchored tip's words: the text and, with shake on, the second line.
    static func whereToFindTextLines(_ text: String, shakeOn: Bool) -> (String, String?) {
        (TourStrings.whereToFindText(text), shakeOn ? TourStrings.orShake : nil)
    }
}

/// The tour's words. Kept exactly as the Android SDK's.
enum TourStrings {
    static let whereToFind = "Spot a problem or have an idea? Tap Send feedback to point it out right on the screen."
    static func whereToFindText(_ place: String) -> String { "Send us feedback anytime: go to \(place)." }
    static let orShake = "Or shake your phone."
    static let tap = "Tap the spot your feedback is about. A pin drops there."
    static let adjust = "Drag the pin to move it."
    static let afterSend = "Sent! You're still giving feedback. Go to another screen and tap this icon again, or tap × to finish."
    static let gotIt = "Got it"
    static let skipTips = "Skip tips"
    static let gotItHint = "Closes this tip."
    static let skipTipsHint = "Closes this tip. No more tips show."
    /// The step a pin mode tip is, for VoiceOver (the dots are hidden from it).
    static func stepOf(_ step: Int) -> String { "Tip \(step) of 3" }
}

/// The tour's events, counts only (the tip's name, never its text).
enum TourEvent: Equatable {
    case shown(TourTip)
    case done(TourTip)
    case skipped(TourTip)
}

@MainActor
enum TourEvents {
    static func emit(_ event: TourEvent) {
        let (name, properties) = mapped(event)
        PintivStore.shared.emit(name, properties: properties)
    }

    nonisolated static func mapped(_ event: TourEvent) -> (PintivEvent, PintivEventProperties) {
        switch event {
        case let .shown(tip): return (.tourTipShown, PintivEventProperties(tip: tip.rawValue))
        case let .done(tip): return (.tourTipDone, PintivEventProperties(tip: tip.rawValue))
        case let .skipped(tip): return (.tourSkipped, PintivEventProperties(tip: tip.rawValue))
        }
    }
}

/// What the cached config says about the tour.
enum TourConfigReading: Equatable {
    /// No config cached (nothing is kept).
    case none
    /// The config turned feedback off (the remote off switch).
    case off
    /// The config's `tour`, and whether shake opens feedback for this install.
    case on(TourConfig, shakeOn: Bool)
}

/// Keeps the tour's state. The live one is the app's user defaults (pintiv's own key); tests give
/// a fake.
@MainActor
protocol TourStoring: AnyObject {
    /// Reads the state off the main thread and calls back on it.
    func load(_ completion: @escaping @MainActor (TourState) -> Void)
    func save(_ state: TourState)
    func clear()
}

/// The app's user defaults, read and written off the main thread (one serial queue, so a write
/// never lands before an earlier one).
@MainActor
final class TourUserDefaultsStore: TourStoring {
    nonisolated static let key = "dev.pintiv.tour.state"
    private nonisolated static let queue = DispatchQueue(label: "pintiv.tour.store", qos: .utility)
    /// The suite's name; nil: the app's standard defaults (tests use their own suite).
    private let suiteName: String?

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private nonisolated static func defaults(_ suiteName: String?) -> UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    nonisolated static func decode(_ data: Data?) -> TourState {
        guard let data, data.count <= TourState.maxStoredBytes,
              let state = try? JSONDecoder().decode(TourState.self, from: data) else { return TourState() }
        return state
    }

    func load(_ completion: @escaping @MainActor (TourState) -> Void) {
        let suiteName = suiteName
        Self.queue.async {
            let state = Self.decode(Self.defaults(suiteName).data(forKey: Self.key))
            DispatchQueue.main.async { PintivFailSafe.onMain(.other) { completion(state) } }
        }
    }

    func save(_ state: TourState) {
        guard let data = try? JSONEncoder().encode(state), data.count <= TourState.maxStoredBytes else { return }
        let suiteName = suiteName
        Self.queue.async { Self.defaults(suiteName).set(data, forKey: Self.key) }
    }

    func clear() {
        let suiteName = suiteName
        Self.queue.async { Self.defaults(suiteName).removeObject(forKey: Self.key) }
    }
}

/// Wrapper SDKs only (SPI, not public API): a tour anchor standing in for a box the wrapper draws
/// itself (Flutter's `PintivTourAnchor`, a view over the widget's box), measured again before each
/// look at its frame, so the tip follows it while the screen scrolls. Main thread.
@_spi(PintivWrapper)
@MainActor
public protocol PintivTourAnchorRefreshing: AnyObject {
    /// Moves the view to where its box is now, then calls `done` (on the main thread). The tour waits
    /// for `done` at most `TourCoordinator.anchorRefreshWait`, then looks at the frame as it is.
    func pintivRefreshTourAnchor(done: @escaping @MainActor () -> Void)
}

/// Shows the where-to-find tips over the app. The live one is a pass-through window; tests give a
/// fake.
@MainActor
protocol TourPresenting: AnyObject {
    /// Shows `tip`'s bubble: for the anchored tip under the spotlit anchor (`spotlight`, in the
    /// screen's coordinates) with the app dimmed around it; for the unanchored tip at the bottom,
    /// above `bottomLimit` (a tab bar's top, in the screen's coordinates) when given. `onGotIt`:
    /// "Got it". `onAnchorTouched`: (anchored tip) a touch on the anchor; `onTouchedOutside`:
    /// (anchored tip) a touch anywhere else. Both touches go on to the app. False when it can't
    /// (no foreground scene).
    func show(_ tip: TourTip, lines: (String, String?), spotlight: TourSpotlight?, bottomLimit: CGFloat?,
              theme: PintivTheme, onGotIt: @escaping @MainActor () -> Void,
              onAnchorTouched: @escaping @MainActor () -> Void,
              onTouchedOutside: @escaping @MainActor () -> Void) -> Bool
    /// Moves the anchored tip's spotlight (and its tip) to the anchor's frame now.
    func retarget(_ spotlight: TourSpotlight)
    /// A fresh config's Branding while a tip shows: the tip takes it (crossfaded when `animated`).
    func restyle(theme: PintivTheme, animated: Bool)
    func hide()
}

extension TourPresenting {
    /// Fakes: nothing shows.
    func restyle(theme: PintivTheme, animated: Bool) {}
}

/// The tour: counts visits, keeps the state, and decides when each tip shows. Main thread only.
@MainActor
final class TourCoordinator {
    static let shared = TourCoordinator()

    // Seams for the tests. The defaults are the app's defaults, a window, the clock and the app.
    var store: TourStoring = TourUserDefaultsStore()
    var presenterProvider: @MainActor () -> TourPresenting = { TourWindowPresenter() }
    var now: () -> Date = { Date() }
    /// What the cached config says about the tour (memory only). Read only as feedback opens,
    /// when the networking exists: never at launch.
    var readConfig: @MainActor () -> TourConfigReading = { TourCoordinator.liveConfigReading() }
    /// The project and host now (`configure`'s), which the kept config must match.
    var currentScope: @MainActor () -> String? = {
        let settings = PintivStore.shared.snapshot
        return settings.projectKey.map { "\(settings.apiHost.hostName)|\($0)" }
    }
    /// Whether a window is in the foreground and active (the anchored tip's anchor must be in
    /// one).
    var isWindowActive: @MainActor (UIWindow) -> Bool = { $0.windowScene?.activationState == .foregroundActive }
    /// Whether the app is in the background now (a background launch isn't a visit).
    var isAppInBackground: @MainActor () -> Bool = { UIApplication.shared.applicationState == .background }
    /// Whether pintiv's own UI is up or about to be (the overlay, the chooser, the waiting pin,
    /// the screenshot banner).
    var isPintivUIShowing: @MainActor () -> Bool = {
        let session = FeedbackSession.shared
        return session.isOpen || session.isWaitingForConfig || EntryCoordinator.shared.isActive
            || FeedbackTriggers.shared.isShowingBanner
    }
    /// `Pintiv.holdsPrompts`: the where-to-find tips wait (one on show stays).
    var isHeld: @MainActor () -> Bool = { PintivStore.shared.read(\.holdsPrompts) }
    /// The app shows something over its screen, or the person types in it: the tip waits.
    var isAppBusy: @MainActor () -> Bool = { FixAskCoordinator.appBusy() }
    /// Whether the app is active (in the foreground, taking touches).
    var isAppActive: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    /// Schedules a check (`TourRules.textDelay` for the unanchored tip; every second while a tip
    /// is due).
    var schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> EntryCancellable = { delay, action in
        MainQueueTimeout(delay: delay, action: action)
    }
    /// Whether the feature's off switches allow the tour at all (configured and enabled).
    var isAllowed: @MainActor () -> Bool = {
        let settings = PintivStore.shared.snapshot
        return settings.isEnabled && settings.projectKey != nil && !PintivFailSafe.isTripped
    }

    /// Nil until the saved state is read (then the tips can show).
    private(set) var state: TourState?
    private var started = false
    private var observers: [NSObjectProtocol] = []
    private var backgroundedAt: Date?
    private var activeSince: Date?
    private weak var anchorView: UIView?
    /// From the weak reference: an anchor the app freed counts as none.
    private var hasAnchor: Bool { anchorView != nil }
    private var keyboardShowing = false
    /// This process started in the background: its first return to the foreground is the visit.
    private var launchVisitPending = false
    /// The where-to-find checks since the app last became active.
    private var checksThisActivation = 0
    static let maxChecksPerActivation = 600
    private var check: EntryCancellable?
    private var presenter: TourPresenting?
    /// The where-to-find tip on show (anchored or not), if any.
    private(set) var showingTip: TourTip?
    /// Bumped on every reset, so a load that started before it is dropped.
    private var generation = 0
    /// Calls that came before the state was read, applied once it is (flags, so they stay bounded).
    private var pendingShowAgain = false
    private var pendingVisits = 0

    /// `configure`: the first call reads the saved state (off the main thread), counts this launch
    /// as a visit, and starts listening for the app's returns. Later calls do nothing.
    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.other) { self?.didEnterBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.other) { self?.willEnterForeground() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.other) { self?.didBecomeActive() }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.other) { self?.keyboardChanged(showing: true) }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            PintivFailSafe.onMain(.other) { self?.keyboardChanged(showing: false) }
        })
        if isAppActive() { activeSince = now() }
        // The launch counts as a visit once the app is active: now, or at its first activation
        // (a scene-based app configures before its scene connects; a launch in the background,
        // for a silent push or a fetch, counts only if the app comes forward).
        launchVisitPending = !isAppActive()
        let countsLaunch = !launchVisitPending
        loadState { coordinator in
            #if DEBUG
            coordinator.applyDebugLaunchArguments()
            #endif
            if countsLaunch { coordinator.update(TourRules.addingVisit) }
            coordinator.evaluate()
            coordinator.scheduleConfigFetchIfNeeded()
        }
    }

    #if DEBUG
    /// Debug builds only, for UI tests and screenshots: `-pintivDebugTourFresh YES` starts from a
    /// fresh state, `-pintivDebugTourVisits 2` sets the visits before this launch's (so this is
    /// the 3rd), `-pintivDebugTourText "Settings › Help"` and `-pintivDebugTourShake YES` stand in
    /// for a config kept from an earlier open, `-pintivDebugTourSeenAll YES` marks every tip seen.
    /// Never in release builds.
    private func applyDebugLaunchArguments() {
        // Launch arguments only (never the app's saved preferences).
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        func text(_ key: String) -> String? {
            if let value = arguments[key] as? String { return value }
            return (arguments[key] as? NSNumber)?.stringValue
        }
        func flag(_ key: String) -> Bool {
            guard let value = text(key)?.lowercased() else { return false }
            return value == "yes" || value == "1" || value == "true"
        }
        guard var current = state else { return }
        if flag("pintivDebugTourFresh") { current = TourState() }
        if let visits = text("pintivDebugTourVisits").flatMap({ Int($0) }) {
            current.visits = min(TourRules.maxVisits, max(0, visits))
        }
        if let place = text("pintivDebugTourText") {
            current.config = TourState.StoredTourConfig(TourConfig(whereToFindText: place), scope: currentScope(),
                                                        fetchedAt: now())
        }
        if flag("pintivDebugTourShake") { current.shakeOn = true }
        if flag("pintivDebugTourSeenAll") { current.seen = Set(TourTip.allCases) }
        state = current
    }
    #endif

    private func loadState(then action: @escaping @MainActor (TourCoordinator) -> Void) {
        let generationAtStart = generation
        store.load { [weak self] loaded in
            guard let self, self.generation == generationAtStart else { return }
            if self.state == nil { self.state = loaded }
            action(self)
            for _ in 0..<self.pendingVisits { self.update(TourRules.addingVisit) }
            if self.pendingShowAgain { self.update(TourRules.showingAgain) }
            let hadPending = self.pendingVisits > 0
            self.pendingVisits = 0
            self.pendingShowAgain = false
            if hadPending {
                self.evaluate()
                self.scheduleConfigFetchIfNeeded()
            }
        }
    }

    private func update(_ change: (TourState) -> TourState) {
        guard let current = state else { return }
        let changed = change(current)
        guard changed != current else { return }
        state = changed
        store.save(changed)
    }

    // MARK: The app's visits

    private func didEnterBackground() {
        backgroundedAt = now()
        activeSince = nil
        cancelCheck()
        // A tip on show goes with the app (it was seen).
        hideWhereToFind()
    }

    private func willEnterForeground() {
        var isNew = TourRules.isNewVisit(backgroundedAt: backgroundedAt, now: now())
        if launchVisitPending {
            launchVisitPending = false
            isNew = true
        }
        backgroundedAt = nil
        guard isNew, started else { return }
        if state != nil {
            update(TourRules.addingVisit)
        } else {
            pendingVisits = min(2, pendingVisits + 1)
        }
    }

    private func didBecomeActive() {
        if activeSince == nil { activeSince = now() }
        checksThisActivation = 0
        if launchVisitPending {
            launchVisitPending = false
            if state != nil {
                update(TourRules.addingVisit)
            } else if started {
                pendingVisits = min(2, pendingVisits + 1)
            }
        }
        evaluate()
        scheduleConfigFetchIfNeeded()
    }

    private func keyboardChanged(showing: Bool) {
        keyboardShowing = showing
        if showing { hideWhereToFind() }
    }

    // MARK: The config

    /// The kept config, when it was read for this project and host.
    private var keptConfig: TourState.StoredTourConfig? {
        guard let kept = state?.config, kept.scope == currentScope() else { return nil }
        return kept
    }

    /// The tour's config now: the last one read for this project and host (kept across
    /// launches), else the defaults.
    var config: TourConfig {
        keptConfig?.tourConfig ?? .default
    }

    /// The project's config turned feedback off (the remote off switch): no tips at all.
    var isRemotelyOff: Bool { keptConfig?.enabled == false }

    /// The project's shake to report, as the tips mention it: never while a wrapper's development
    /// build owns the shake (React Native's dev menu; `Pintiv.identifyWrapper`), where a shake
    /// doesn't open pintiv.
    private var shakeOn: Bool {
        guard keptConfig != nil, !FeedbackTriggers.shared.shakeOwnedByHost else { return false }
        return state?.shakeOn ?? false
    }

    /// Feedback is opening with a config: its `tour` (or its off switch) and shake are kept, for
    /// this open's tips and the next launches.
    func rememberConfig() {
        let reading = readConfig()
        let scope = currentScope()
        update { state in
            var state = state
            switch reading {
            case .none:
                return state
            case .off:
                state.config = TourState.StoredTourConfig(.default, scope: scope, enabled: false, fetchedAt: now())
                state.shakeOn = false
            case let .on(tour, shakeOn):
                state.config = TourState.StoredTourConfig(tour, scope: scope, fetchedAt: now())
                state.shakeOn = shakeOn
            }
            return state
        }
    }

    /// The live config's tour, from the cached config only (memory, no network).
    static func liveConfigReading() -> TourConfigReading {
        guard let setup = FeedbackSession.shared.servicesProvider().features?.featuresSetup() else { return .none }
        if setup.remoteOff { return .off }
        guard let tour = setup.tour else { return .none }
        return .on(tour, shakeOn: FeatureGate.isOn(.shake, setup))
    }

    // MARK: The unanchored tip's config before the first open

    /// Fetches the project's config off the main thread (`GET /v1/sdk/config`, the request an
    /// open's config fetch makes); the result goes to the cached config. A seam for tests.
    var fetchConfig: @MainActor () -> (@Sendable () async -> Void) = { TourCoordinator.liveConfigFetch() }

    /// The live fetch: the session's config decision (the stub's in the samples' debug builds).
    /// Never from a unit-test process, which gives its own (no test reaches a pintiv host).
    static func liveConfigFetch() -> @Sendable () async -> Void {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return {} }
        let decision = FeedbackSession.shared.awaitedDecision
        return { _ = await decision() }
    }
    /// The fetch waits this long after the app becomes active (launch has settled).
    static let configFetchDelay: TimeInterval = 3
    /// A config read by the fetch may land after the decision's 3-second wait: read again then.
    static let configRereadDelay: TimeInterval = 10
    /// One fetch per process at most.
    private(set) var configFetchStarted = false
    /// Whether the fetch may run at all. A seam for tests of the other tips.
    var configFetchAllowed = true
    private var configFetchTimer: EntryCancellable?

    /// From the 2nd visit, with no anchor and no config kept for this project (or one over a day
    /// old), the config is fetched once, in the background, a few seconds after the app becomes
    /// active, so the 3rd visit's unanchored tip has the team's words. An app with an anchor never
    /// fetches.
    func scheduleConfigFetchIfNeeded() {
        guard configFetchAllowed, !configFetchStarted, configFetchTimer == nil, started, isAppActive(),
              wantsConfigFetch() else { return }
        configFetchTimer = schedule(Self.configFetchDelay) { [weak self] in
            guard let self else { return }
            self.configFetchTimer = nil
            self.startConfigFetchIfStillNeeded()
        }
    }

    private func wantsConfigFetch() -> Bool {
        guard let state, isAllowed() else { return false }
        let kept = state.config?.scope == currentScope() ? state.config : nil
        return TourRules.needsConfigFetch(state: state, kept: kept, hasAnchor: hasAnchor, now: now())
    }

    private func startConfigFetchIfStillNeeded() {
        guard !configFetchStarted, isAppActive(), wantsConfigFetch() else { return }
        configFetchStarted = true
        let fetch = fetchConfig()
        let generationAtStart = generation
        Task { @MainActor [weak self] in
            await Task.detached(priority: .utility) { await fetch() }.value
            guard let self, self.generation == generationAtStart else { return }
            self.rememberConfig()
            self.evaluate()
            // The fetch goes on past the decision's wait: one more read a little later.
            guard self.readConfig() == .none else { return }
            self.configFetchTimer = self.schedule(Self.configRereadDelay) { [weak self] in
                guard let self, self.generation == generationAtStart else { return }
                self.configFetchTimer = nil
                self.rememberConfig()
                self.evaluate()
            }
        }
    }

    // MARK: Public API

    /// `Pintiv.tour.anchor(_:)`.
    func setAnchor(_ view: UIView?) {
        anchorView = view
        checksThisActivation = 0
        if showingTip == .whereToFind, view == nil { hideWhereToFind() }
        // The tip due may change (anchored ⇄ unanchored): the check starts again for it.
        if showingTip == nil { cancelCheck() }
        evaluate()
    }

    /// A SwiftUI anchor went away: cleared when it is the current one.
    func clearAnchor(ifIs view: UIView) {
        guard anchorView === view else { return }
        setAnchor(nil)
    }

    /// `Pintiv.tour.resetPinModeTips()`: the step tips show again the next time pin mode opens.
    func showAgain() {
        if state != nil {
            update(TourRules.showingAgain)
        } else {
            pendingShowAgain = true
        }
    }

    /// `Pintiv.reset()`: the tour starts over (no visits, nothing seen, no config kept); this
    /// visit counts as the first.
    func reset() {
        generation += 1
        pendingShowAgain = false
        pendingVisits = 0
        anchorTouchedAt = nil
        configFetchTimer?.cancel()
        configFetchTimer = nil
        hideWhereToFind()
        cancelCheck()
        store.clear()
        guard started else {
            state = nil
            return
        }
        let fresh = TourRules.addingVisit(TourState())
        state = fresh
        store.save(fresh)
        evaluate()
    }

    // MARK: The where-to-find tips

    /// pintiv caught an error of its own (`PintivFailSafe`): a where-to-find tip on show goes,
    /// with no event, and none shows again until the next launch (`isAllowed`).
    func failSafeTripped() {
        PintivUILog.debug("intro tour off: pintiv is off until the next launch")
        hideWhereToFind()
        cancelCheck()
    }

    /// The app turned pintiv off (`isEnabled = false`): a where-to-find tip on show goes, with no
    /// event, and none shows while it stays off (`isAllowed`).
    func turnedOff() {
        anchorTouchedAt = nil
        hideWhereToFind()
        cancelCheck()
    }

    /// Feedback is opening: a where-to-find tip on show goes (it was seen).
    func feedbackWillOpen() {
        // The anchor was touched just before: the tap on it opened feedback, so the tip is done.
        if let touched = anchorTouchedAt, now().timeIntervalSince(touched) >= 0,
           now().timeIntervalSince(touched) <= Self.anchorTapWindow {
            anchorTouchedAt = nil
            TourEvents.emit(.done(.whereToFind))
        }
        hideWhereToFind()
        cancelCheck()
    }

    /// A touch on the tip's anchor counts as done when feedback opens within this long (the anchor
    /// is the app's Send feedback row): a scroll that starts on the row only closes the tip.
    static let anchorTapWindow: TimeInterval = 1
    private var anchorTouchedAt: Date?

    /// The tip's anchor was touched (the touch goes on to the app): the tip closes now, and counts
    /// as done if feedback opens right after.
    private func anchorTouched(_ tip: TourTip) {
        guard showingTip == tip else { return }
        anchorTouchedAt = now()
        hideWhereToFind()
    }

    /// A touch outside the tip's anchor (a tap, or a scroll that goes on to the app): the tip
    /// closes, seen, not counted done (only "Got it" and a tap on the anchor are).
    private func touchedOutside(_ tip: TourTip) {
        guard showingTip == tip else { return }
        anchorTouchedAt = nil
        hideWhereToFind()
    }

    /// Feedback closed: a due tip may show again later.
    func feedbackDidClose() {
        checksThisActivation = 0
        evaluate()
    }

    /// Starts the check for the where-to-find tip due now, if any.
    func evaluate() {
        guard let state, started, showingTip == nil, isAllowed(), !isHeld(), !isRemotelyOff, isAppActive() else { return }
        guard let tip = TourRules.whereToFindTip(state: state, config: config, hasAnchor: hasAnchor) else {
            cancelCheck()
            return
        }
        guard check == nil else { return }
        let delay: TimeInterval
        if tip == .whereToFindText {
            let since = activeSince ?? now()
            delay = max(0, TourRules.textDelay - now().timeIntervalSince(since))
        } else {
            delay = 1
        }
        check = schedule(delay) { [weak self] in
            guard let self else { return }
            self.check = nil
            self.tick()
        }
    }

    private func cancelCheck() {
        check?.cancel()
        check = nil
    }

    /// One check: shows the tip when its moment is right, else looks again in a second. A wrapper's
    /// anchor is measured again first.
    func tick() {
        guard let state, showingTip == nil, isAllowed(), !isRemotelyOff, isAppActive(),
              TourRules.whereToFindTip(state: state, config: config, hasAnchor: hasAnchor) == .whereToFind,
              anchorView is PintivTourAnchorRefreshing else { return look() }
        afterAnchorRefresh { [weak self] in self?.look() }
    }

    /// The check itself, on the anchor's frame as it is now.
    private func look() {
        // Held (`Pintiv.holdsPrompts`): no look until the hold ends (its end looks again).
        guard let state, showingTip == nil, isAllowed(), !isHeld(), !isRemotelyOff, isAppActive(),
              let tip = TourRules.whereToFindTip(state: state, config: config, hasAnchor: hasAnchor) else { return }
        // The unanchored tip never before its 5 seconds in the foreground.
        var wait: TimeInterval = 1
        var early = false
        if tip == .whereToFindText {
            let elapsed = now().timeIntervalSince(activeSince ?? now())
            if elapsed < TourRules.textDelay {
                wait = TourRules.textDelay - elapsed
                early = true
            }
        }
        if !early, !isPintivUIShowing(), !keyboardShowing, !isAppBusy(), show(tip) { return }
        // Bounded: at most `maxChecksPerActivation` looks per activation (10 minutes); the next
        // activation, anchor or close of feedback starts again.
        checksThisActivation += 1
        guard check == nil, checksThisActivation <= Self.maxChecksPerActivation else { return }
        check = schedule(wait) { [weak self] in
            guard let self else { return }
            self.check = nil
            self.tick()
        }
    }

    /// The anchor's frame in the screen's coordinates when it is at least half on screen in a
    /// visible window; nil otherwise.
    func anchorFrameIfVisible() -> CGRect? {
        guard let view = anchorView, let window = view.window, !window.isHidden, window.alpha > 0.01,
              isWindowActive(window) else { return nil }
        var ancestor: UIView? = view
        while let current = ancestor {
            if current.isHidden || current.alpha < 0.01 { return nil }
            ancestor = current.superview
        }
        let inWindow = view.convert(view.bounds, to: window)
        guard TourRules.visibleFraction(of: inWindow, in: window.bounds) >= TourRules.minimumVisibleFraction else {
            return nil
        }
        return window.convert(inWindow, to: window.screen.coordinateSpace)
    }

    /// The anchored tip's spotlight: the visible anchor's frame and its corners.
    func anchorSpotlightIfVisible() -> TourSpotlight? {
        guard let frame = anchorFrameIfVisible(), let view = anchorView else { return nil }
        return TourSpotlight(frame: frame, cornerRadius: TourSpotlight.cornerRadius(of: view, frame: frame))
    }

    /// The top of a tab bar on show in the app's key window (screen coordinates), for the
    /// unanchored tip to sit above. Looks through at most `maxViewsSearched` views, on the main
    /// thread, only as that tip shows.
    func tabBarTop() -> CGFloat? {
        guard let window = tabBarWindow() else { return nil }
        var queue: [UIView] = [window]
        var index = 0
        while index < queue.count, index < Self.maxViewsSearched {
            let view = queue[index]
            index += 1
            if let bar = view as? UITabBar, !bar.isHidden, bar.alpha > 0.01, bar.window != nil {
                let frame = bar.convert(bar.bounds, to: window)
                guard frame.intersects(window.bounds), frame.minY > window.bounds.midY else { continue }
                return window.convert(frame, to: window.screen.coordinateSpace).minY
            }
            if !view.isHidden { queue.append(contentsOf: view.subviews) }
        }
        return nil
    }

    static let maxViewsSearched = 2_000

    /// The app's key window (never pintiv's own).
    var tabBarWindow: @MainActor () -> UIWindow? = {
        let windows = PintivCapture.preferredScene()?.windows ?? []
        return windows.first { $0.isKeyWindow && !($0 is PintivOverlayWindow) && !($0 is PintivPassThroughWindow) }
            ?? windows.first { !$0.isHidden && !($0 is PintivOverlayWindow) && !($0 is PintivPassThroughWindow) }
    }

    private func show(_ tip: TourTip) -> Bool {
        var spotlight: TourSpotlight?
        var bottomLimit: CGFloat?
        let lines: (String, String?)
        switch tip {
        case .whereToFind:
            guard let found = anchorSpotlightIfVisible() else { return false }
            spotlight = found
            lines = (TourStrings.whereToFind, nil)
        case .whereToFindText:
            guard let text = config.whereToFindText else { return false }
            lines = TourRules.whereToFindTextLines(text, shakeOn: shakeOn)
            bottomLimit = tabBarTop()
        default:
            return false
        }
        let presenter = presenterProvider()
        let shown = presenter.show(tip, lines: lines, spotlight: spotlight, bottomLimit: bottomLimit,
                                   theme: PintivBranding.current(),
                                   onGotIt: { [weak self] in self?.gotIt(tip) },
                                   onAnchorTouched: { [weak self] in self?.anchorTouched(tip) },
                                   onTouchedOutside: { [weak self] in self?.touchedOutside(tip) })
        guard shown else { return false }
        self.presenter = presenter
        showingTip = tip
        markShown(tip)
        if tip == .whereToFind { followAnchor() }
        return true
    }

    /// While the anchored tip shows, its pointer follows the anchor once a second; it goes when
    /// the anchor leaves the screen, pintiv opens or the keyboard comes up.
    private func followAnchor() {
        check = schedule(1) { [weak self] in
            guard let self else { return }
            self.check = nil
            guard self.showingTip == .whereToFind else { return }
            self.afterAnchorRefresh { [weak self] in
                guard let self, self.showingTip == .whereToFind, self.check == nil else { return }
                guard !self.isPintivUIShowing(), !self.keyboardShowing, let found = self.anchorSpotlightIfVisible() else {
                    self.hideWhereToFind()
                    return
                }
                self.presenter?.retarget(found)
                self.followAnchor()
            }
        }
    }

    /// The longest wait for a wrapper's anchor to be measured again (`PintivTourAnchorRefreshing`).
    static let anchorRefreshWait: TimeInterval = 0.25

    /// Runs `body` once a wrapper's anchor is measured again: when it says it's done, or after
    /// `anchorRefreshWait`, whichever comes first, once. At once for any other anchor.
    private func afterAnchorRefresh(_ body: @escaping @MainActor () -> Void) {
        guard let refreshing = anchorView as? PintivTourAnchorRefreshing else { return body() }
        let once = TourOnce(body)
        let wait = schedule(Self.anchorRefreshWait) { once.run() }
        refreshing.pintivRefreshTourAnchor {
            wait.cancel()
            once.run()
        }
    }

    private func gotIt(_ tip: TourTip) {
        guard showingTip == tip else { return }
        hideWhereToFind()
        TourEvents.emit(.done(tip))
    }

    /// A fresh config changed what shows: it is kept (as an open keeps it), the where-to-find tip
    /// on show goes when the config turned it (or feedback) off, and otherwise takes its Branding.
    func freshConfig(animated: Bool, tourChanged: Bool = true) {
        // Kept only when its tour or off switch changed (a small save off the main thread).
        if tourChanged { rememberConfig() }
        guard showingTip != nil, let presenter else { return }
        switch readConfig() {
        case .off:
            hideWhereToFind()
        case .on(let tour, _) where !tour.whereToFind:
            hideWhereToFind()
        default:
            presenter.restyle(theme: PintivBranding.current(), animated: animated)
        }
    }

    private func hideWhereToFind() {
        guard showingTip != nil || presenter != nil else { return }
        presenter?.hide()
        presenter = nil
        showingTip = nil
        cancelCheck()
    }

    // MARK: The step tips (pin mode and the waiting pin)

    /// Whether a step tip shows now. False until the saved state is read.
    func shouldShow(_ tip: TourTip) -> Bool {
        guard let state, isAllowed(), !isRemotelyOff else { return false }
        return TourRules.showsPinModeTip(tip, state: state, config: config)
    }

    /// A tip showed: seen from now on, and counted.
    func markShown(_ tip: TourTip) {
        update { state in
            var state = state
            state.seen.insert(tip)
            return state
        }
        TourEvents.emit(.shown(tip))
    }

    /// A tip's button, or the step it asks for: counted.
    func done(_ tip: TourTip) {
        TourEvents.emit(.done(tip))
    }

    /// "Skip tips": the step tips are over.
    func skip(from tip: TourTip) {
        update { state in
            var state = state
            state.skipped = true
            return state
        }
        TourEvents.emit(.skipped(tip))
    }

    /// Back to a fresh coordinator. For tests.
    func resetForTests() {
        hideWhereToFind()
        // A check scheduled by an earlier start (hideWhereToFind cancels it only with a tip up).
        cancelCheck()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        started = false
        state = nil
        generation += 1
        pendingShowAgain = false
        pendingVisits = 0
        launchVisitPending = false
        checksThisActivation = 0
        anchorTouchedAt = nil
        configFetchStarted = false
        configFetchAllowed = true
        configFetchTimer?.cancel()
        configFetchTimer = nil
        fetchConfig = { TourCoordinator.liveConfigFetch() }
        tabBarWindow = {
            let windows = PintivCapture.preferredScene()?.windows ?? []
            return windows.first { $0.isKeyWindow && !($0 is PintivOverlayWindow) && !($0 is PintivPassThroughWindow) }
                ?? windows.first { !$0.isHidden && !($0 is PintivOverlayWindow) && !($0 is PintivPassThroughWindow) }
        }
        backgroundedAt = nil
        activeSince = nil
        anchorView = nil
        keyboardShowing = false
        store = TourUserDefaultsStore()
        presenterProvider = { TourWindowPresenter() }
        now = { Date() }
        readConfig = { TourCoordinator.liveConfigReading() }
        currentScope = {
            let settings = PintivStore.shared.snapshot
            return settings.projectKey.map { "\(settings.apiHost.hostName)|\($0)" }
        }
        isWindowActive = { $0.windowScene?.activationState == .foregroundActive }
        isAppInBackground = { UIApplication.shared.applicationState == .background }
        isPintivUIShowing = {
            let session = FeedbackSession.shared
            return session.isOpen || session.isWaitingForConfig || EntryCoordinator.shared.isActive
                || FeedbackTriggers.shared.isShowingBanner
        }
        isAppActive = { UIApplication.shared.applicationState == .active }
        schedule = { delay, action in MainQueueTimeout(delay: delay, action: action) }
        isAllowed = {
            let settings = PintivStore.shared.snapshot
            return settings.isEnabled && settings.projectKey != nil && !PintivFailSafe.isTripped
        }
    }

    // MARK: Test hooks

    /// Simulates the app's lifecycle in tests (the notifications aren't posted there).
    func simulateBackgroundForTests() { didEnterBackground() }
    func simulateForegroundForTests() {
        willEnterForeground()
        didBecomeActive()
    }
    func simulateKeyboardForTests(showing: Bool) { keyboardChanged(showing: showing) }
}

/// `Pintiv.tour`: the intro tour's two calls. Every member can be called from any thread.
public struct PintivTour: Sendable {
    init() {}

    /// The app's own Send feedback row or button: the first tip ("Spot a problem or have an
    /// idea?…") points at it, from the third visit, the first time it is at least half on screen.
    /// Held weakly; pass nil to clear it (then the project's where-to-find words can show instead).
    public func anchor(_ view: UIView?) {
        PintivFailSafe.run(.other) {
            let held = WeakAnchor(view)
            PintivFailSafe.onMain(.other) { TourCoordinator.shared.setAnchor(held.view) }
        }
    }

    /// Forgets that the pin mode tips were seen or skipped, so they show again the next time pin
    /// mode opens. Shows nothing now. The where-to-find tip isn't shown again.
    public func resetPinModeTips() {
        PintivFailSafe.run(.other) {
            PintivFailSafe.onMain(.other) { TourCoordinator.shared.showAgain() }
        }
    }

    /// Deprecated: `resetPinModeTips()`, the same call under a name that says it shows nothing
    /// now (the tips show the next time pin mode opens).
    @available(*, deprecated, renamed: "resetPinModeTips()")
    public func show() {
        resetPinModeTips()
    }

    /// Holds the view weakly until the main thread reads it.
    private final class WeakAnchor: @unchecked Sendable {
        weak var view: UIView?
        init(_ view: UIView?) { self.view = view }
    }
}

/// Runs its body once, however many times it's asked (the refresh's answer and its wait both ask).
@MainActor
private final class TourOnce {
    private var body: (@MainActor () -> Void)?
    init(_ body: @escaping @MainActor () -> Void) { self.body = body }

    func run() {
        let body = self.body
        self.body = nil
        body?()
    }
}
