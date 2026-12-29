import FeedbackNetwork
import Network
import SwiftUI
import UIKit

// Offline reports on iOS: with no connection, Send saves the report on
// the device (the network layer's outbox) and it sends itself when the connection is back.

/// Whether the device has a usable network path (`NWPathMonitor`). It runs only while something
/// needs it: the composer showing (the offline note) or reports waiting (to send them when
/// the path comes back). Main thread only; the monitor itself runs on its own utility queue.
@MainActor
final class PintivReachability: ObservableObject {
    static let shared = PintivReachability()

    /// No usable path. False until the monitor says otherwise (and while it doesn't run).
    @Published private(set) var isOffline = false
    /// Whether the usable path is in Low Data Mode (`NWPath.isConstrained`): saved reports
    /// aren't resent over it.
    @Published private(set) var isConstrained = false
    /// Called when the path becomes usable again after it wasn't, or leaves Low Data Mode.
    var onBackOnline: (@MainActor () -> Void)?

    /// Whether a monitor runs (or is being started) on `box`'s queue.
    private var monitoring = false
    private let box = MonitorBox()
    private var users: Set<String> = []
    #if DEBUG
    /// Debug builds (the sample's stub network): the path as the stub says, no monitor.
    private var debugOverride: Bool?
    #endif

    /// The monitor lives on its own utility queue: made, started and cancelled there, so the main
    /// thread never waits on the Network framework (not even its first use).
    private final class MonitorBox: @unchecked Sendable {
        let queue = DispatchQueue(label: "pintiv.reachability", qos: .utility)
        /// Touched on `queue` only.
        var monitor: NWPathMonitor?

        func start() {
            queue.async {
                guard self.monitor == nil else { return }
                let monitor = NWPathMonitor()
                monitor.pathUpdateHandler = { path in
                    let offline = path.status != .satisfied
                    let constrained = path.isConstrained
                    DispatchQueue.main.async {
                        PintivFailSafe.onMain(.outbox) {
                            PintivReachability.shared.update(offline: offline, constrained: constrained)
                        }
                    }
                }
                monitor.start(queue: self.queue)
                self.monitor = monitor
            }
        }

        func stop() {
            queue.async {
                self.monitor?.cancel()
                self.monitor = nil
            }
        }
    }

    /// `user` needs the path watched (`composer`, `outbox`).
    func start(_ user: String) {
        users.insert(user)
        #if DEBUG
        if debugOverride != nil { return }
        #endif
        guard !monitoring else { return }
        monitoring = true
        box.start()
    }

    /// `user` no longer needs it; the monitor stops when nobody does.
    func stop(_ user: String) {
        users.remove(user)
        guard users.isEmpty, monitoring else { return }
        monitoring = false
        box.stop()
    }

    /// For tests: who needs the path watched.
    var usersForTests: Set<String> { users }

    func update(offline: Bool, constrained: Bool = false) {
        let wasOffline = isOffline
        let wasConstrained = isConstrained
        if isOffline != offline { isOffline = offline }
        if isConstrained != constrained { isConstrained = constrained }
        // Usable again, or usable and no longer in Low Data Mode: worth a resend.
        if !offline && (wasOffline || (wasConstrained && !constrained)) { onBackOnline?() }
    }

    #if DEBUG
    /// The stub network's path: offline or not (nil: back to the real monitor).
    func overrideForDebug(offline: Bool?) {
        debugOverride = offline
        if offline != nil, monitoring {
            monitoring = false
            box.stop()
        }
        if let offline { update(offline: offline) }
    }
    #endif

    /// For tests.
    func resetForTests() {
        if monitoring { box.stop() }
        monitoring = false
        users = []
        isOffline = false
        isConstrained = false
        #if DEBUG
        debugOverride = nil
        #endif
    }
}

/// Delays work on the main queue, cancellably (tests give a fake clock).
protocol OutboxGateScheduler {
    /// Runs `work` on the main thread after `seconds`; the returned value cancels it.
    @MainActor func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> OutboxGateCancellable
}

/// A scheduled piece of work that can be cancelled before it runs.
protocol OutboxGateCancellable: AnyObject {
    @MainActor func cancel()
}

/// The main queue's timer (`asyncAfter` with a work item that can be cancelled).
struct MainQueueGateScheduler: OutboxGateScheduler {
    private final class Item: OutboxGateCancellable {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }

    @MainActor
    func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> OutboxGateCancellable {
        let item = DispatchWorkItem {
            MainActor.assumeIsolated { PintivFailSafe.onMain(.outbox) { work() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return Item(item)
    }
}

/// When saved reports are first looked for and sent: never at `configure` or at launch
/// (as Android's `OutboxLaunchGate`). Each launch, and each return to the
/// foreground, the app must stay active `activeSeconds` first; feedback opening looks at once,
/// whichever comes first. Going to the background drops the wait. The first look opens the gate
/// for the rest of the process: the network coming back, Low Data Mode ending, an `identify` and
/// `isEnabled` turned on again send only once it is open (before, the look to come covers them).
/// Main thread; no disk, no network: `look` does that, off the main thread.
@MainActor
final class OutboxLaunchGate {
    /// How long the app stays active before saved reports are looked for: after its launch work.
    static let activeSeconds: TimeInterval = 3

    private let scheduler: OutboxGateScheduler
    /// Whether the app is active now (checked when a wait ends, and when `configure` arms one).
    private let isActive: () -> Bool
    /// The look: the folder listed off the main thread, then what waits is sent. Returns false when
    /// it couldn't look (pintiv isn't configured yet): the gate stays closed and a look stays due.
    private let look: () -> Bool
    private var pending: OutboxGateCancellable?
    /// A look is due: at launch, and after each trip to the background.
    private var lookDue = true

    /// Whether a look has happened in this process (triggers other than these send only then).
    private(set) var isOpen = false
    /// Whether a wait for the app to stay active is running.
    var isWaiting: Bool { pending != nil }

    init(scheduler: OutboxGateScheduler, isActive: @escaping () -> Bool, look: @escaping () -> Bool) {
        self.scheduler = scheduler
        self.isActive = isActive
        self.look = look
    }

    /// `configure` (on the main queue's next turn): a wait starts if the app is active already (a
    /// configure made after launch) and none runs; otherwise the app becoming active starts it.
    /// Never looks.
    func armed() {
        guard lookDue, pending == nil, isActive() else { return }
        startWait()
    }

    /// The app became active: after a launch or a return from the background, the wait starts
    /// (again). Becoming active after a short interruption (Control Center, an alert) with no
    /// look due changes nothing.
    func becameActive() {
        guard lookDue else { return }
        startWait()
    }

    /// The app went to the background: the wait is dropped, and the next return waits again.
    func enteredBackground() {
        cancel()
        lookDue = true
    }

    /// Feedback is opening: the look now (a wait running ends).
    func feedbackOpened() {
        cancel()
        lookNow()
    }

    private func startWait() {
        cancel()
        pending = scheduler.schedule(after: Self.activeSeconds) { [weak self] in
            guard let self else { return }
            self.pending = nil
            // Not active now (Control Center, an alert): the next time it becomes active waits again.
            if self.isActive() { self.lookNow() }
        }
    }

    private func lookNow() {
        // Feedback opened before `configure`: no key to send with, so nothing is looked at, and
        // `configure` arms the wait as at launch.
        guard look() else { return }
        lookDue = false
        isOpen = true
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
    }

    /// For tests: open, as after a look, without looking.
    func openForTests() {
        cancel()
        lookDue = false
        isOpen = true
    }
}

/// Sends the saved reports when it's worth trying: the app active for 3 s after its launch or a
/// return to the foreground, feedback opening and, once one of those has looked (`OutboxLaunchGate`),
/// the network path becoming usable, an `identify` and `isEnabled` turned on again. Never at
/// `configure`. Shows the "saved" and "sent" pills.
/// Main thread only; the disk and the network are dealt with off it.
@MainActor
final class OutboxCoordinator: ObservableObject {
    static let shared = OutboxCoordinator()

    /// Bumped when the saved reports change (saved, sent, discarded, deleted), so My feedback
    /// reads them again.
    @Published private(set) var revision = 0

    /// The network the outbox belongs to (the stub's in the samples' debug runs).
    var network: () -> PintivNetwork = { NetworkBridge.network }
    /// Whether any report waits: a listing of the outbox's folder (nothing read), without making
    /// the network, so the gate's first look costs no more than that. Called off the main thread.
    var hasWaiting: @Sendable () -> Bool = OutboxCoordinator.defaultHasWaiting

    nonisolated static let defaultHasWaiting: @Sendable () -> Bool = {
        guard let directory = OutboxStore.defaultDirectory() else { return false }
        // A pin deleted before it landed, that landed anyway, waits for its delete on the server.
        if OutboxStore.withdrawnWaitsForDelete(outboxDirectory: directory) { return true }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        return names.contains { $0.hasSuffix(".json") }
    }
    /// Whether the app lets pintiv upload saved reports (`Pintiv.isEnabled`).
    var uploadsAllowed: () -> Bool = { PintivStore.shared.read(\.isEnabled) }
    /// Whether the app is in front (the "sent" pill shows only then).
    var isAppActive: () -> Bool = { UIApplication.shared.applicationState == .active }
    /// How a pill is shown (tests record it).
    var showPill: (OutboxPill.Kind) -> Void = { OutboxPillPresenter.shared.show($0) }

    /// Background time for a started send (tests give a fake).
    var backgroundTasks: OutboxBackgroundTasks = UIKitBackgroundTasks()

    private var started = false
    private var observers: [NSObjectProtocol] = []
    private var flushing: Task<Void, Never>?
    private var flushAgain = false
    /// One timer for the soonest saved report backing off (a server that couldn't take it):
    /// with the app in front and online, nothing else would send it when its wait is over.
    private var retryTimer: OutboxGateCancellable?
    /// When `retryTimer` fires.
    private var retryAt: Date?
    /// Bumped by each look for the soonest wait: only the newest one's answer sets the timer.
    private var retryLookups = 0
    /// The retry timer's clock (tests give a fake).
    var retryScheduler: OutboxGateScheduler = MainQueueGateScheduler()
    /// Reports saved in this process (so a stale "nothing waits" never stops the monitor).
    private var saves = 0
    /// The background task a flush holds, ended once (when the flush ends, or when iOS says the
    /// time is up: then the flush stops after the report it is sending).
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// Whether the app is active (the launch gate's wait counts only while it is).
    var isAppActiveForGate: () -> Bool = { UIApplication.shared.applicationState == .active }
    /// The launch gate's timer (tests give a fake clock).
    var gateScheduler: OutboxGateScheduler = MainQueueGateScheduler()

    /// When the saved reports are first looked for (never at `configure`).
    private(set) lazy var gate = makeGate()

    private func makeGate() -> OutboxLaunchGate {
        OutboxLaunchGate(scheduler: gateScheduler, isActive: { [weak self] in self?.isAppActiveForGate() ?? false },
                         look: { [weak self] in self?.look() ?? false })
    }

    /// How many times the outbox's folder was listed to send what waits, in this process (none
    /// before the app has been active 3 s or feedback opened).
    private(set) var folderLooks = 0

    /// From `configure`, on the main queue's next turn: only the app's active and background
    /// notifications are observed and, with the app already active, the launch gate's wait starts
    /// (a timer). Nothing looks at the outbox's folder or sends here.
    func start() {
        installTriggers()
        // The question after a release follows the app's sessions (notifications only).
        PintivFailSafe.onMain(.other) { FixAskCoordinator.shared.start() }
        gate.armed()
        PintivUILog.debug("outbox: saved reports are looked for after \(Int(OutboxLaunchGate.activeSeconds)) s active, or when feedback opens")
    }

    /// The observers and the network-back trigger, once. Cheap: no disk, no network.
    private func installTriggers() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                            object: nil, queue: .main) { _ in
            PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.gate.becameActive() }
            PintivFailSafe.onMain(.other) { FixAskCoordinator.shared.becameActive() }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { _ in
            PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.gate.enteredBackground() }
            PintivFailSafe.onMain(.other) { FixAskCoordinator.shared.enteredBackground() }
        })
        // Gated in `flushIfWaiting`: before the first look, the network back sends nothing.
        PintivReachability.shared.onBackOnline = {
            OutboxCoordinator.shared.flushIfWaiting()
            // The answers to the question after a release waiting on the device go too.
            if OutboxCoordinator.shared.gate.isOpen { FixAskCoordinator.shared.flushAnswers() }
        }
    }

    /// Feedback opened: the gate opens, and the saved reports get a try now (once configured).
    func feedbackOpened() {
        // The question after a release never stays under (or over) feedback.
        FixAskCoordinator.shared.feedbackOpening()
        gate.feedbackOpened()
    }

    /// Whether `configure` has given pintiv a project key (saved reports can't send before).
    var isConfigured: () -> Bool = { PintivStore.shared.read(\.projectKey) != nil }

    /// The gate's look: the network-back trigger set (once), then what waits is sent. False, with
    /// nothing done, before `configure`.
    private func look() -> Bool {
        guard isConfigured() else {
            PintivUILog.debug("outbox: not looked for before configure")
            return false
        }
        installTriggers()
        PintivUILog.debug("outbox: looking for saved reports")
        flush()
        // A comment kept 24 hours ("Continue your comment?") goes from the disk once it is older,
        // even if feedback never opens again. Off the main thread, with the same look.
        let network = self.network()
        Task.detached(priority: .utility) { network.pruneExpiredDraft() }
        BuildReviewRecorder.launchCheck() // App Review images past 7 days (all in an App Store build).
        // "Where people get stuck" starts (or sends its finished days) with the same look.
        PintivFailSafe.onMain(.other) { StuckSignalsCoordinator.shared.gateLooked() }
        // The question after a release: its saved answers go, and a due ask is looked for.
        PintivFailSafe.onMain(.other) { FixAskCoordinator.shared.gateLooked() }
        return true
    }

    /// Sends what waits, if anything does (checked off the main thread), once the launch gate is
    /// open; before, the gate's look covers it. Nothing while the app has pintiv turned off
    /// (`isEnabled = false`): turning it on again calls this.
    func flushIfWaiting() {
        guard gate.isOpen else {
            PintivUILog.debug("outbox: not before the launch wait (3 s active or feedback opening)")
            return
        }
        flush()
    }

    /// `fromTimer`: the retry timer's flush, which holds back the reports still waiting after no
    /// answer (any other trigger is an outside event, and tries them).
    private func flush(fromTimer: Bool = false) {
        guard uploadsAllowed() else { return }
        guard flushing == nil else {
            flushAgain = true
            return
        }
        let hasWaiting = hasWaiting
        folderLooks += 1
        flushing = Task { [weak self] in
            let waiting = await Task.detached(priority: .utility) { hasWaiting() }.value
            guard let self else { return }
            if !waiting {
                self.finishFlush(sent: 0, shown: 0, waiting: false)
                return
            }
            let network = self.network()
            PintivReachability.shared.start("outbox")
            // A started send may finish after the app leaves the front: iOS gives it a little
            // time (no host setup, no background session). When that time is up, the task ends
            // at once (iOS would end the app otherwise) and the flush stops after this report.
            self.beginBackgroundTask(network)
            let quietBefore = network.quietReportsSent
            let sent = await Task.detached(priority: .utility) { await network.flushOutbox(liftingNetworkWaits: !fromTimer) }.value
            let quiet = network.quietReportsSent - quietBefore
            let still = await Task.detached(priority: .utility) { network.hasSavedReports }.value
            self.endBackgroundTask()
            self.finishFlush(sent: sent, shown: max(0, sent - quiet), waiting: still)
        }
    }

    private func beginBackgroundTask(_ network: PintivNetwork) {
        endBackgroundTask()
        backgroundTask = backgroundTasks.begin(name: "pintiv.outbox") {
            // Two steps, each guarded: the task ends even when the cancel fails.
            PintivFailSafe.onMain(.outbox) { network.cancelFlush() }
            PintivFailSafe.onMain(.outbox) { OutboxCoordinator.shared.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        backgroundTasks.end(task)
    }

    /// `shown`: of those, the ones the person was told were saved (the quiet ones, told "Sent" at
    /// Send, went out of sight: no pill for them).
    private func finishFlush(sent: Int, shown: Int, waiting: Bool) {
        flushing = nil
        if waiting { scheduleRetry() }
        if sent > 0 {
            revision += 1
            // Not while the app holds pintiv's own prompts (`Pintiv.holdsPrompts`): no pill then.
            if shown > 0, isAppActive(), !PintivStore.shared.read(\.holdsPrompts) { showPill(.sent(count: shown)) }
        }
        if flushAgain {
            // Something was saved (or asked for) while it ran: look again.
            flushAgain = false
            flushIfWaiting()
        } else if !waiting {
            PintivReachability.shared.stop("outbox")
        }
    }

    /// A flush when the soonest saved report's backoff is over (read off the main thread; always
    /// a moment still to come, at most the longest backoff away), if the app is in front then.
    /// One timer at a time, moved earlier when a sooner wait appears; none when nothing a timer
    /// could send waits (another person's reports, another project's, pintiv off: only an
    /// outside event changes those).
    func scheduleRetry() {
        let network = network()
        retryLookups += 1
        let lookup = retryLookups
        Task { [weak self] in
            let next = await Task.detached(priority: .utility) { network.nextRetryDate() }.value
            // A newer look's answer wins.
            guard let self, lookup == self.retryLookups else { return }
            self.setRetryTimer(at: next, now: network.clock.now())
        }
    }

    private func setRetryTimer(at next: Date?, now: Date) {
        guard let next, next > now else {
            // Nothing a timer can send: no timer.
            retryTimer?.cancel()
            retryTimer = nil
            retryAt = nil
            return
        }
        // One as soon (or sooner) already runs.
        if retryTimer != nil, let at = retryAt, at <= next { return }
        retryTimer?.cancel()
        retryAt = next
        let wait = min(next.timeIntervalSince(now), PintivNetwork.maxBackoff) + 1
        retryTimer = retryScheduler.schedule(after: wait) { [weak self] in
            guard let self else { return }
            self.retryTimer = nil
            self.retryAt = nil
            guard self.isAppActive(), self.gate.isOpen else { return }
            self.flush(fromTimer: true)
        }
    }

    /// When the retry timer fires (nil: none runs).
    var retryAtForTests: Date? { retryTimer == nil ? nil : retryAt }

    /// A report was saved (the composer's, or one whose sheet closed while it was sending): the
    /// list is read again and the path watched, so it goes when the connection is back, and the
    /// retry timer is set (or moved earlier) for its wait.
    func savedInBackground() {
        saves += 1
        revision += 1
        if flushing != nil { flushAgain = true }
        PintivReachability.shared.start("outbox")
        scheduleRetry()
    }

    /// The saved reports changed under My feedback (sent, discarded, deleted): the list is read
    /// again, and the path no longer watched once nothing waits.
    func changed() {
        revision += 1
        guard flushing == nil else { return }
        let hasWaiting = hasWaiting
        let savesBefore = saves
        Task { [weak self] in
            let waiting = await Task.detached(priority: .utility) { hasWaiting() }.value
            // Not if a report was saved meanwhile (its own start must hold).
            guard let self, self.flushing == nil, self.saves == savesBefore, !waiting else { return }
            PintivReachability.shared.stop("outbox")
        }
    }

    /// For tests: whether a flush is running.
    var isFlushingForTests: Bool { flushing != nil }

    /// For tests.
    func resetForTests() {
        retryTimer?.cancel()
        retryTimer = nil
        retryAt = nil
        retryLookups += 1
        retryScheduler = MainQueueGateScheduler()
        flushing?.cancel()
        flushing = nil
        flushAgain = false
        revision = 0
        backgroundTask = .invalid
        folderLooks = 0
        // Back to a fresh launch: no observers, the gate closed, no wait running.
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        started = false
        gate.enteredBackground()
        gate = makeGate()
    }

    /// For tests: the gate opened (as after the app's first 3 s active), without a look.
    func openGateForTests() {
        gate.openForTests()
    }
}

/// Background time from iOS (`beginBackgroundTask`), so tests can stand in for it.
protocol OutboxBackgroundTasks {
    @MainActor func begin(name: String, expiration: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    @MainActor func end(_ task: UIBackgroundTaskIdentifier)
}

struct UIKitBackgroundTasks: OutboxBackgroundTasks {
    @MainActor
    func begin(name: String, expiration: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expiration)
    }

    @MainActor
    func end(_ task: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(task)
    }
}

// MARK: The pills

/// The dark pill at the bottom of the screen, for 4 seconds, over the app (touches go through).
struct OutboxPill: View {
    enum Kind: Equatable {
        /// Saved: "Saved on your device. We'll send it when you're back online."
        case saved
        /// An answer to the question after a release saved while online (the server couldn't take it
        /// now): "Saved. Sends in a little while." A report never shows it: one sent while online
        /// is retried out of sight.
        case savedRetryLater
        /// Sent: "2 saved reports sent".
        case sent(count: Int)
        /// "Yes, it works" (the thanks toast): "Thanks! The team will see that it works.", 3 seconds.
        case fixConfirmed
        /// A comment refused once feedback had closed: "Couldn't send. It's kept for the next time
        /// you open feedback." (`kept`), else "Couldn't send your earlier comment."
        case notSent(kept: Bool)
        /// A reply, an edit or a delete that failed after its thread closed, with feedback closed
        /// (`ThreadUnsent`): its line ("Your reply wasn't sent. …"), in the same pill.
        case threadNotSent(String)

        var text: String {
            switch self {
            case .notSent(let kept): return kept ? DockStrings.notSent : DockStrings.notSentGone
            case .threadNotSent(let text): return text
            case .saved: return PintivStrings.savedOffline
            case .savedRetryLater: return PintivStrings.savedRetryLater
            case .sent(let count): return PintivStrings.savedReportsSent(count)
            case .fixConfirmed: return FixAskStrings.thanks
            }
        }

        var isNotSent: Bool {
            switch self {
            case .notSent, .threadNotSent: return true
            default: return false
            }
        }

        /// How long it stays.
        var duration: TimeInterval { self == .fixConfirmed ? FixAskCoordinator.toastDuration : OutboxPill.duration }
    }

    static let duration: TimeInterval = 4

    let kind: Kind
    let theme: PintivTheme

    var body: some View {
        HStack(spacing: kind == .fixConfirmed ? 10 : 8) {
            switch kind {
            case .saved:
                Image(systemName: "icloud.slash")
                    .pinsFont(15, .medium, .subheadline)
                    .foregroundColor(Color(theme.onInverseSurface))
            case .savedRetryLater:
                Image(systemName: "clock.arrow.circlepath")
                    .pinsFont(15, .medium, .subheadline)
                    .foregroundColor(Color(theme.onInverseSurface))
            case .sent:
                Image(systemName: "checkmark.circle.fill")
                    .pinsFont(18, .regular, .subheadline)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, Color(red: 0x16 / 255, green: 0xA3 / 255, blue: 0x4A / 255))
            case .fixConfirmed:
                // pintiv's mark as the frame draws it: a 22 pt disc in the accent, an 8 pt white dot.
                Circle().fill(Color(theme.primary)).frame(width: 22, height: 22)
                    .overlay(Circle().fill(Color.white).frame(width: 8, height: 8))
            case .notSent, .threadNotSent:
                Image(systemName: "exclamationmark.circle")
                    .pinsFont(15, .medium, .subheadline)
                    .foregroundColor(Color(theme.onInverseSurface))
            }
            Text(kind.text)
                .pinsFont(14, .medium, .subheadline)
                .foregroundColor(Color(kind == .fixConfirmed ? FixAskInk.toastText(theme) : theme.onInverseSurface))
                .fixedSize(horizontal: false, vertical: true)
        }
        // The thanks toast as its approved frame: 16 pt corners, 14 pt in on the left, 16 on the right, 12 above and below.
        .padding(.leading, 14)
        .padding(.trailing, kind == .fixConfirmed ? 16 : 14)
        .padding(.vertical, kind == .fixConfirmed ? 12 : 10)
        .background(RoundedRectangle(cornerRadius: kind == .fixConfirmed ? 16 : 100, style: .continuous)
            .fill(Color(kind == .fixConfirmed ? FixAskInk.toastFill(theme) : theme.inverseSurface)))
        .shadow(color: kind == .fixConfirmed ? Color(red: 0x04 / 255, green: 0x08 / 255, blue: 0x38 / 255).opacity(0.16)
                    : Color.black.opacity(0.18), radius: 12, x: 0, y: kind == .fixConfirmed ? 8 : 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.text)
        .accessibilityIdentifier(kind == .saved ? "pintiv.outbox.savedPill"
                                 : kind == .savedRetryLater ? "pintiv.outbox.savedLaterPill"
                                 : kind == .fixConfirmed ? "pintiv.fixAsk.toast"
                                 : kind.isNotSent ? "pintiv.outbox.notSentPill" : "pintiv.outbox.sentPill")
    }
}

/// Shows the pill in a window of its own above the app (excluded from pintiv's captures), then
/// hides it after 4 seconds. VoiceOver announces it.
@MainActor
final class OutboxPillPresenter {
    static let shared = OutboxPillPresenter()

    private var window: PintivPassThroughWindow?
    private var hideTask: Task<Void, Never>?
    /// For tests: the pills shown, in order.
    var shownForTests: [OutboxPill.Kind]?

    /// Above pintiv's own windows (the overlay is alert + 1, "Go to the screen" arriving
    /// alert + 2), so the "sent" pill shows even with a sheet up; touches still go through.
    static let level = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 3)
    /// VoiceOver reads the pill once the screen has settled (the sheet closing moves its focus).
    static let announceAfter: TimeInterval = 0.6

    func show(_ kind: OutboxPill.Kind) {
        // pintiv caught an error of its own in this launch: none of its UI shows again (saved
        // reports still send, silently).
        guard !PintivFailSafe.isTripped else {
            PintivUILog.debug("outbox pill not shown: pintiv is off until the next launch")
            return
        }
        shownForTests?.append(kind)
        announce(kind.text)
        guard shownForTests == nil, let scene = PintivCapture.preferredScene() else { return }
        let (window, shown) = pillWindow(in: scene)
        let theme = PintivBranding.current()
        // Above pintiv's own bar at the bottom (the Undo toast) when it shows:
        // the two never overlap.
        let chromeTop = OutboxPillLayout.chromeTop(in: scene.windows)
        var bottom = OutboxPillLayout.bottomPadding(windowHeight: shown.bounds.height,
                                                    safeBottom: shown.safeAreaInsets.bottom, chromeTop: chromeTop)
        // The thanks toast sits 18 pt above the floating button when it's at the bottom (its frame).
        if kind == .fixConfirmed, let button = OutboxPillLayout.floatingButtonTop(in: scene) {
            bottom = max(bottom, shown.bounds.height - shown.safeAreaInsets.bottom - button + OutboxPillLayout.toastGap)
        }
        let host = UIHostingController(rootView: OutboxPillContainer(kind: kind, theme: theme, bottomPadding: bottom))
        host.view.backgroundColor = .clear
        // Where the pill shows (screen coordinates), for pintiv's "↓ n below" marker to keep clear of.
        let width = max(0, shown.bounds.width - 48)
        let fit = UIHostingController(rootView: OutboxPill(kind: kind, theme: theme))
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        let size = CGSize(width: min(width, ceil(fit.width)), height: ceil(fit.height))
        pillFrame = shown.convert(CGRect(x: (shown.bounds.midX - size.width / 2).rounded(),
                                         y: shown.bounds.height - shown.safeAreaInsets.bottom - bottom - size.height,
                                         width: size.width, height: size.height), to: nil)
        relayoutOverlays(in: scene)
        window.rootViewController = host
        showsNotSent = false
        window.applyPintivAppearance(theme)
        window.isHidden = false
        self.window = window
        hide(after: kind.duration)
    }

    /// The notice that replies weren't sent after their threads closed, with Open when `onOpen` is
    /// given: in the pill's window, 12 pt above the floating button when it sits at the bottom (else
    /// where the pill goes), for `NotSentNotice.duration`.
    @_optimize(size) func showNotSent(_ text: String, many: Bool, onOpen: (() -> Void)?) {
        guard !PintivFailSafe.isTripped else { return }
        shownForTests?.append(.threadNotSent(text))
        notSentOpenForTests = onOpen
        announce(text)
        guard shownForTests == nil, let scene = PintivCapture.preferredScene() else { return }
        let (window, shown) = pillWindow(in: scene)
        let theme = PintivBranding.current()
        let chromeTop = OutboxPillLayout.chromeTop(in: scene.windows)
        var bottom = shown.safeAreaInsets.bottom + OutboxPillLayout.bottomPadding(
            windowHeight: shown.bounds.height, safeBottom: shown.safeAreaInsets.bottom, chromeTop: chromeTop)
        if let button = OutboxPillLayout.floatingButtonTop(in: scene) {
            bottom = max(bottom, shown.bounds.height - button + OutboxPillLayout.gap)
        }
        let notice = NotSentNotice(text: text, theme: theme, opens: onOpen != nil, many: many)
        notSentNotice = notice
        notice.onOpen = { PintivFailSafe.run(.outbox) { onOpen?() } }
        let controller = NotSentNoticeController(notice: notice, bottomInset: bottom)
        window.rootViewController = controller
        showsNotSent = true
        window.applyPintivAppearance(theme)
        window.isHidden = false
        self.window = window
        controller.view.layoutIfNeeded()
        pillFrame = controller.view.convert(notice.frame, to: nil)
        relayoutOverlays(in: scene)
        hide(after: UIAccessibility.isVoiceOverRunning ? NotSentNotice.voiceOverDuration : NotSentNotice.duration)
    }

    /// The pills' window in `scene` (kept from the last pill, or made), at its level, clear and never in
    /// a capture; and the window to measure the screen in: the overlay when it shows (it knows the
    /// height and the safe area, this one may not be shown yet), else a window on screen.
    private func pillWindow(in scene: UIWindowScene) -> (PintivPassThroughWindow, UIWindow) {
        let window = self.window ?? PintivPassThroughWindow(windowScene: scene)
        if window.windowScene !== scene { window.windowScene = scene }
        window.pintivPart = .outbox
        window.windowLevel = Self.level
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        let shown = scene.windows.first { $0 is PintivOverlayWindow && !$0.isHidden }
            ?? scene.windows.first { !$0.isHidden && $0 !== window } ?? window
        return (window, shown)
    }

    /// The pill on show goes after `seconds` (one timer: a newer pill's replaces it).
    private func hide(after seconds: TimeInterval) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// For tests: the last not-sent notice's Open (nil: none).
    var notSentOpenForTests: (() -> Void)?
    /// The notice that replies weren't sent is the one on show.
    private(set) var showsNotSent = false
    private weak var notSentNotice: NotSentNotice?

    /// The not-sent notice on show offers Open.
    var notSentOffersOpen: Bool { showsNotSent ? notSentNotice.map { !$0.openButton.isHidden } ?? false : notSentOpenForTests != nil }

    /// Open can't lead anywhere now: the notice stays, without Open (VoiceOver hears the words again).
    @_optimize(size) func dropNotSentOpen() {
        notSentOpenForTests = nil
        guard showsNotSent, let notice = notSentNotice, !notice.openButton.isHidden else { return }
        notice.onOpen = nil
        notice.openButton.isHidden = true
        notice.superview?.setNeedsLayout()
        if let text = notice.label.text { PintivAccessibility.announce(text) }
    }

    /// Takes the not-sent notice down, if it's the one on show (a reset: never the next person's).
    @_optimize(size) func hideNotSent() {
        notSentOpenForTests = nil
        guard showsNotSent else { return }
        hide()
    }

    private func announce(_ text: String) {
        guard shownForTests == nil else {
            PintivAccessibility.announce(text)
            return
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(Self.announceAfter * 1_000_000_000))
            PintivAccessibility.announce(text)
        }
    }

    /// pintiv's bar at the bottom changed under the pill (an Undo toast appeared): the pill goes
    /// rather than overlap it.
    func chromeChanged() {
        guard window != nil else { return }
        hide()
    }

    func hide() {
        showsNotSent = false
        hideTask?.cancel()
        hideTask = nil
        let scene = window?.windowScene
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        if pillFrame != nil {
            pillFrame = nil
            if let scene { relayoutOverlays(in: scene) }
        }
    }

    /// The pill's frame while it shows (screen coordinates), else nil.
    private(set) var pillFrame: CGRect?

    /// pintiv's overlay lays out again (its "↓ n below" marker keeps clear of the pill).
    private func relayoutOverlays(in scene: UIWindowScene) {
        for window in scene.windows where window is PintivOverlayWindow && !window.isHidden {
            window.rootViewController?.view.setNeedsLayout()
        }
    }
}

/// Where the pill goes: 20 pt above the safe area, or 12 pt above pintiv's own bar at the
/// bottom (the Undo toast) while one shows, so they never overlap.
enum OutboxPillLayout {
    static let margin: CGFloat = 20
    static let gap: CGFloat = 12
    /// The thanks toast's gap above the floating button.
    static let toastGap: CGFloat = 18
    /// The accessibility identifiers of pintiv's bars at the bottom.
    static let chromeIdentifiers: Set<String> = ["pintiv.toast", "pintiv.stepper.bar", "pintiv.wholeScreen.pill"]

    /// The pill's distance above the safe area's bottom, given the top (window coordinates) of
    /// pintiv's bar at the bottom, when one shows.
    static func bottomPadding(windowHeight: CGFloat, safeBottom: CGFloat, chromeTop: CGFloat?) -> CGFloat {
        guard let chromeTop, chromeTop.isFinite, chromeTop > 0, chromeTop < windowHeight else { return margin }
        return max(margin, windowHeight - safeBottom - chromeTop + gap)
    }

    /// The top (screen coordinates) of pintiv's floating button when it shows in the lower half of
    /// the screen; nil otherwise.
    @MainActor
    @_optimize(size) static func floatingButtonTop(in scene: UIWindowScene) -> CGFloat? {
        guard let window = FloatingButtonController.shared.window, !window.isHidden, window.windowScene === scene,
              let button = (window.rootViewController as? FloatingButtonViewController)?.button, !button.isHidden
        else { return nil }
        let frame = button.convert(button.bounds, to: nil)
        guard frame.height > 0, frame.midY > window.bounds.midY else { return nil }
        return frame.minY
    }

    /// The highest top edge (screen coordinates) of a visible Undo toast in pintiv's
    /// overlay windows; nil when none shows. Main thread; a walk of the overlay's few views.
    @MainActor
    static func chromeTop(in windows: [UIWindow]) -> CGFloat? {
        var top: CGFloat?
        let sendToast = SendToastWindow.shared.visibleWindow
        for window in windows where (window is PintivOverlayWindow || window === sendToast) && !window.isHidden {
            visit(window) { view in
                guard let id = view.accessibilityIdentifier, chromeIdentifiers.contains(id),
                      !view.bounds.isEmpty, isShowing(view, in: window) else { return }
                let frame = view.convert(view.bounds, to: nil)
                top = min(top ?? frame.minY, frame.minY)
            }
        }
        return top
    }

    private static func isShowing(_ view: UIView, in window: UIWindow) -> Bool {
        var current: UIView? = view
        while let node = current, node !== window {
            if node.isHidden || node.alpha < 0.01 { return false }
            current = node.superview
        }
        return current === window
    }

    private static func visit(_ view: UIView, depth: Int = 0, _ body: (UIView) -> Void) {
        guard depth < 64 else { return }
        body(view)
        for child in view.subviews { visit(child, depth: depth + 1, body) }
    }
}

/// The pill at the bottom, centred, `bottomPadding` above the safe area.
private struct OutboxPillContainer: View {
    let kind: OutboxPill.Kind
    let theme: PintivTheme
    var bottomPadding: CGFloat = OutboxPillLayout.margin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        VStack {
            Spacer()
            if shown {
                OutboxPill(kind: kind, theme: theme)
                    .padding(.horizontal, 24)
                    .padding(.bottom, bottomPadding)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Touches go through to the app (and pintiv's sheet), the pill's own included.
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { shown = true }
        }
    }
}

/// The outbox's events as the app's `PintivEvent`s (counts and reasons only), on the main thread.
enum OutboxEvents {
    static let sink: @Sendable (OutboxEvent) -> Void = { event in
        PintivMain.run {
            for (mapped, properties) in OutboxEvents.mapped(event) {
                PintivStore.shared.emit(mapped, properties: properties)
            }
            switch event {
            case .saved: OutboxCoordinator.shared.savedInBackground()
            case .flushed: break
            case .sent, .discarded, .expired: OutboxCoordinator.shared.changed()
            case .wholeScreenSent: break
            }
        }
    }

    static func mapped(_ event: OutboxEvent) -> [(PintivEvent, PintivEventProperties)] {
        switch event {
        case .saved:
            return [(.reportSavedOffline, .none)]
        case .sent(let waited):
            return [(.savedReportSent, PintivEventProperties(waitSeconds: waited))]
        case .discarded:
            return [(.savedReportDiscarded, .none)]
        case .expired(let reason, let count):
            // One per report, as the other three events are.
            return Array(repeating: (.savedReportExpired, PintivEventProperties(reason: reason.rawValue)),
                         count: max(0, min(count, OutboxStore.maxItems * 10)))
        case .wholeScreenSent:
            // A comment on the whole screen, saved on the device and now taken by the server.
            return [(.wholeScreenSent, .none)]
        case .flushed:
            return []
        }
    }
}
