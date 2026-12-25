import FeedbackNetwork
import UIKit

/// Where the feedback flow was, for `step` on `cancelled`, `feedbackDiscardAsked` and
/// `feedbackDiscarded` (the spec's `SDK_STEPS`; iOS has no `chooser` step: the chooser comes before
/// feedback opens).
enum UsageStep: String, Equatable, Sendable {
    case pin
    case comment
    case draw
    case sending
}

/// What the open feedback is at, for every event sent while it's open.
struct UsageFlowState: Equatable {
    var step: UsageStep
    /// The screens this feedback covers: 1 with a screenshot, 0 text only.
    var screens: Int
}

/// Anonymous counts of the feedback flow, sent to pintiv: every `PintivEvent` the app gets
/// is also queued, with only the properties the API's `SdkAnalyticsEvent` lists for it
/// (`UsageEventSpec`), plus `msSinceOpen`, `entry` and `screenCountBucket` while feedback is open
/// and `step` on a close or discard. Never text, screen names, user IDs, the identity token or
/// the context. `UsageUploader` batches and sends them.
///
/// Off with `configure(..., usageAnalytics: false)` and while `isEnabled` is false: nothing is
/// queued, and what waits is dropped. `reset()` drops what waits.
@MainActor
final class UsageAnalytics {
    static let shared = UsageAnalytics()

    /// The open feedback: its entry and when `opened` fired (`now()`'s clock). Nil when closed.
    private(set) var flow: (entry: String, openedAt: CFTimeInterval)?
    /// Bumped by each `opened`: a close ends only the flow it belonged to (an open started from the
    /// app's `cancelled` handler keeps its own).
    private(set) var flowToken = 0
    /// Until then, the events a `reset()` sets off about the user before it (their saved reports
    /// deleted, a sign-in it cut short) aren't queued: they'd go with the next user's install ID.
    private var resetTailUntil: CFTimeInterval = -.infinity
    /// How long after `reset()` its own events are dropped.
    static let resetTail: CFTimeInterval = 5
    /// The flow's step and screens, read when an event comes while it is open.
    var flowState: @MainActor () -> UsageFlowState? = { FeedbackSession.shared.usageState }
    /// A monotonic clock, in seconds (tests move it by hand).
    var now: @MainActor () -> CFTimeInterval = { CACurrentMediaTime() }
    /// The device's time, for `sentAt`.
    var date: @MainActor () -> Date = { Date() }
    /// Whether the app went to the background is observed from the first queued event on.
    private var backgroundObserver: NSObjectProtocol?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var backgroundFlush: Task<Void, Never>?

    /// The uploader, made on the first event (none in unit tests unless a test sets one).
    nonisolated static var uploader: UsageUploader? { box.uploader() }
    nonisolated static let box = UploaderBox()

    // MARK: Events

    /// Queues `event` for pintiv (main thread, from `PintivStore.emit`). Cheap: a few lookups and a
    /// short lock; the JSON and the network run later, off the main thread.
    func record(_ event: PintivEvent, _ properties: PintivEventProperties) {
        record(event, properties, usage: [:])
    }

    /// With properties for the usage counts only (`PintivStore.emit(_:usage:)`).
    func record(_ event: PintivEvent, _ properties: PintivEventProperties, usage: [String: UsageValue]) {
        let settings = PintivStore.shared.snapshot
        guard settings.usageAnalytics, settings.isEnabled else { return }
        let time = now()
        if Self.isResetTail(event, properties), time < resetTailUntil { return }
        if event == .opened {
            flow = (entry: Self.entry(properties.entry), openedAt: time)
            flowToken &+= 1
        }
        guard let uploader = Self.box.uploader(make: true) else { return }
        // While feedback is open its events wait for the close (one flow, one batch).
        if event == .opened { uploader.setHolding(true) }
        startObservingBackground()
        let state = flow == nil ? nil : flowState()
        guard let event = Self.usageEvent(event, properties, flow: flow, state: state, now: time, date: date(), usage: usage)
        else { return }
        uploader.record(event)
    }

    /// Feedback closed (`FeedbackSession.close`, after its `cancelled`): the flow that was open
    /// when the close began (`token`) ends, and what waits is sent now.
    func feedbackClosed(token: Int) {
        if token == flowToken {
            flow = nil
            Self.uploader?.setHolding(false)
        }
        Self.uploader?.flushSoon()
    }

    /// The events `reset()` itself sets off about the user before it.
    nonisolated static func isResetTail(_ event: PintivEvent, _ properties: PintivEventProperties) -> Bool {
        switch event {
        case .savedReportExpired: return properties.reason == OutboxExpiry.signOut.rawValue
        case .signInFailed: return true
        default: return false
        }
    }

    /// `configure`'s `usageAnalytics` or `isEnabled` changed.
    nonisolated static func settingsChanged() {
        let settings = PintivStore.shared.snapshot
        uploader?.setEnabled(settings.usageAnalytics && settings.isEnabled)
    }

    /// `Pintiv.reset()`: what waits is dropped, before the install ID changes (a send running then
    /// doesn't send it with the next user's ID, nor retry).
    nonisolated static func reset() {
        uploader?.reset()
        PintivMain.run { UsageAnalytics.shared.resetTailUntil = UsageAnalytics.shared.now() + resetTail }
    }

    /// Another project key or API host: what waits belongs to the old one, and goes.
    nonisolated static func projectChanged() {
        uploader?.reset()
    }

    /// For tests: no flow, no uploader (or the one given), no observer.
    func resetForTests(uploader: UsageUploader? = nil) {
        flow = nil
        resetTailUntil = -.infinity
        flowState = { FeedbackSession.shared.usageState }
        now = { CACurrentMediaTime() }
        date = { Date() }
        Self.box.set(uploader)
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        backgroundObserver = nil
        backgroundFlush?.cancel()
        backgroundFlush = nil
        endBackgroundTask()
    }

    // MARK: The event as sent

    /// The spec's `entry` for the SDK's (`FeedbackEntry`'s raw value): `Pintiv.open()`,
    /// `feedback()` without a name and the floating button are `button`; a named button
    /// `placement` (never its name); the screenshot prompt, and anything unknown, `other`.
    nonisolated static func entry(_ sdkEntry: String?) -> String {
        switch sdkEntry.flatMap(FeedbackEntry.init(rawValue:)) {
        case .open: return "button"
        case .placement: return "placement"
        case .pointOut: return "point_out"
        case .pinHere: return "pin_here"
        case .shake: return "shake"
        case .screenshotPrompt, nil: return "other"
        }
    }

    nonisolated static func bucket(screens: Int) -> String {
        switch screens {
        case ...0: return "0"
        case 1: return "1"
        case 2...3: return "2-3"
        case 4...10: return "4-10"
        default: return "11+"
        }
    }

    /// `event` as `POST /v1/sdk/events` takes it, or nil when it can't be sent (not in the API's
    /// list, or a required property missing).
    nonisolated static func usageEvent(_ event: PintivEvent, _ properties: PintivEventProperties,
                                       flow: (entry: String, openedAt: CFTimeInterval)?, state: UsageFlowState?,
                                       now: CFTimeInterval, date: Date, usage: [String: UsageValue] = [:]) -> UsageEvent? {
        // The usage counts' own properties first (the spec's table still keeps only its own).
        var candidates: [String: UsageValue] = usage
        func put(_ name: String, _ value: Int?) { if let value { candidates[name] = .int(value) } }
        func put(_ name: String, _ value: String?) { if let value { candidates[name] = .string(value) } }
        put("count", properties.count)
        put("anchored", properties.anchored)
        put("byScroll", properties.byScroll)
        put("byScreen", properties.byScreen)
        put("offscreen", properties.offscreen)
        put("scope", properties.scope)
        put("tool", properties.tool)
        put("sent", properties.sent)
        put("side", properties.side)
        put("tip", properties.tip)
        put("waitSeconds", properties.waitSeconds)
        put("reason", properties.reason)
        put("charsBucket", properties.charsBucket)
        put("screenshot", properties.screenshot)
        put("imagesCount", properties.imagesCount)
        put("emoji", properties.emoji)
        put("from", properties.from)
        put("source", properties.source)
        put("via", properties.via)
        put("sample", properties.sample)
        put("size", properties.size)
        put("answer", properties.answer)
        put("axis", properties.axis)
        if let haptics = properties.haptics { candidates["haptics"] = .bool(haptics) }
        if let drew = properties.drew { candidates["drew"] = .bool(drew) }
        if let updates = properties.updates { candidates["updates"] = .bool(updates) }
        if let on = properties.on { candidates["on"] = .bool(on) }
        // The reaction's target goes as the spec's `on` (never set with `updatesToggled`'s Bool).
        put("on", properties.target)
        // `pinsFiltersApplied`: which filters differ, each as true or false (never a value).
        if let filters = properties.filters {
            for name in UsageEventSpec.filterNames { candidates[name] = .bool(filters.contains(name)) }
        }
        // `entry` as the spec spells it: the open feedback's, else the event's own
        // (`pickScreenShown`, before feedback opens).
        if let flow {
            candidates["entry"] = .string(flow.entry)
            let elapsed = (now - flow.openedAt) * 1000
            candidates["msSinceOpen"] = .int(elapsed.isFinite ? Int(max(0, min(elapsed, Double(UsageEventSpec.maxMs)))) : 0)
            let screens = state?.screens ?? 0
            candidates["screenCountBucket"] = .string(bucket(screens: screens))
        } else if properties.entry != nil {
            candidates["entry"] = .string(entry(properties.entry))
        }
        if event == .opened { candidates["entry"] = .string(entry(properties.entry)) }
        candidates["step"] = .string((state?.step ?? .pin).rawValue)
        return UsageEventSpec.event(event.rawValue, candidates: candidates, sentAt: date)
    }

    // MARK: The app going to the background

    private func startObservingBackground() {
        guard backgroundObserver == nil else { return }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            PintivFailSafe.onMain(.other) { UsageAnalytics.shared.appDidEnterBackground() }
        }
    }

    /// Sends what waits within a short background task (no background mode needed): the task ends
    /// when the send does, or when iOS says time is up (the send is cancelled then).
    func appDidEnterBackground() {
        // Events waiting, or a send running (feedback just closed): both get the task.
        guard let uploader = Self.uploader, uploader.hasPendingWork, backgroundFlush == nil else { return }
        let application = UIApplication.shared
        let task = application.beginBackgroundTask(withName: "pintiv.usage") {
            // Two steps, each guarded: the task ends even when the cancel fails.
            PintivFailSafe.onMain(.other) { UsageAnalytics.shared.backgroundFlush?.cancel() }
            PintivFailSafe.onMain(.other) { UsageAnalytics.shared.endBackgroundTask() }
        }
        // No task granted (.invalid): the send is still tried, for as long as iOS lets it run.
        backgroundTask = task
        backgroundFlush = Task.detached(priority: .utility) {
            await uploader.flushNow()
            await MainActor.run { UsageAnalytics.shared.endBackgroundTask(task) }
        }
    }

    /// Ends the background task `only` names (a stale flush never ends a newer one), or the current
    /// one.
    private func endBackgroundTask(_ only: UIBackgroundTaskIdentifier? = nil) {
        if let only, only != .invalid, only != backgroundTask { return }
        backgroundFlush = nil
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// The uploader, behind a lock so `reset()` and the settings reach it from any thread.
    final class UploaderBox: @unchecked Sendable {
        private let lock = NSLock()
        private var made: UsageUploader?
        private var tried = false

        /// The uploader; with `make`, made on first use from the app's network (none in a unit
        /// test process: tests set their own).
        func uploader(make: Bool = false) -> UsageUploader? {
            lock.lock()
            defer { lock.unlock() }
            if let made { return made }
            guard make, !tried, !NetworkBridge.isUnitTestProcess else { return nil }
            tried = true
            let network = NetworkBridge.network
            let uploader = UsageUploader(transport: network.transport, credentials: { network.credentials() },
                                         clock: network.clock)
            let settings = PintivStore.shared.snapshot
            uploader.setEnabled(settings.usageAnalytics && settings.isEnabled)
            made = uploader
            return uploader
        }

        func set(_ uploader: UsageUploader?) {
            lock.lock()
            made = uploader
            tried = uploader != nil
            lock.unlock()
        }
    }
}
