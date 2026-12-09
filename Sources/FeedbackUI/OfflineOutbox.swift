import FeedbackNetwork
import Network
import SwiftUI
import UIKit

// Offline reports (iOS, Figma section 173:6161, frames O1–O4): with no connection, Send saves the report on
// the device (the network layer's outbox) and it sends itself when the connection is back.

/// Whether the device has a usable network path (`NWPathMonitor`). It runs only while something
/// needs it: the composer showing (the offline note, O1) or reports waiting (to send them when
/// the path comes back). Main thread only; the monitor itself runs on its own utility queue.
@MainActor
final class PintivReachability: ObservableObject {
    static let shared = PintivReachability()

    /// No usable path. False until the monitor says otherwise (and while it doesn't run).
    @Published private(set) var isOffline = false
    /// Called when the path becomes usable again after it wasn't.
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
                    DispatchQueue.main.async { MainActor.assumeIsolated { PintivReachability.shared.update(offline: offline) } }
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

    func update(offline: Bool) {
        let wasOffline = isOffline
        if isOffline != offline { isOffline = offline }
        if wasOffline && !offline { onBackOnline?() }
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
        #if DEBUG
        debugOverride = nil
        #endif
    }
}

/// Sends the saved reports when it's worth trying: the network path becoming usable, the app
/// coming to the foreground, `configure`, and feedback opening. Shows O2's and O4's pills.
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
    /// the network, so `configure` at launch costs no more than that. Called off the main thread.
    var hasWaiting: @Sendable () -> Bool = OutboxCoordinator.defaultHasWaiting

    nonisolated static let defaultHasWaiting: @Sendable () -> Bool = {
        guard let directory = OutboxStore.defaultDirectory(),
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        return names.contains { $0.hasSuffix(".json") }
    }
    /// Whether the app is in front (the O4 pill shows only then).
    var isAppActive: () -> Bool = { UIApplication.shared.applicationState == .active }
    /// How a pill is shown (tests record it).
    var showPill: (OutboxPill.Kind) -> Void = { OutboxPillPresenter.shared.show($0) }

    /// Background time for a started send (tests give a fake).
    var backgroundTasks: OutboxBackgroundTasks = UIKitBackgroundTasks()

    private var started = false
    private var observers: [NSObjectProtocol] = []
    private var flushing: Task<Void, Never>?
    private var flushAgain = false
    /// Reports saved in this process (so a stale "nothing waits" never stops the monitor).
    private var saves = 0
    /// The background task a flush holds, ended once (when the flush ends, or when iOS says the
    /// time is up: then the flush stops after the report it is sending).
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    /// From `configure`: on the main queue's next turn, a look at the outbox's folder off the main
    /// thread (a directory listing, nothing read), and a flush only when something waits.
    func start() {
        if !started {
            started = true
            observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                                    object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { OutboxCoordinator.shared.flushIfWaiting() }
            })
            PintivReachability.shared.onBackOnline = { OutboxCoordinator.shared.flushIfWaiting() }
        }
        flushIfWaiting()
    }

    /// Feedback opened: try the saved reports too.
    func feedbackOpened() {
        flushIfWaiting()
    }

    /// Sends what waits, if anything does (checked off the main thread).
    func flushIfWaiting() {
        guard flushing == nil else {
            flushAgain = true
            return
        }
        let hasWaiting = hasWaiting
        flushing = Task { [weak self] in
            let waiting = await Task.detached(priority: .utility) { hasWaiting() }.value
            guard let self else { return }
            if !waiting {
                self.finishFlush(sent: 0, waiting: false)
                return
            }
            let network = self.network()
            PintivReachability.shared.start("outbox")
            // A started send may finish after the app leaves the front: iOS gives it a little
            // time (no host setup, no background session). When that time is up, the task ends
            // at once (iOS would end the app otherwise) and the flush stops after this report.
            self.beginBackgroundTask(network)
            let sent = await Task.detached(priority: .utility) { await network.flushOutbox() }.value
            let still = await Task.detached(priority: .utility) { network.hasSavedReports }.value
            self.endBackgroundTask()
            self.finishFlush(sent: sent, waiting: still)
        }
    }

    private func beginBackgroundTask(_ network: PintivNetwork) {
        endBackgroundTask()
        backgroundTask = backgroundTasks.begin(name: "pintiv.outbox") {
            MainActor.assumeIsolated {
                network.cancelFlush()
                OutboxCoordinator.shared.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        backgroundTasks.end(task)
    }

    private func finishFlush(sent: Int, waiting: Bool) {
        flushing = nil
        if sent > 0 {
            revision += 1
            if isAppActive() { showPill(.sent(count: sent)) }
        }
        if flushAgain {
            // Something was saved (or asked for) while it ran: look again.
            flushAgain = false
            flushIfWaiting()
        } else if !waiting {
            PintivReachability.shared.stop("outbox")
        }
    }

    /// Send saved the report (O2): the pill. (The saved event itself watches the path.)
    func reportSaved() {
        showPill(.saved)
        savedInBackground()
    }

    /// A report was saved (the composer's, or one whose sheet closed while it was sending): the
    /// list is read again and the path watched, so it goes when the connection is back.
    func savedInBackground() {
        saves += 1
        revision += 1
        if flushing != nil { flushAgain = true }
        PintivReachability.shared.start("outbox")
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

    /// For tests.
    func resetForTests() {
        flushing?.cancel()
        flushing = nil
        flushAgain = false
        revision = 0
        backgroundTask = .invalid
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

// MARK: The pills (O2, O4)

/// The dark pill at the bottom of the screen, for 4 seconds, over the app (touches go through).
struct OutboxPill: View {
    enum Kind: Equatable {
        /// O2: "Saved. Sends when you're back online."
        case saved
        /// O4: "2 saved reports sent".
        case sent(count: Int)

        var text: String {
            switch self {
            case .saved: return PintivStrings.savedOffline
            case .sent(let count): return PintivStrings.savedReportsSent(count)
            }
        }
    }

    static let duration: TimeInterval = 4

    let kind: Kind
    let theme: PintivTheme

    var body: some View {
        HStack(spacing: 8) {
            switch kind {
            case .saved:
                Image(systemName: "icloud.slash")
                    .pinsFont(15, .medium, .subheadline)
                    .foregroundColor(Color(theme.onInverseSurface))
            case .sent:
                Image(systemName: "checkmark.circle.fill")
                    .pinsFont(18, .regular, .subheadline)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, Color(red: 0x16 / 255, green: 0xA3 / 255, blue: 0x4A / 255))
            }
            Text(kind.text)
                .pinsFont(14, .medium, .subheadline)
                .foregroundColor(Color(theme.onInverseSurface))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color(theme.inverseSurface)))
        .shadow(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.text)
        .accessibilityIdentifier(kind == .saved ? "pintiv.outbox.savedPill" : "pintiv.outbox.sentPill")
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
    /// alert + 2), so O4 shows even with a sheet up; touches still go through.
    static let level = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 3)
    /// VoiceOver reads the pill once the screen has settled (the sheet closing moves its focus).
    static let announceAfter: TimeInterval = 0.6

    func show(_ kind: OutboxPill.Kind) {
        shownForTests?.append(kind)
        announce(kind.text)
        guard shownForTests == nil, let scene = PintivCapture.preferredScene() else { return }
        let window = self.window ?? PintivPassThroughWindow(windowScene: scene)
        if window.windowScene !== scene { window.windowScene = scene }
        window.windowLevel = Self.level
        window.backgroundColor = .clear
        window.pintivExcludedFromCapture = true
        let theme = PintivStore.shared.read(\.theme)
        let host = UIHostingController(rootView: OutboxPillContainer(kind: kind, theme: theme))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(OutboxPill.duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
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

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }
}

/// The pill at the bottom, centred, 20 pt above the safe area.
private struct OutboxPillContainer: View {
    let kind: OutboxPill.Kind
    let theme: PintivTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        VStack {
            Spacer()
            if shown {
                OutboxPill(kind: kind, theme: theme)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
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

// MARK: O1: the note above Send

/// "You're offline. Send saves this and sends it when you're back online." (O1).
struct OfflineNote: View {
    let theme: PintivTheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "icloud.slash")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Color(theme.onSurfaceVariant))
                .accessibilityHidden(true)
            Text(PintivStrings.offlineNote)
                .font(.footnote)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(theme.surfaceContainer)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pintiv.composer.offline")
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
        case .flushed:
            return []
        }
    }
}
