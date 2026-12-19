import Foundation

/// A value of a usage event's property: a whole number, one of a fixed list of words, or a yes or
/// no. Never free text.
package enum UsageValue: Sendable, Equatable {
    case int(Int)
    case string(String)
    case bool(Bool)

    var json: Any {
        switch self {
        case .int(let value): return value
        case .string(let value): return value
        case .bool(let value): return value
        }
    }
}

/// One of the SDK's own events, as `POST /v1/sdk/events` takes it (`SdkAnalyticsEvent` in the
/// spec): its camelCase name, its properties (camelCase, counts and fixed values only) and when
/// it happened on the device.
package struct UsageEvent: Sendable, Equatable {
    package var name: String
    package var props: [String: UsageValue]
    package var sentAt: Date

    package init(name: String, props: [String: UsageValue] = [:], sentAt: Date) {
        self.name = name
        self.props = props
        self.sentAt = sentAt
    }
}

/// Sends the SDK's usage events (anonymous counts of the feedback flow) to pintiv,
/// `POST /v1/sdk/events`, in batches.
///
/// - **Batched:** a send runs `flushInterval` (10 s) after the first event waits, and again every
///   10 s while events wait; while feedback is open (`setHolding(true)`) the timed send waits for
///   its close unless 50 events wait, so one flow arrives as one batch. `flushSoon()` (feedback
///   closed) and `flushNow()` (the app went to the background) send at once. At most `maxBatch` (50, the API's) events a request, one request
///   at a time.
/// - **Bounded:** at most `maxQueued` (100) events wait, in memory only; past that the oldest go.
///   Nothing is written to disk.
/// - **Failures:** a network error, `408`, `429` or `5xx` is tried once more (after
///   `retryDelay`, or the `Retry-After` asked, up to `maxRetryAfter`), then the batch is dropped;
///   any other answer drops it at once. A `Retry-After` past `maxRetryAfter` pauses every send
///   until then (an hour at most).
/// - **Within the API's limits** (120 requests an hour per install): at most
///   `maxRequestsPerHour` (60) requests in any hour, retries included; past it the events wait
///   (still bounded) for the next free slot.
/// - **Off:** `setEnabled(false)` (the app's `usageAnalytics: false`, or `isEnabled` false) drops
///   what waits and takes nothing more; `reset()` drops what waits, and a send running then
///   doesn't retry.
///
/// Every member may be called from any thread; nothing blocks the caller beyond a short lock (the
/// JSON, the install ID read and the network run on a detached utility task). Nothing throws.
package final class UsageUploader: @unchecked Sendable {
    package static let maxQueued = 100
    package static let maxBatch = 50
    package static let flushInterval: TimeInterval = 10
    package static let maxRequestsPerHour = 60
    package static let retryDelay: TimeInterval = 2
    /// The longest `Retry-After` the one retry waits for; past it the batch is dropped and sends
    /// pause until then.
    package static let maxRetryAfter: TimeInterval = 30
    /// The longest pause a `Retry-After` can ask for.
    package static let maxPause: TimeInterval = 60 * 60
    /// The API's largest body.
    package static let maxBodyBytes = 64 * 1024

    /// Runs `work` after `delay` seconds, off the main thread. Tests run it by hand.
    package typealias Scheduler = @Sendable (_ delay: TimeInterval, _ work: @escaping @Sendable () async -> Void) -> Void

    package static let liveScheduler: Scheduler = { delay, work in
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, delay)) {
            Task.detached(priority: .utility) { await work() }
        }
    }

    private let transport: HTTPTransporting
    private let credentials: @Sendable () -> RequestCredentials?
    private let clock: PintivClock
    private let schedule: Scheduler
    /// Read for each request: the wrapper (`PintivWrapper`) may be set after the uploader is made.
    private let report: @Sendable () -> InstallReport

    private let lock = NSLock()
    /// Guarded by `lock`, as is everything below.
    private var queue: [UsageEvent] = []
    private var enabled = true
    /// Bumped by `reset()` and `setEnabled(false)`: a send that started before doesn't retry.
    private var generation = 0
    /// A timed send is scheduled.
    private var timerPending = false
    /// A request (with its retry) is running.
    private var sending = false
    /// A send was asked for while one ran: it runs once that one ends.
    private var sendAgain = false
    /// When each request of the last hour started (at most `maxRequestsPerHour`).
    private var requestTimes: [Date] = []
    private var pausedUntil: Date?
    /// Events dropped because the queue was full (debug logs only).
    private var overflowed = 0
    /// Feedback is open: timed sends wait for its close (`flushSoon()`), so one flow arrives as one
    /// batch, unless a full batch (`maxBatch`) already waits.
    private var holding = false

    package init(transport: HTTPTransporting, credentials: @escaping @Sendable () -> RequestCredentials?,
                 clock: PintivClock = SystemClock(), schedule: @escaping Scheduler = UsageUploader.liveScheduler,
                 report: @escaping @Sendable () -> InstallReport = { .current }) {
        self.transport = transport
        self.credentials = credentials
        self.clock = clock
        self.schedule = schedule
        self.report = report
    }

    // MARK: Queue

    /// Queues an event (dropping the oldest past `maxQueued`) and makes sure a send is scheduled.
    /// Nothing when off. Cheap: safe on the main thread.
    package func record(_ event: UsageEvent) {
        let scheduleTimer: Bool = lock.pintivLocked {
            guard enabled else { return false }
            queue.append(event)
            if queue.count > Self.maxQueued {
                let extra = queue.count - Self.maxQueued
                queue.removeFirst(extra)
                overflowed += extra
            }
            return takeTimerLocked()
        }
        if scheduleTimer { scheduleTimedSend(after: Self.flushInterval) }
    }

    /// On (the default) or off. Off drops what waits and takes nothing until on again.
    package func setEnabled(_ on: Bool) {
        lock.pintivLocked {
            guard enabled != on else { return }
            enabled = on
            if !on {
                queue.removeAll()
                generation += 1
            }
        }
    }

    /// While feedback is open (`true`), timed sends wait for its close unless a full batch waits.
    package func setHolding(_ hold: Bool) {
        lock.pintivLocked { holding = hold }
    }

    /// Drops every waiting event (`Pintiv.reset()`); a send running doesn't retry.
    package func reset() {
        lock.pintivLocked {
            queue.removeAll()
            generation += 1
        }
    }

    package var queuedEvents: [UsageEvent] { lock.pintivLocked { queue } }
    package var isEnabled: Bool { lock.pintivLocked { enabled } }
    /// How many requests started in the hour before `now` (tests).
    package func requestsInLastHour(now: Date) -> Int {
        lock.pintivLocked { requestTimes.filter { now.timeIntervalSince($0) < 3600 }.count }
    }

    // MARK: Sending

    /// Sends what waits soon, off the calling thread (feedback closed). Returns at once.
    package func flushSoon() {
        guard lock.pintivLocked({ enabled && !queue.isEmpty }) else { return }
        Task.detached(priority: .utility) { [self] in await flush(timed: false) }
    }

    /// Whether events wait or a send runs (the app going to the background covers either).
    package var hasPendingWork: Bool { lock.pintivLocked { enabled && (!queue.isEmpty || sending) } }

    /// Sends everything that waits now, batch after batch, and returns when the uploader is idle:
    /// a send already running is waited for (up to `maxDrainWait`), and it stops early when the
    /// hourly allowance or a pause says wait, or when its task is cancelled. For the app going to
    /// the background.
    package func flushNow() async {
        let deadline = Date().addingTimeInterval(Self.maxDrainWait)
        while !Task.isCancelled, Date() < deadline {
            let state: (busy: Bool, waiting: Bool, blocked: Bool) = lock.pintivLocked {
                (sending, enabled && !queue.isEmpty, waitLocked(now: clock.now()) != nil)
            }
            if state.busy {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            guard state.waiting, !state.blocked else { return }
            await flush(timed: false)
        }
    }

    /// The longest `flushNow()` keeps going (a background task gets about 30 s).
    package static let maxDrainWait: TimeInterval = 25

    /// One send: up to `maxBatch` of the oldest waiting events, tried once more on a failure worth
    /// it, then dropped. Then, when more wait, the next timed send. A timed send (`timed`) while
    /// feedback is open (`setHolding(true)`) sends nothing unless a full batch waits.
    package func flush(timed: Bool = false) async {
        let now = clock.now()
        enum Step { case nothing, wait(TimeInterval), send([UsageEvent], Int) }
        let step: Step = lock.pintivLocked {
            guard enabled, !queue.isEmpty else { return .nothing }
            if timed, holding, queue.count < Self.maxBatch { return .nothing }
            if sending {
                sendAgain = true
                return .nothing
            }
            if let wait = waitLocked(now: now) {
                return .wait(wait)
            }
            let batch = Array(queue.prefix(Self.maxBatch))
            queue.removeFirst(batch.count)
            sending = true
            return .send(batch, generation)
        }
        switch step {
        case .nothing:
            return
        case .wait(let seconds):
            // Over the hourly allowance or paused: the events wait (bounded) for the next slot.
            if lock.pintivLocked({ takeTimerLocked() }) { scheduleTimedSend(after: seconds) }
            return
        case .send(let batch, let started):
            await send(batch, generation: started)
            let next: TimeInterval? = lock.pintivLocked {
                sending = false
                let again = sendAgain
                sendAgain = false
                guard enabled, !queue.isEmpty else { return nil }
                if again { return 0 }
                return takeTimerLocked() ? Self.flushInterval : nil
            }
            if let next {
                if next == 0 {
                    await flush()
                } else {
                    scheduleTimedSend(after: next)
                }
            }
        }
    }

    private func send(_ batch: [UsageEvent], generation started: Int) async {
        // The credentials (the install ID) are read before the generation is checked: `reset()`
        // bumps it before the install ID changes, so a batch that passes the check goes with the
        // ID it was recorded under, never the next user's.
        guard let credentials = credentials(), lock.pintivLocked({ generation == started && enabled }),
              let request = Self.request(batch, credentials: credentials, report: report()) else {
            PintivNetLog.debug("usage: \(batch.count) events dropped (off, reset, no key or no body)")
            return
        }
        var attempt = 0
        while true {
            let allowed: Bool = lock.pintivLocked {
                // A reset or opt-out since the batch was taken: no retry.
                guard attempt == 0 || (generation == started && enabled) else { return false }
                guard waitLocked(now: clock.now()) == nil else { return false }
                requestTimes.append(clock.now())
                return true
            }
            guard allowed else { break }
            let outcome = await transport.send(request)
            switch Self.decide(outcome, now: clock.now()) {
            case .done:
                PintivNetLog.debug("usage: \(batch.count) events sent")
                return
            case .retry(let after) where attempt == 0:
                attempt += 1
                do { try await clock.sleep(seconds: after) } catch { return }
                continue
            case .pause(let until):
                lock.pintivLocked { pausedUntil = max(pausedUntil ?? until, until) }
            case .drop, .retry:
                break
            }
            break
        }
        PintivNetLog.debug("usage: \(batch.count) events dropped")
    }

    /// What a send's answer means.
    package enum Outcome: Equatable, Sendable {
        case done
        case drop
        case retry(after: TimeInterval)
        /// Dropped, and no send before this date.
        case pause(until: Date)
    }

    package static func decide(_ outcome: Result<HTTPResponse, TransportFailure>, now: Date) -> Outcome {
        switch outcome {
        case .failure(.network):
            return .retry(after: retryDelay)
        case .failure:
            return .drop
        case .success(let response):
            if response.isSuccess { return .done }
            guard response.status == 408 || response.status == 429 || (500...599).contains(response.status) else {
                return .drop
            }
            guard let asked = RetryAfter.seconds(response.headers["retry-after"], now: now) else {
                return .retry(after: retryDelay)
            }
            if asked <= maxRetryAfter { return .retry(after: max(retryDelay, asked)) }
            return .pause(until: now.addingTimeInterval(min(asked, maxPause)))
        }
    }

    /// Nil when a request may start at `now`; otherwise how long until one may (the pause, or the
    /// oldest request of the last hour leaving it). Caller holds `lock`.
    private func waitLocked(now: Date) -> TimeInterval? {
        requestTimes.removeAll { now.timeIntervalSince($0) >= 3600 || $0 > now.addingTimeInterval(3600) }
        if let pausedUntil {
            if pausedUntil > now { return pausedUntil.timeIntervalSince(now) }
            self.pausedUntil = nil
        }
        guard requestTimes.count >= Self.maxRequestsPerHour, let oldest = requestTimes.min() else { return nil }
        return max(1, 3600 - now.timeIntervalSince(oldest))
    }

    /// Claims the one timed send (false when one is pending already). Caller holds `lock`.
    private func takeTimerLocked() -> Bool {
        guard !timerPending else { return false }
        timerPending = true
        return true
    }

    private func scheduleTimedSend(after seconds: TimeInterval) {
        schedule(seconds) { [weak self] in
            guard let self else { return }
            self.lock.pintivLocked { self.timerPending = false }
            await self.flush(timed: true)
        }
    }

    // MARK: The request

    /// `POST /v1/sdk/events`: the config request's headers (the project key, the install ID, the
    /// platform, the SDK version and the app's bundle ID) and `{"events": [...]}`. Nil when the body
    /// can't be made; events that would take it past the API's 64 KB are left out.
    package static func request(_ batch: [UsageEvent], credentials: RequestCredentials,
                                report: InstallReport = .current) -> APIRequest? {
        var events = Array(batch.prefix(maxBatch))
        while !events.isEmpty {
            if let body = body(events), body.count <= maxBodyBytes {
                return APIRequests.sdkEvents(credentials, body: body, report: report)
            }
            events.removeLast(max(1, events.count / 2))
        }
        return nil
    }

    package static func body(_ events: [UsageEvent]) -> Data? {
        let items: [[String: Any]] = events.map { event in
            var item: [String: Any] = ["event": event.name, "sentAt": sentAtFormatter.string(from: event.sentAt)]
            if !event.props.isEmpty { item["props"] = event.props.mapValues(\.json) }
            return item
        }
        guard JSONSerialization.isValidJSONObject(["events": items]) else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["events": items], options: [.sortedKeys])
    }

    /// `2026-12-08T14:05:00.000Z` (ISO8601DateFormatter is safe to share across threads).
    package static let sentAtFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()
}
