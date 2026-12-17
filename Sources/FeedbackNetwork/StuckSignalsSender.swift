import Foundation
import Network

extension APIRequests {
    /// `POST /v1/sdk/stuck-signals`: one day's "Where people get stuck" counts (`body`, an
    /// `SdkStuckSignalBatch`), with the usage events' headers (the install report's included).
    /// Never over a network in Low Data Mode.
    package static func stuckSignals(_ credentials: RequestCredentials, body: Data,
                                     report: InstallReport = .current) -> APIRequest {
        var request = sdkEvents(credentials, body: body, report: report)
        request.operationId = "postSdkStuckSignals"
        request.path = "/v1/sdk/stuck-signals"
        request.allowsConstrainedNetworkAccess = false
        return request
    }
}

/// Sends the finished days of "Where people get stuck", at most once each.
///
/// A batch has no ID, so one sent twice is counted twice: a day is marked as sending (and saved)
/// before its request goes, and sent again only after an answer that says nothing was stored
/// (`429`, a `5xx`), at most `StuckSignalsStore.maxFailures` times, never sooner than the
/// `Retry-After` asked (or a backoff from 5 minutes, doubling, at most 6 hours). A timeout, a lost
/// connection or any other answer drops it. Nothing is sent while the path is in Low Data Mode
/// or offline (checked first: the days wait for the next try). A `403` (consent, an archived or
/// switched-off app, a plan without it) drops the day and stops counting until a config says
/// `stuckSignals: true` again.
package enum StuckSignalsSender {
    /// What a send found.
    package enum Result: Sendable, Equatable {
        /// Sent, or nothing to send.
        case ok
        /// The server refused with `403`: counting stops until a config says `true` again, for
        /// the project and API the batch was sent for (its scope, as `scopeID` keeps it).
        case stop(scope: String)
        /// Not tried: the path is in Low Data Mode, offline, or there are no credentials.
        case waiting
    }

    package static let firstBackoff: TimeInterval = 5 * 60
    package static let maxBackoff: TimeInterval = 6 * 60 * 60

    /// What one answer means for the day.
    @_optimize(size)
    package static func decide(_ result: Swift.Result<HTTPResponse, TransportFailure>, failures: Int,
                               now: Date) -> (outcome: StuckSignalsStore.Outcome, stop: Bool) {
        switch result {
        case .failure:
            // A timeout or a lost connection: it may have been stored. Dropped.
            return (.done, false)
        case .success(let response):
            if response.isSuccess { return (.done, false) }
            if response.status == 429 || (500...599).contains(response.status) {
                let backoff = min(maxBackoff, firstBackoff * pow(2, Double(max(0, failures))))
                let asked = RetryAfter.seconds(response.headers["retry-after"], now: now).map { min(maxBackoff, $0) }
                return (.again(notBefore: now.addingTimeInterval(max(backoff, asked ?? 0))), false)
            }
            return (.done, response.status == 403)
        }
    }

    /// Sends every finished day due now for the project and API of `credentials` (taken once,
    /// for the whole run), one request at a time. Before each request: `consent` must still be on
    /// and `isCurrent(credentials)` true (no other project or API since), and the day still
    /// claimed (not dropped meanwhile). `isPathUsable` is asked once, first. Nothing goes unless
    /// the days were marked as sending on disk first.
    @_optimize(size)
    package static func sendDue(store: StuckSignalsStore, credentials: RequestCredentials?,
                                isCurrent: (RequestCredentials) -> Bool = { _ in true },
                                transport: HTTPTransporting, clock: PintivClock,
                                consent: () -> (usageAnalytics: Bool, isEnabled: Bool),
                                excludedScreens: () -> Set<String> = { [] },
                                isPathUsable: () async -> Bool,
                                report: InstallReport = .current) async -> Result {
        store.load()
        guard let credentials else { return .waiting }
        let scope = BrandingStore.scopeID(credentials.scope)
        // Another project's or API's days (an earlier launch's key or host) never go here.
        store.keepOnly(scope: scope)
        let today = StuckSignalRules.utcDay(clock.now())
        // Nothing due: no path check, no request.
        guard isAnyDue(store.snapshot, scope: scope, today: today, clock: clock) else {
            store.save()
            return .ok
        }
        guard await isPathUsable() else {
            PintivNetLog.debug("stuck signals: waiting (offline or Low Data Mode)")
            return .waiting
        }
        let due = store.claimDue(today: today, now: clock.now(), scope: scope)
        // Marked as sending on disk before any request goes: an app ended mid-send drops them.
        // Not written: none goes (they wait for the next look).
        guard store.save() else {
            for day in due { store.finish(day, .notSent) }
            return .waiting
        }
        var result = Result.ok
        for day in due {
            let now = clock.now()
            guard let body = batch(for: day, store: store, sending: result == .ok, isCurrent: isCurrent(credentials),
                                   consent: consent, excludedScreens: excludedScreens) else { continue }
            let answer = await transport.send(APIRequests.stuckSignals(credentials, body: body, report: report))
            let decision = decide(answer, failures: day.failures, now: now)
            store.finish(day, decision.outcome)
            if decision.stop { result = .stop(scope: scope) }
            PintivNetLog.debug("stuck signals: a day sent (\(statusText(answer)))")
        }
        store.save()
        return result
    }

    /// Whether a day of `scope` waits to be sent: before `today`, not sending, not backing off.
    @inline(never)
    private static func isAnyDue(_ days: [StuckDayCounts], scope: String, today: String, clock: PintivClock) -> Bool {
        days.contains { day in
            guard day.scope == scope, let age = StuckSignalRules.daysBetween(day.day, today), age >= 1, !day.sending else { return false }
            return day.mayGo(at: clock.now())
        }
    }

    /// The batch for a claimed `day`, or nil when it doesn't go (it is finished then): not
    /// `sending` (a `403` came), the consent gone, another project or API (`isCurrent` false),
    /// dropped meanwhile, or no screen to send.
    @inline(never)
    private static func batch(for day: StuckDayCounts, store: StuckSignalsStore, sending: Bool, isCurrent: @autoclosure () -> Bool,
                              consent: () -> (usageAnalytics: Bool, isEnabled: Bool),
                              excludedScreens: () -> Set<String>) -> Data? {
        let current = consent()
        guard sending, current.usageAnalytics, current.isEnabled, isCurrent(), store.isClaimed(day) else {
            store.finish(day, sending ? .notSent : .done)
            return nil
        }
        guard let body = StuckSignalsStore.batchBody(day, consent: current, excluding: excludedScreens()) else {
            store.finish(day, .done)
            return nil
        }
        return body
    }

    private static func statusText(_ result: Swift.Result<HTTPResponse, TransportFailure>) -> String {
        switch result {
        case .success(let response): return "\(response.status)"
        case .failure: return "no answer"
        }
    }

    /// Whether the device's network path can take a batch now: satisfied, and not in Low Data
    /// Mode. Asks `NWPathMonitor` once, on its own queue; no answer within 2 s reads as no.
    package static func liveIsPathUsable() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let queue = DispatchQueue(label: "pintiv.stuck.path", qos: .utility)
            let monitor = NWPathMonitor()
            let once = ResumeOnce<Bool>(continuation)
            monitor.pathUpdateHandler = { path in
                once.resume(path.status == .satisfied && !path.isConstrained)
                monitor.cancel()
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                once.resume(false)
                monitor.cancel()
            }
        }
    }
}
