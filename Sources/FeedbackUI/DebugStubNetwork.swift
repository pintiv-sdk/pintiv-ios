#if DEBUG
import FeedbackNetwork
import Foundation

extension Pintiv {
    /// Debug builds only, for the sample apps' UI tests and screenshots: the feedback flow talks
    /// to an in-process stub instead of any server (nothing leaves the device). The real network
    /// layer runs on top of it (drafts, idempotency keys, retries), only HTTP is faked.
    ///
    /// The script is `key=value` pairs separated by `;`:
    /// - `submissions=500,201`: the status of each `POST /v1/submissions` in turn (the last one
    ///   repeats; default `201`). Retries are off, so one tap is one request.
    /// - `methods=email,google,apple`: the config's `signIn.methods` (default all three).
    /// - `scheme=pintivsample`: the config's `signIn.callbackScheme` (default `pintivsample`;
    ///   `scheme=` leaves it out). Google and Apple show only when the app also registers it in
    ///   its `CFBundleURLTypes`, as the samples do.
    /// - `delay=2`: seconds each submission takes (default 0.5).
    /// - `signedIn=1`: start with an end-user session.
    /// Pass nil to go back to the real network.
    @_spi(PintivDebug)
    public static func useStubNetwork(_ script: String?) {
        PintivMain.run {
            guard let script else {
                FeedbackSession.shared.resetServicesForDebug()
                return
            }
            let stub = StubScript(script)
            let network = PintivNetwork(transport: { _ in StubTransport(script: stub) },
                                        secureStore: InMemorySecureStoreForDebug())
            network.setProjectKeyProvider { PintivStore.shared.read(\.projectKey) ?? "pk_test_stub" }
            network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
            network.setEventSink { event in
                guard let mapped = PintivEvent(event) else { return }
                PintivMain.run { PintivStore.shared.emit(mapped) }
            }
            var policy = RetryPolicy()
            policy.maxRetries = 0
            network.retryPolicy = policy
            if stub.signedIn {
                network.sessions.save(StubTransport.sessionToken, projectKey: network.sessionScope(PintivStore.shared.read(\.projectKey) ?? "pk_test_stub"),
                                      epoch: network.sessions.epoch)
            }
            let session = FeedbackSession.shared
            session.servicesProvider = {
                FeedbackServices(sending: network, signIn: network, clock: network.clock)
            }
            session.immediateDecision = { network.immediateOpenDecision() }
            session.awaitedDecision = { await network.openDecision() }
        }
    }
}

extension FeedbackSession {
    func resetServicesForDebug() {
        servicesProvider = { .live }
        immediateDecision = { NetworkBridge.network.immediateOpenDecision() }
        awaitedDecision = { await NetworkBridge.network.openDecision() }
    }
}

/// The stub's script, parsed.
struct StubScript: Sendable {
    var submissions: [Int] = [201]
    var methods: [String] = ["email", "google", "apple"]
    var scheme: String? = "pintivsample"
    var delay: TimeInterval = 0.5
    var signedIn = false

    init(_ text: String) {
        for pair in text.split(separator: ";") {
            // Empty values are kept (`scheme=` leaves the scheme out).
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "submissions":
                let statuses = parts[1].split(separator: ",").compactMap { Int($0) }.filter { (100...599).contains($0) }
                if !statuses.isEmpty { submissions = Array(statuses.prefix(20)) }
            case "methods":
                methods = parts[1].split(separator: ",").map(String.init).filter { !$0.isEmpty }
            case "scheme":
                scheme = parts[1].isEmpty ? nil : String(parts[1].prefix(63))
            case "delay":
                if let seconds = TimeInterval(parts[1]), seconds.isFinite { delay = min(30, max(0, seconds)) }
            case "signedIn":
                signedIn = parts[1] == "1"
            default:
                continue
            }
        }
    }
}

/// Answers the SDK's requests in process, from the script. Records nothing but counts.
final class StubTransport: HTTPTransporting, @unchecked Sendable {
    static let sessionToken = "pses_" + String(repeating: "s", count: 43)

    private let script: StubScript
    private let lock = NSLock()
    private var submissionCount = 0
    private var idempotencyKeys: [String] = []

    init(script: StubScript) {
        self.script = script
    }

    /// The idempotency keys seen, in order (for the stub's own checks).
    var keysForDebug: [String] { lock.pintivLocked { idempotencyKeys } }

    func send(_ request: APIRequest) async -> Result<HTTPResponse, TransportFailure> {
        let json = ["Content-Type": "application/json"]
        switch (request.method, request.path) {
        case (.get, "/v1/sdk/config"):
            var signIn: [String: Any] = ["methods": script.methods]
            if let scheme = script.scheme { signIn["callbackScheme"] = scheme }
            let config: [String: Any] = [
                "enabled": true, "excludedScreenIds": [String](), "cacheSeconds": 600, "signIn": signIn,
                "upload": ["maxBytes": 5_242_880, "allowedTypes": ["image/jpeg", "image/png"]],
            ]
            let body = (try? JSONSerialization.data(withJSONObject: config)) ?? Data()
            return .success(HTTPResponse(status: 200, headers: json, body: body))
        case (.post, "/v1/submissions"):
            let status: Int = lock.pintivLocked {
                let index = min(submissionCount, script.submissions.count - 1)
                submissionCount += 1
                if let key = request.headers["Idempotency-Key"] { idempotencyKeys.append(key) }
                return script.submissions[max(0, index)]
            }
            if script.delay > 0 { try? await Task.sleep(nanoseconds: UInt64(script.delay * 1_000_000_000)) }
            let body = (200..<300).contains(status) ? #"{"id":"sub_stub"}"# : #"{"error":{"code":"internal","message":"stub"}}"#
            return .success(HTTPResponse(status: status, headers: json, body: Data(body.utf8)))
        case (.post, "/v1/auth/email/start"):
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .success(HTTPResponse(status: 202, headers: json, body: Data(#"{"status":"sent"}"#.utf8)))
        case (.post, "/v1/auth/email/verify"):
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .success(HTTPResponse(status: 200, headers: json, body: Data("""
            {"sessionToken":"\(Self.sessionToken)","customer":{"method":"email","email":"someone@example.com"}}
            """.utf8)))
        case (.get, "/v1/auth/session"):
            return .success(HTTPResponse(status: 401, headers: json, body: Data(#"{"error":{"code":"invalid_session","message":"stub"}}"#.utf8)))
        default:
            return .success(HTTPResponse(status: 404, headers: json, body: Data(#"{"error":{"code":"not_found","message":"stub"}}"#.utf8)))
        }
    }
}

/// A Keychain stand-in that keeps everything in memory (debug stub only).
final class InMemorySecureStoreForDebug: SecureStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]

    func read(account: String) -> String? { lock.pintivLocked { items[account] } }

    func write(_ value: String, account: String) -> Bool {
        lock.pintivLocked { items[account] = value }
        return true
    }

    func delete(account: String) -> Bool {
        lock.pintivLocked { items[account] = nil }
        return true
    }

    func deleteAll(prefix: String) {
        lock.pintivLocked { items = items.filter { !$0.key.hasPrefix(prefix) } }
    }
}
#endif
