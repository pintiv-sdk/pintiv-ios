import Foundation

/// `GET /v1/sdk/config/changes`'s answer (`SdkConfigChanges`): whether the change signal is on,
/// and whether the config version moved past `since`. Nil for anything else (both keys must be
/// booleans).
package struct ConfigChangesAnswer: Sendable, Equatable {
    package var enabled: Bool
    package var changed: Bool

    package init(enabled: Bool, changed: Bool) {
        self.enabled = enabled
        self.changed = changed
    }

    package init?(json data: Data) {
        guard data.count <= HTTPTransport.maxResponseBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let enabled = PinsJSON.bool(object["enabled"]), let changed = PinsJSON.bool(object["changed"]) else {
            return nil
        }
        self.init(enabled: enabled, changed: changed)
    }
}

/// The change signal: while the app is in the foreground with pintiv configured and on, and after
/// a config that says `configChanges.enabled`, one long poll at a time waits on
/// `GET /v1/sdk/config/changes` with the config's version. When the version moves, the config is
/// fetched again (`If-None-Match`: a `304` keeps the copy), and what shows takes it (FeedbackUI's
/// `LiveConfig`), within about a second of the save.
///
/// The API's client rules: never in the background (`setActive(false)` cancels the request at
/// once); after `changed: false`, again after a random 0 to 1 s; after a failure, after a random
/// wait up to a backoff from 1 s doubling to 60 s (full jitter), reset by the next `200`; after
/// `enabled: false`, a `401` or `403`, or a config without the signal, nothing until a config
/// fetched later says it's on; after a `429`, nothing until a config fetched later, and not before
/// its `Retry-After`. Each request is dropped after `requestTimeout`. Nothing here blocks the main
/// thread, throws or retries without a wait; a failure is dropped (logged in debug builds at most).
///
/// Thread safety: every member may be called from any thread; the state sits behind a lock, and
/// the loop runs in one task at a time.
package final class ConfigChangeWatcher: @unchecked Sendable {
    /// A request the API hasn't answered by then is dropped (the API holds one 25 s at most).
    package static let requestTimeout: TimeInterval = 60
    /// The first backoff after a failure, doubled after each one that follows.
    package static let firstBackoff: TimeInterval = 1
    /// The longest backoff.
    package static let maxBackoff: TimeInterval = 60
    /// The longest wait after `changed: false`.
    package static let maxQuietWait: TimeInterval = 1
    /// The `Retry-After` used for a `429` that sent none, and the longest one waited for in memory.
    package static let defaultRetryAfter: TimeInterval = 60
    package static let maxRetryAfter: TimeInterval = 3600

    /// Why the config is fetched again.
    package enum RefetchReason: Sendable, Equatable {
        /// The app came back to the foreground: a fresh copy (or one fetched a moment ago) will do.
        case resume
        /// The change signal announced a change: a new request is needed.
        case change
    }

    /// How a fetch of the config ended.
    package enum Refetch: Sendable, Equatable {
        /// A `200` (applied) or a `304` (the copy kept); for `resume`, also a copy fetched a moment ago.
        case fetched
        /// No config: retry after its `Retry-After` (seconds) when it sent one, else the backoff.
        case failed(retryAfter: TimeInterval?)
        /// The SDK's own request bounds refused it: try again after that many seconds.
        case refused(retryIn: TimeInterval)
        /// Nothing may be asked now (no key, pintiv turned off): the loop ends.
        case stopped
    }

    /// What the loop waits with: the version of the config in use and whether it allows waiting.
    package struct Signal: Sendable, Equatable {
        package var version: String
        package var enabled: Bool

        package init(version: String, enabled: Bool) {
            self.version = version
            self.enabled = enabled
        }
    }

    /// Where the loop reads and sends (`PintivNetwork` in the app; fakes in tests).
    package struct Source: Sendable {
        /// The config in use for the current scope (nil: none yet, or no version in it).
        package var current: @Sendable () -> Signal?
        /// The long poll for `since`.
        package var wait: @Sendable (_ since: String) async -> Result<HTTPResponse, TransportFailure>
        /// Fetches the config again.
        package var refetch: @Sendable (RefetchReason) async -> Refetch

        package init(current: @escaping @Sendable () -> Signal?,
                     wait: @escaping @Sendable (_ since: String) async -> Result<HTTPResponse, TransportFailure>,
                     refetch: @escaping @Sendable (RefetchReason) async -> Refetch) {
            self.current = current
            self.wait = wait
            self.refetch = refetch
        }
    }

    /// Why the loop isn't waiting, until a config fetched later lets it.
    package enum Pause: Sendable, Equatable {
        /// No config with the signal on yet (the launch), or the signal is off (`enabled: false`).
        case signalOff
        /// The API refused the key (`401`, `403`).
        case refused
        /// A `429`: not before this time, and only after a config fetched later.
        case limited(until: Date)
    }

    private let lock = NSLock()
    private let clock: PintivClock
    private let random: @Sendable (ClosedRange<Double>) -> Double
    private var source: Source?
    /// Whether the loop may run now (the app in the foreground, pintiv configured and on).
    private var active = false
    /// Why it waits for a config before it runs again (nil: it may run).
    private var pause: Pause? = .signalOff
    /// The running loop and its number (a loop whose number isn't `generation` stops at its next step).
    private var loop: Task<Void, Never>?
    /// The loop stopped last, until it has ended: the next one waits for it, so its request is
    /// gone before another is sent (one held at a time, even across a quick stop and start).
    private var retiring: Task<Void, Never>?
    private var generation = 0
    /// A config fetched after a `429` lets the loop start, but not before the `Retry-After`: kept
    /// until that time has passed, so a loop stopped while it waits (the background, a reset's
    /// restart) leaves it for the next one.
    private var notBefore: Date?
    /// How many long polls were sent (for tests and the debug log).
    private var waitsSent = 0

    package init(clock: PintivClock = SystemClock(),
                 random: @escaping @Sendable (ClosedRange<Double>) -> Double = { Double.random(in: $0) }) {
        self.clock = clock
        self.random = random
    }

    package func setSource(_ source: Source) {
        lock.pintivLocked { self.source = source }
    }

    /// Whether a loop is running now.
    package var isRunning: Bool { lock.pintivLocked { loop != nil } }
    /// Why it's paused (nil: not paused).
    package var currentPause: Pause? { lock.pintivLocked { pause } }
    /// How many long polls were sent.
    package var waitsSentForTests: Int { lock.pintivLocked { waitsSent } }

    /// Whether the loop may run: true while the app is in the foreground with pintiv configured
    /// and on. False cancels the request held now, at once. True starts the loop when it isn't
    /// running or paused; `resume` (back from the background) fetches the config first, then waits
    /// with its version.
    package func setActive(_ isActive: Bool, resume: Bool = false) {
        lock.lock()
        if active != isActive { PintivNetLog.debug(isActive ? "config changes: may run" : "config changes: stopped") }
        active = isActive
        guard isActive else {
            stopLocked()
            lock.unlock()
            return
        }
        // A pause (`401`/`403`, `429`, the signal off) stays: only a config fetched later lifts it
        // (the app's own foreground fetch, a `304` included).
        startLocked(refetchFirst: resume)
        lock.unlock()
    }

    /// A config was fetched (a `200`) or kept by a `304` for the current scope. One that allows
    /// waiting lifts a pause (a `429`'s only once its `Retry-After` is over) and starts the loop
    /// when the app is active.
    package func configFetched(_ config: RemoteConfig) {
        lock.lock()
        defer { lock.unlock() }
        guard config.configChangesEnabled, config.configVersion != nil, let paused = pause else { return }
        if case .limited(let until) = paused { notBefore = until }
        pause = nil
        startLocked(refetchFirst: false)
    }

    /// Forgets the pause and the loop (the API host or project changed, `Pintiv.reset()`): the
    /// loop starts again with the next config fetched for the new scope.
    package func reset() {
        lock.lock()
        defer { lock.unlock() }
        stopLocked()
        pause = .signalOff
        notBefore = nil
    }

    /// Drops the request held now and starts the loop again (no pause, no refetch first), when
    /// it was running: the next request carries what changed (a new install ID after a reset).
    package func restart() {
        lock.lock()
        defer { lock.unlock() }
        guard loop != nil else { return }
        stopLocked()
        startLocked(refetchFirst: false)
    }

    // MARK: The loop

    private func stopLocked() {
        generation &+= 1
        if let loop {
            loop.cancel()
            retiring = loop
        }
        loop = nil
    }

    private func startLocked(refetchFirst: Bool) {
        guard active, pause == nil, loop == nil, let source else { return }
        generation &+= 1
        let number = generation
        let now = clock.now()
        if let until = notBefore, until <= now { notBefore = nil }
        let delay = notBefore.map { max(0, $0.timeIntervalSince(now)) } ?? 0
        let previous = retiring
        retiring = nil
        loop = Task.detached(priority: .utility) { [weak self] in
            // The stopped loop's request ends first (it was cancelled: at once).
            await previous?.value
            await self?.run(number: number, source: source, refetchFirst: refetchFirst, delay: delay)
        }
    }

    /// Whether the loop numbered `number` may go on (not stopped, not replaced).
    private func isCurrent(_ number: Int) -> Bool {
        lock.pintivLocked { generation == number && active && !Task.isCancelled }
    }

    /// Ends the loop numbered `number` (it ended by itself), pausing it when `pause` is given.
    private func finish(_ number: Int, pause reason: Pause?) {
        lock.pintivLocked {
            guard generation == number else { return }
            loop = nil
            if let reason { pause = reason }
        }
    }

    /// Sleeps on the clock; false when cancelled.
    private func sleep(_ seconds: TimeInterval) async -> Bool {
        guard seconds > 0, seconds.isFinite else { return !Task.isCancelled }
        do {
            try await clock.sleep(seconds: seconds)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    /// A random wait in 0...`limit` (full jitter), never past `limit`.
    private func jitter(_ limit: TimeInterval) -> TimeInterval {
        let upper = max(0, limit)
        return min(upper, max(0, random(0...upper)))
    }

    private enum Outcome {
        case changed, unchanged, off, limited(TimeInterval), refused, failed
    }

    private func outcome(_ result: Result<HTTPResponse, TransportFailure>) -> Outcome {
        guard case .success(let response) = result else { return .failed }
        switch response.status {
        case 200:
            guard let answer = ConfigChangesAnswer(json: response.body) else { return .failed }
            if !answer.enabled { return .off }
            return answer.changed ? .changed : .unchanged
        case 429:
            let seconds = RetryAfter.seconds(response.headers["retry-after"], now: clock.now())
                ?? ConfigChangeWatcher.defaultRetryAfter
            return .limited(min(ConfigChangeWatcher.maxRetryAfter, seconds))
        case 401, 403:
            return .refused
        default:
            return .failed
        }
    }

    private func run(number: Int, source: Source, refetchFirst: Bool, delay: TimeInterval) async {
        var backoff = ConfigChangeWatcher.firstBackoff
        guard await sleep(delay), isCurrent(number) else { return finish(number, pause: nil) }
        if delay > 0 {
            lock.pintivLocked { if let until = notBefore, until <= clock.now() { notBefore = nil } }
        }
        if refetchFirst {
            guard await refetch(.resume, number: number, source: source, backoff: &backoff) else {
                return finish(number, pause: nil)
            }
        }
        while isCurrent(number) {
            guard let signal = source.current(), signal.enabled else {
                PintivNetLog.debug("config changes: paused, the config doesn't allow waiting")
                return finish(number, pause: .signalOff)
            }
            lock.pintivLocked { waitsSent += 1 }
            let result = await source.wait(signal.version)
            guard isCurrent(number) else { return finish(number, pause: nil) }
            switch outcome(result) {
            case .changed:
                backoff = ConfigChangeWatcher.firstBackoff
                PintivNetLog.debug("config changes: changed")
                guard await refetch(.change, number: number, source: source, backoff: &backoff) else {
                    return finish(number, pause: nil)
                }
            case .unchanged:
                backoff = ConfigChangeWatcher.firstBackoff
                guard await sleep(jitter(ConfigChangeWatcher.maxQuietWait)) else { return finish(number, pause: nil) }
            case .off:
                PintivNetLog.debug("config changes: off on the server")
                return finish(number, pause: .signalOff)
            case .limited(let seconds):
                PintivNetLog.debug("config changes: limited (429)")
                return finish(number, pause: .limited(until: clock.now().addingTimeInterval(seconds)))
            case .refused:
                PintivNetLog.debug("config changes: key refused")
                return finish(number, pause: .refused)
            case .failed:
                let wait = jitter(backoff)
                backoff = min(ConfigChangeWatcher.maxBackoff, backoff * 2)
                guard await sleep(wait) else { return finish(number, pause: nil) }
            }
        }
        finish(number, pause: nil)
    }

    /// Fetches the config until a fetch succeeds (`true`), waiting between tries as the rules say;
    /// false when the loop must end (stopped, or nothing may be asked).
    private func refetch(_ reason: RefetchReason, number: Int, source: Source, backoff: inout TimeInterval) async -> Bool {
        while isCurrent(number) {
            switch await source.refetch(reason) {
            case .fetched:
                return isCurrent(number)
            case .stopped:
                return false
            case .refused(let retryIn):
                // A resume within the bounds uses the copy fetched a moment ago.
                if reason == .resume { return isCurrent(number) }
                guard await sleep(max(0.1, min(ConfigChangeWatcher.maxRetryAfter, retryIn))) else { return false }
            case .failed(let retryAfter):
                // A resume waits with the copy it has: the long poll answers `changed` at once when
                // its version is old, and that refetch backs off. A failing config fetch is never
                // retried here on its own (the app's own fetches share its hourly bound).
                if reason == .resume { return isCurrent(number) }
                let wait: TimeInterval
                if let retryAfter {
                    wait = min(ConfigChangeWatcher.maxRetryAfter, max(0, retryAfter))
                } else {
                    wait = jitter(backoff)
                    backoff = min(ConfigChangeWatcher.maxBackoff, backoff * 2)
                }
                PintivNetLog.debug("config changes: config fetch failed, trying again later")
                guard await sleep(wait) else { return false }
            }
        }
        return false
    }
}
