import Foundation

/// A response, with its header names lowercased.
package struct HTTPResponse: Sendable, Equatable {
    package var status: Int
    package var headers: [String: String]
    package var body: Data

    package init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.body = body
    }

    package var isSuccess: Bool { (200..<300).contains(status) }

    /// The error's `code` from the one error shape, when the body has it.
    package var errorCode: String? {
        guard body.count <= HTTPTransport.maxResponseBytes,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = object["error"] as? [String: Any],
              let code = error["code"] as? String else { return nil }
        return code
    }
}

/// Why a request got no response.
package enum TransportFailure: Error, Sendable, Equatable {
    /// The network failed (offline, timed out, connection lost, DNS, TLS): worth retrying.
    case network
    /// The task was cancelled.
    case cancelled
    /// The request could not be made (a bad base URL, a body that couldn't be built).
    case invalidRequest
}

/// Sends requests. The real one is `HTTPTransport`; tests use the same one with a `URLProtocol`
/// stub, or a fake.
package protocol HTTPTransporting: Sendable {
    func send(_ request: APIRequest) async -> Result<HTTPResponse, TransportFailure>
}

#if DEBUG
/// Debug builds only: while the in-app stub is on (`Pintiv.useStubNetwork`), no `HTTPTransport` reaches
/// a pintiv host. The app's own network (the one outside the stub's) has its usage counts' batches
/// answered by the stub (so a sample's test sees what they were sent with); every other request of it (a
/// config refresh, the tour's config fetch, an error report) fails as offline, so nothing the stub makes up
/// is kept as the app's (its branding, its flags, its config). Nil: the network as usual.
package enum HTTPTransportDebugStub {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stub: HTTPTransporting?

    /// Whether the stub answers `request` (the usage counts' batches), else it fails as offline.
    package static func answered(_ request: APIRequest) -> Bool {
        request.method == .post && request.path == "/v1/sdk/events"
    }

    package static var transport: HTTPTransporting? {
        get { lock.withLock { stub } }
        set { lock.withLock { stub = newValue } }
    }
}
#endif

/// The SDK's only way to the network: an ephemeral `URLSession` (no cookies, no URL cache, no
/// credential storage: nothing written to disk), HTTPS only (plain HTTP to the loopback host
/// alone), a 15 s request timeout and no redirects.
package final class HTTPTransport: HTTPTransporting, @unchecked Sendable {
    package static let requestTimeout: TimeInterval = 15
    /// The longest a whole request with a small body may take, upload included. A larger body
    /// gets longer (`resourceTimeout(forBodyBytes:)`), at most `maxResourceTimeout`.
    package static let resourceTimeout: TimeInterval = 60
    /// The longest any request may take, however large its body (the session's own limit).
    package static let maxResourceTimeout: TimeInterval = 300
    /// The slowest upload a request's time limit allows for, in bytes a second.
    package static let slowestUploadBytesPerSecond: Double = 50_000

    /// The time limit for a request whose body is `bytes` long: `resourceTimeout`, plus the time
    /// the body takes at `slowestUploadBytesPerSecond`, at most `maxResourceTimeout`. A large
    /// screenshot with images on a slow connection gets the time it needs, and a stuck request
    /// still ends.
    package static func resourceTimeout(forBodyBytes bytes: Int) -> TimeInterval {
        let upload = Double(max(0, bytes)) / slowestUploadBytesPerSecond
        return min(maxResourceTimeout, resourceTimeout + upload)
    }
    /// Responses larger than this are not read (the API's are a few hundred bytes).
    package static let maxResponseBytes = 64 * 1024
    /// The most any request may ask to read (`APIRequest.maxResponseBytes`: the pins routes).
    package static let largestResponseBytes = 1024 * 1024

    private let session: URLSession
    private let baseProvider: @Sendable () -> APIBase
    private let redirectBlocker = RedirectBlocker()

    /// - Parameter protocolClasses: `URLProtocol` classes tried before the system's (tests only).
    package init(base: @escaping @Sendable () -> APIBase, protocolClasses: [AnyClass] = []) {
        baseProvider = base
        session = URLSession(configuration: HTTPTransport.makeConfiguration(protocolClasses: protocolClasses))
    }

    deinit {
        session.invalidateAndCancel()
    }

    package static func makeConfiguration(protocolClasses: [AnyClass] = []) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        // Each request's own limit (by its body's size) is kept in `send`; this is the most any gets.
        configuration.timeoutIntervalForResource = maxResourceTimeout
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if !protocolClasses.isEmpty {
            configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        }
        return configuration
    }

    package func send(_ request: APIRequest) async -> Result<HTTPResponse, TransportFailure> {
        #if DEBUG
        // The in-app stub is on: nothing leaves the device (`HTTPTransportDebugStub`).
        if let stub = HTTPTransportDebugStub.transport {
            return HTTPTransportDebugStub.answered(request) ? await stub.send(request) : .failure(.network)
        }
        #endif
        // The base the request's credentials were read for, so a host switch while it waits or
        // retries never sends it (with its key and session) to another API.
        let base = request.base ?? baseProvider()
        guard let urlRequest = request.urlRequest(base: base), let scheme = urlRequest.url?.scheme,
              scheme == "https" || (scheme == "http" && APIBase.isLoopback(base.host)) else {
            return .failure(.invalidRequest)
        }
        if Task.isCancelled { return .failure(.cancelled) }
        // Its own time limit, by its body's size: past it the request is cancelled, and that is
        // no answer (`network`), as a timeout is.
        let limit = max(timeLimit(urlRequest.httpBody?.count ?? 0), request.timeout ?? 0)
        let expired = ExpiryFlag()
        let work = Task { await self.load(urlRequest, maxResponseBytes: request.maxResponseBytes) }
        let watchdog = Task {
            let nanoseconds = UInt64(max(0, min(limit, HTTPTransport.maxResourceTimeout)) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            expired.set()
            work.cancel()
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        watchdog.cancel()
        if expired.isSet, case .failure = result { return .failure(.network) }
        return result
    }

    /// The request's time limit for a body of that many bytes (tests give a short one).
    package var timeLimit: @Sendable (Int) -> TimeInterval = { HTTPTransport.resourceTimeout(forBodyBytes: $0) }

    private func load(_ urlRequest: URLRequest, maxResponseBytes: Int) async -> Result<HTTPResponse, TransportFailure> {
        if Task.isCancelled { return .failure(.cancelled) }
        do {
            // Read as a stream and stopped past the cap: a misbehaving server or proxy can't make
            // the SDK hold a large body.
            let (bytes, response) = try await session.bytes(for: urlRequest, delegate: redirectBlocker)
            guard let http = response as? HTTPURLResponse else {
                bytes.task.cancel()
                return .failure(.network)
            }
            let maxBytes = min(HTTPTransport.largestResponseBytes, max(0, maxResponseBytes))
            if http.expectedContentLength > Int64(maxBytes) {
                bytes.task.cancel()
                return .failure(.network)
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes {
                    bytes.task.cancel()
                    return .failure(.network)
                }
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
            }
            return .success(HTTPResponse(status: http.statusCode, headers: headers, body: data))
        } catch let error as URLError where error.code == .cancelled {
            return .failure(.cancelled)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            return .failure(.network)
        }
    }
}

/// Set once a request's time limit is over (read after it ends).
private final class ExpiryFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Refuses every redirect: the API never redirects, and a redirect must never take a request
/// (with its key, token or session) somewhere else.
private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Time, for the retry backoff and the draft and config lifetimes. Tests use a fake.
package protocol PintivClock: Sendable {
    func now() -> Date
    /// Waits, or throws `CancellationError` when the task is cancelled.
    func sleep(seconds: TimeInterval) async throws
}

package struct SystemClock: PintivClock {
    package init() {}
    package func now() -> Date { Date() }
    package func sleep(seconds: TimeInterval) async throws {
        guard seconds > 0, seconds.isFinite else { return }
        try await Task.sleep(nanoseconds: PintivNumber.nanoseconds(seconds))
    }
}

/// When a failed request is tried again: 3 retries at most, on network errors, `5xx` and `429`,
/// with exponential backoff and jitter, and at least as long as `Retry-After` asks. Any other
/// `4xx` fails at once.
package struct RetryPolicy: Sendable {
    package var maxRetries = 3
    package var baseDelay: TimeInterval = 1
    package var maxDelay: TimeInterval = 20
    /// A `Retry-After` longer than this isn't waited for in memory: the request fails at once
    /// (rate limits are hourly; the user can try again later).
    package var maxRetryAfter: TimeInterval = 60
    /// Whether no answer at all (`TransportFailure.network`) is tried again. Off for a send that
    /// the outbox saves when it finds no connection.
    package var retriesNetworkFailures = true
    /// A number in 0...1 for the jitter. Tests pin it.
    package var jitter: @Sendable () -> Double = { Double.random(in: 0...1) }

    package init() {}

    package enum Decision: Equatable, Sendable {
        case retry(after: TimeInterval)
        case stop
    }

    /// The backoff before retry `number` (1-based): `baseDelay × 2^(number−1)`, capped at
    /// `maxDelay`, then scaled by a jitter factor in 0.5...1.
    package func backoff(retry number: Int) -> TimeInterval {
        let exponent = Double(max(0, min(number - 1, 16)))
        let raw = min(maxDelay, baseDelay * pow(2, exponent))
        let factor = 0.5 + 0.5 * min(1, max(0, jitter()))
        return raw * factor
    }

    /// Whether to try again after `outcome`, given how many retries were already made.
    package func decide(_ outcome: Result<HTTPResponse, TransportFailure>, retriesSoFar: Int, now: Date) -> Decision {
        guard retriesSoFar < maxRetries else { return .stop }
        switch outcome {
        case .failure(.network):
            guard retriesNetworkFailures else { return .stop }
            return .retry(after: backoff(retry: retriesSoFar + 1))
        case .failure:
            return .stop
        case .success(let response):
            guard response.status == 429 || (500...599).contains(response.status) else { return .stop }
            let delay = backoff(retry: retriesSoFar + 1)
            if let retryAfter = RetryAfter.seconds(response.headers["retry-after"], now: now) {
                guard retryAfter <= maxRetryAfter else { return .stop }
                return .retry(after: max(retryAfter, delay))
            }
            return .retry(after: delay)
        }
    }
}

/// Reads `Retry-After`: seconds, or an HTTP date.
package enum RetryAfter {
    package static func seconds(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty, value.count <= 64 else { return nil }
        if let seconds = Int(value) { return seconds >= 0 ? TimeInterval(seconds) : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}
