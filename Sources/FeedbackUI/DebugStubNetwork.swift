#if DEBUG
import FeedbackNetwork
import Foundation
import ImageIO
import UIKit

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
    /// - `offline=1`: the device has no connection (the path is reported unusable, and the
    ///   submissions and My feedback routes fail as with no network; the config still answers, as
    ///   the cached copy would) until the app next comes to the foreground: then it is back online,
    ///   and the reports saved meanwhile send themselves.
    /// - `signedIn=1`: start with an end-user session.
    /// - `entry=choose`: the config's `entry` asks for the chooser (default `capture`, today's
    ///   behavior), with a capture option and an ideas-board link.
    /// - `behavior=this_screen`: the capture option's behavior (default `pick_screen`).
    /// - `board=https://127.0.0.1/ideas`: the ideas board's link (default `https://127.0.0.1/ideas`,
    ///   the device itself, so nothing leaves it; `board=` leaves the link option out).
    /// - `display=0.06,1`: the config's `display` tint and border (default `0.06,1`, the server's
    ///   defaults; `display=` leaves `display` out, so the theme's dim shows; a tint over 0.5, which
    ///   the spec doesn't allow, shows the SDK's fallback, the theme's dim).
    /// - `pins=1`: pins on the screen: the config's `features.pins` is `everyone`, with the
    ///   statuses Open, Planned and Fixed, and the pins routes are answered in memory: five fixture
    ///   pins on every screen, filtered as a server would, plus the pins sent from this run (as
    ///   `mine`). Upvotes toggle and replies append. `pins=0` or absent: off (0.2.0's pin mode).
    /// - `pinsOff=1` (with `pins=1`): the config still says pins are on, but every pins route
    ///   answers `403` `{"error":{"code":"feature_off",...}}`, as the server does when it doesn't
    ///   serve pins to this build.
    /// - `features=drawing,similar,myFeedback,screenshotPrompt,shake` (or `features=all`): those
    ///   features are `everyone` in the config (absent: all `off`); a `name:testers` entry makes
    ///   one `testers`. The similar feedback and My feedback routes are answered in memory with
    ///   fixtures (three similar items; four of the person's own: a new team reply, an open item,
    ///   a fix in a later version than the running app, and a fix in this one), shaped exactly as
    ///   the spec's `SdkMyFeedbackList`.
    /// - `myFeedbackExtras=1`: My feedback's items also carry the optional fields the spec doesn't
    ///   define (`newReplyCount`, `upvoteCount`, `fixedAt`, the replies as a list, and on the first three
    ///   a thumbnail link drawn in memory).
    /// - `poweredBy=0`: the config's `branding.poweredBy` is false (absent: true).
    /// - `brandTheme=light|dark|auto`, `accent=#RRGGBB`, `accentDark=#RRGGBB`: the config's
    ///   `branding.theme`, `accentColor` and `accentColorDark`, sent as given (so a malformed value
    ///   shows the SDK's fallback); `branding` is sent whole, as the server does, once one is given.
    /// - `similarFails=1`: `POST /v1/sdk/similar` answers `429`.
    /// - `myFeedbackOff=1`: the My feedback routes answer `403` `feature_off`.
    /// - `tourTips=0`, `tourWhereToFind=0`, `tourText=Settings › Help`: the config's `tour` (absent
    ///   without them).
    /// - `browse=own` or `browse=everyone`: the value of the config's `pinsBrowse` field, the same
    ///   for store and testers' builds (default `off`; the field is always sent, as the server
    ///   does). The SDK ignores it: this only lets tests check that, whatever it says.
    /// - `names=1` (with `pins=1`): the fixture pins' comments are by someone the app identified
    ///   (`byline` `identified`, "Sam R.", as the spec's example); without it they are "A tester".
    ///   Every pin, thread and reply carries its `byline`, as the server does.
    /// - `appUpdates=person@example.com`: the app identified the person (the stub network gets a
    ///   made-up identity token, never a real one) and the config's answer to a request with it
    ///   says their updates go to that email (`updates`, `via` `app`), so Updates starts on with
    ///   its popover and pintiv's sign-in never shows.
    ///
    /// With the pins routes answered (`pins=1`), each pin also has the five reactions
    /// (`PUT`/`DELETE .../reactions/{reaction}` toggle the caller's, kept per pin; `thumbs_up` is
    /// the upvote), and replies take `multipart/form-data` with up to 3 images, answered with links
    /// on `127.0.0.1` (never loaded from anywhere: nothing leaves the device). A submission's own
    /// images come back on its thread the same way.
    /// Pass nil to go back to the real network.
    @_spi(PintivDebug)
    public static func useStubNetwork(_ script: String?) {
        PintivMain.run {
            guard let script else {
                DebugThumbnails.isOn = false
                PinImage.debugImageHost = nil
                FeedbackSession.shared.resetServicesForDebug()
                OutboxCoordinator.shared.network = { NetworkBridge.network }
                OutboxCoordinator.shared.hasWaiting = OutboxCoordinator.defaultHasWaiting
                StubConnectivity.shared.start(offline: false)
                PintivReachability.shared.overrideForDebug(offline: nil)
                return
            }
            DebugThumbnails.isOn = true
            PinImage.debugImageHost = StubPins.imageHost
            let stub = StubScript(script)
            // The stub's outbox is a folder of its own (never the real one, so nothing saved
            // against the stub is ever sent to a pintiv host, and the other way round), kept across
            // runs so a report saved in one run sends in the next. Its hashing key, likewise, is in
            // the debug store kept for the stub's outbox.
            let outboxDirectory = OutboxStore.defaultDirectory()?.deletingLastPathComponent()
                .appendingPathComponent("outbox-debug-stub", isDirectory: true)
            let network = PintivNetwork(transport: { _ in StubTransport(script: stub) },
                                        secureStore: StubSecureStore(),
                                        outboxDirectory: outboxDirectory,
                                        // Its made-up configs' Branding is never kept as the app's.
                                        keepsBranding: false)
            network.setProjectKeyProvider { PintivStore.shared.read(\.projectKey) ?? "pk_test_stub" }
            network.setBuildKindProvider { NetworkBridge.currentBuildKind }
            network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
            network.setEventSink { event in
                guard let mapped = PintivEvent(event) else { return }
                PintivMain.run { PintivStore.shared.emit(mapped) }
            }
            var policy = RetryPolicy()
            policy.maxRetries = 0
            network.retryPolicy = policy
            if stub.appUpdatesEmail != nil { network.identify(token: StubTransport.identityToken) }
            if stub.signedIn {
                network.sessions.save(StubTransport.sessionToken, projectKey: network.sessionScope(PintivStore.shared.read(\.projectKey) ?? "pk_test_stub"),
                                      epoch: network.sessions.epoch)
            }
            let session = FeedbackSession.shared
            session.servicesProvider = {
                FeedbackServices(sending: network, signIn: network, clock: network.clock, pins: network, features: network)
            }
            session.immediateDecision = { network.immediateOpenDecision() }
            session.awaitedDecision = { await network.openDecision() }
            session.freshDecision = { network.freshOpenDecision() }
            session.followOnFreshDecision = { network.freshOpenDecision(joinRunning: false) }
            network.setOutboxEventSink(OutboxEvents.sink)
            // `-pintivDebugOutboxClear YES`: a UI test starts with no saved report (debug only).
            if UserDefaults.standard.bool(forKey: "pintivDebugOutboxClear") { network.outbox?.removeAll() }
            OutboxCoordinator.shared.network = { network }
            OutboxCoordinator.shared.hasWaiting = { network.hasSavedReports }
            StubConnectivity.shared.start(offline: stub.offline)
        }
    }
}

/// `offline=1`: no connection until the app next comes to the foreground.
final class StubConnectivity: @unchecked Sendable {
    static let shared = StubConnectivity()
    private let lock = NSLock()
    private var offlineNow = false
    /// Main thread only.
    private var observer: NSObjectProtocol?

    var isOffline: Bool { lock.pintivLocked { offlineNow } }

    @MainActor
    func start(offline: Bool) {
        lock.pintivLocked { offlineNow = offline }
        PintivReachability.shared.overrideForDebug(offline: offline)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard offline else { return }
        // Back online when the app returns after it went to the background (not at launch, when
        // a scene-based app gets `willEnterForeground` too).
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StubConnectivity.shared.wentToBackground() }
        }
    }

    @MainActor
    private func wentToBackground() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StubConnectivity.shared.start(offline: false) }
        }
    }
}

extension FeedbackSession {
    func resetServicesForDebug() {
        servicesProvider = { .live }
        immediateDecision = { NetworkBridge.network.immediateOpenDecision() }
        awaitedDecision = { await NetworkBridge.network.openDecision() }
        freshDecision = FeedbackSession.liveFreshDecision
        followOnFreshDecision = FeedbackSession.liveFollowOnFreshDecision
    }
}

/// The stub's script, parsed.
struct StubScript: Sendable {
    var submissions: [Int] = [201]
    var methods: [String] = ["email", "google", "apple"]
    var scheme: String? = "pintivsample"
    var delay: TimeInterval = 0.5
    var signedIn = false
    var offline = false
    var chooses = false
    var behavior = "pick_screen"
    var board: String? = "https://127.0.0.1/ideas"
    var display: (tint: Double, border: Bool)? = (0.06, true)
    var pins = false
    var pinsOff = false
    var features: [String: String] = [:]
    var poweredBy = true
    /// The config's `branding.theme`, `accentColor` and `accentColorDark`, as given.
    var brandTheme: String?
    var accent: String?
    var accentDark: String?
    var similarFails = false
    var myFeedbackOff = false
    var myFeedbackExtras = false
    /// The config's `tour` (absent unless one of these is given).
    var tourTips: Bool?
    var tourWhereToFind: Bool?
    var tourText: String?
    /// The config's `pinsBrowse` for both builds: `off`, `own` or `everyone`. The SDK ignores it.
    var pinsBrowse = "off"
    /// The fixture pins' authors are people the app identified.
    var names = false
    /// The config's `updates` email (`via` `app`), sent to a request with the identity token.
    var appUpdatesEmail: String?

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
            case "offline":
                offline = parts[1] == "1"
            case "signedIn":
                signedIn = parts[1] == "1"
            case "entry":
                chooses = parts[1] == "choose"
            case "behavior":
                behavior = String(parts[1].prefix(20))
            case "display":
                let values = parts[1].split(separator: ",")
                if values.count == 2, let tint = Double(values[0]), tint.isFinite {
                    display = (min(1, max(0, tint)), values[1] == "1")
                } else {
                    display = nil
                }
            case "pins":
                pins = parts[1] == "1"
            case "pinsOff":
                pinsOff = parts[1] == "1"
            case "features":
                let names = ["drawing", "similar", "myFeedback", "screenshotPrompt", "shake"]
                for entry in parts[1].split(separator: ",").prefix(10) {
                    let pieces = entry.split(separator: ":").map(String.init)
                    let level = pieces.count == 2 && pieces[1] == "testers" ? "testers" : "everyone"
                    if pieces.first == "all" {
                        for name in names { features[name] = level }
                    } else if let name = pieces.first, names.contains(name) {
                        features[name] = level
                    }
                }
            case "poweredBy":
                poweredBy = parts[1] != "0"
            case "brandTheme":
                brandTheme = String(parts[1].prefix(20))
            case "accent":
                accent = parts[1].isEmpty ? nil : String(parts[1].prefix(20))
            case "accentDark":
                accentDark = parts[1].isEmpty ? nil : String(parts[1].prefix(20))
            case "similarFails":
                similarFails = parts[1] == "1"
            case "myFeedbackOff":
                myFeedbackOff = parts[1] == "1"
            case "myFeedbackExtras":
                myFeedbackExtras = parts[1] == "1"
            case "board":
                board = parts[1].isEmpty ? nil : String(parts[1].prefix(2048))
            case "tourTips":
                tourTips = parts[1] != "0"
            case "tourWhereToFind":
                tourWhereToFind = parts[1] != "0"
            case "browse":
                pinsBrowse = ["own", "everyone"].contains(parts[1]) ? String(parts[1]) : "off"
            case "tourText":
                tourText = parts[1].isEmpty ? nil : String(parts[1].prefix(200))
            case "names":
                names = parts[1] == "1"
            case "appUpdates":
                appUpdatesEmail = parts[1].isEmpty ? nil : String(parts[1].prefix(320))
            default:
                continue
            }
        }
    }
}

/// Answers the SDK's requests in process, from the script. Records nothing but counts.
final class StubTransport: HTTPTransporting, @unchecked Sendable {
    static let sessionToken = "pses_" + String(repeating: "s", count: 43)
    /// `appUpdates=`: a made-up identity token (`{"alg":"none"}`, `{"sub":"stub-person"}`, no
    /// signature anyone checks), so the stub network has an identified person.
    static let identityToken = "eyJhbGciOiJub25lIn0.eyJzdWIiOiJzdHViLXBlcnNvbiJ9.c3R1Yg"

    private let script: StubScript
    private let lock = NSLock()
    private var submissionCount = 0
    private var idempotencyKeys: [String] = []
    private let pinsStub: StubPins
    private let featuresStub: StubFeatures

    init(script: StubScript) {
        self.script = script
        pinsStub = StubPins(names: script.names)
        featuresStub = StubFeatures(similarFails: script.similarFails, myFeedbackOff: script.myFeedbackOff,
                                    myFeedbackExtras: script.myFeedbackExtras)
    }

    /// The idempotency keys seen, in order (for the stub's own checks).
    var keysForDebug: [String] { lock.pintivLocked { idempotencyKeys } }

    func send(_ request: APIRequest) async -> Result<HTTPResponse, TransportFailure> {
        let json = ["Content-Type": "application/json"]
        switch (request.method, request.path) {
        case (.get, "/v1/sdk/config"):
            var signIn: [String: Any] = ["methods": script.methods]
            if let scheme = script.scheme { signIn["callbackScheme"] = scheme }
            var config: [String: Any] = [
                "enabled": true, "excludedScreenIds": [String](), "cacheSeconds": 600, "signIn": signIn,
                "upload": ["maxBytes": 5_242_880, "allowedTypes": ["image/jpeg", "image/png"]],
            ]
            if let display = script.display {
                config["display"] = ["tint": display.tint, "border": display.border]
            }
            // `entry` is always sent, as the server does: capture unless the chooser is on.
            config["entry"] = ["mode": "capture", "options": [Any]()]
            if script.chooses {
                var options: [[String: Any]] = [["kind": "capture", "behavior": script.behavior]]
                if let board = script.board { options.append(["kind": "link", "url": board, "icon": "ideas"]) }
                config["entry"] = ["mode": "choose", "options": options]
            }
            var features: [String: Any] = script.features
            if script.pins { features["pins"] = "everyone" }
            if !features.isEmpty { config["features"] = features }
            if script.pins || !script.features.isEmpty { config["statuses"] = StubPins.statuses }
            if script.brandTheme != nil || script.accent != nil || script.accentDark != nil {
                config["branding"] = ["theme": script.brandTheme ?? "auto", "accentColor": script.accent ?? NSNull(),
                                      "accentColorDark": script.accentDark ?? NSNull(), "logoUrl": NSNull(),
                                      "poweredBy": script.poweredBy] as [String: Any]
            } else if !script.poweredBy {
                config["branding"] = ["poweredBy": false]
            }
            config["pinsBrowse"] = ["builds": script.pinsBrowse, "testers": script.pinsBrowse]
            // As the server: the person's updates only in an answer to their identity token.
            if let email = script.appUpdatesEmail, request.headers["Authorization"] != nil {
                config["updates"] = ["via": "app", "email": email]
            }
            if script.tourTips != nil || script.tourWhereToFind != nil || script.tourText != nil {
                var tour: [String: Any] = [:]
                if let tips = script.tourTips { tour["tips"] = tips }
                if let whereToFind = script.tourWhereToFind { tour["whereToFind"] = whereToFind }
                if let text = script.tourText { tour["whereToFindText"] = text }
                config["tour"] = tour
            }
            let body = (try? JSONSerialization.data(withJSONObject: config)) ?? Data()
            return .success(HTTPResponse(status: 200, headers: json, body: body))
        case (.post, "/v1/submissions") where StubConnectivity.shared.isOffline,
             (_, _) where StubConnectivity.shared.isOffline && StubFeatures.handles(request):
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .failure(.network)
        case (_, _) where !script.features.isEmpty && StubFeatures.handles(request):
            try? await Task.sleep(nanoseconds: 150_000_000)
            return .success(featuresStub.answer(request))
        case (_, let path) where script.pins && (path == "/v1/sdk/pins" || path.hasPrefix("/v1/sdk/feedback/")):
            try? await Task.sleep(nanoseconds: 150_000_000)
            if script.pinsOff { return .success(StubPins.featureOff) }
            return .success(pinsStub.answer(request))
        case (.post, "/v1/submissions"):
            let status: Int = lock.pintivLocked {
                let index = min(submissionCount, script.submissions.count - 1)
                submissionCount += 1
                if let key = request.headers["Idempotency-Key"] { idempotencyKeys.append(key) }
                return script.submissions[max(0, index)]
            }
            if script.delay > 0 { try? await Task.sleep(nanoseconds: UInt64(script.delay * 1_000_000_000)) }
            if script.pins, (200..<300).contains(status) { pinsStub.remember(request) }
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
/// The stub's secure store: in memory (a session lasts one run), except the outbox's hashing
/// key, kept in the app's user defaults (debug builds only) so a report the stub saved in one run
/// is still the same user's in the next.
final class StubSecureStore: SecureStoring, @unchecked Sendable {
    private let memory = InMemorySecureStoreForDebug()
    private static let defaultsKey = "pintivDebugStubOutboxKey"

    func read(account: String) -> String? {
        account == PintivNetwork.outboxKeyAccountForDebug
            ? UserDefaults.standard.string(forKey: Self.defaultsKey) : memory.read(account: account)
    }

    func write(_ value: String, account: String) -> Bool {
        guard account == PintivNetwork.outboxKeyAccountForDebug else { return memory.write(value, account: account) }
        UserDefaults.standard.set(value, forKey: Self.defaultsKey)
        return true
    }

    func delete(account: String) -> Bool {
        guard account == PintivNetwork.outboxKeyAccountForDebug else { return memory.delete(account: account) }
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        return true
    }

    func deleteAll(prefix: String) {
        memory.deleteAll(prefix: prefix)
    }
}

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
/// The pins routes, answered in memory for the debug stub (`pins=1`): five fixture pins on every
/// screen, and the pins sent from this run as `mine`. Bounded: 20 screens, 50 own pins, 100
/// replies a thread. Filters as the spec says a server does.
final class StubPins: @unchecked Sendable {
    struct Pin {
        var id: String
        var screen: String
        var number: Int
        var x: Double
        var y: Double
        var statusId: String?
        var type: FeedbackType?
        var version: String
        var createdAt: Date
        var mine: Bool
        var upvotes: Int
        var upvoted: Bool
        var comment: String
        var author: PinAuthor
        /// `names=1`: the identified author's name, as the server would show it.
        var identifiedName: String? = nil
        var anchor: PinAnchor?
        var replies: [PinReply]
        /// The other reactions' counts (`thumbs_up` is `upvotes`), and the caller's own.
        var reactionCounts: [PinReactionKey: Int] = [:]
        var reacted: Set<PinReactionKey> = []
        /// The comment's own images (a submission's `image` parts), as links on the stub's host.
        var images: [PinImage] = []
    }

    static let statuses: [[String: Any]] = [
        ["id": "open", "name": "Open", "color": "#2504FD", "group": "open"],
        ["id": "planned", "name": "Planned", "color": "#1E9E5A", "group": "planned"],
        ["id": "fixed", "name": "Fixed", "color": "#8A8A8E", "group": "done"],
    ]
    static let maxScreens = 20
    static let maxMine = 50
    /// Where the stub's image links point (the device itself; nothing is served there).
    static let imageHost = "127.0.0.1"

    private let lock = NSLock()
    /// Every screen's pins (fixtures first, then own ones), by screen name.
    private var screens: [String: [Pin]] = [:]
    private var screenOrder: [String] = []
    private var mineOrder: [String] = []
    private var rememberedKeys: Set<String> = []
    private let now: () -> Date
    private let currentVersion: String
    /// `names=1`: the fixtures' comments are by someone the app identified.
    private let names: Bool
    /// The identified author of the fixtures (`names=1`): the spec's own example.
    static let identifiedName = "Sam R."

    init(now: @escaping () -> Date = Date.init,
         currentVersion: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0",
         names: Bool = false) {
        self.names = names
        self.now = now
        self.currentVersion = currentVersion.isEmpty ? "1.0" : String(currentVersion.prefix(64))
    }

    // MARK: Answers

    func answer(_ request: APIRequest) -> HTTPResponse {
        let parts = request.path.split(separator: "/").map(String.init)
        switch (request.method, parts.count) {
        case (.get, 3) where request.path == "/v1/sdk/pins":
            return list(request.query)
        case (.get, 5) where parts[4] == "thread":
            return lock.pintivLocked { pinLocked(parts[3]) }.map { Self.ok(threadJSON($0)) } ?? Self.notFound
        case (.post, 5) where parts[4] == "replies":
            return reply(id: parts[3], request: request)
        case (.put, 5) where parts[4] == "upvote", (.delete, 5) where parts[4] == "upvote":
            return upvote(id: parts[3], on: request.method == .put)
        case (.put, 6) where parts[4] == "reactions", (.delete, 6) where parts[4] == "reactions":
            guard let key = PinReactionKey(rawValue: parts[5]) else { return Self.badRequest }
            return react(id: parts[3], key: key, on: request.method == .put)
        default:
            return Self.notFound
        }
    }

    private func list(_ query: [APIRequest.QueryItem]) -> HTTPResponse {
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        func values(_ name: String) -> Set<String> {
            Set((value(name) ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty })
        }
        guard let screen = value("screen"), !screen.isEmpty else { return Self.badRequest }
        let mineOnly = value("scope") == "mine"
        let versions = values("versions"), statuses = values("status"), types = values("type")
        let maxAge: TimeInterval? = value("since") == "7d" ? 7 * 86_400 : value("since") == "30d" ? 30 * 86_400 : nil
        let current = now()
        let (all, shown): ([Pin], [Pin]) = lock.pintivLocked {
            let pins = pinsLocked(screen: screen)
            let shown = pins.filter { pin in
                (!mineOnly || pin.mine)
                    && (versions.isEmpty || versions.contains(pin.version))
                    && (statuses.isEmpty || pin.statusId.map(statuses.contains) == true)
                    && (types.isEmpty || pin.type.map { types.contains($0.rawValue) } == true)
                    && (maxAge.map { current.timeIntervalSince(pin.createdAt) <= $0 } ?? true)
            }
            return (pins, shown)
        }
        var seen = Set<String>()
        let seenVersions = all.sorted { $0.createdAt > $1.createdAt }.map(\.version).filter { seen.insert($0).inserted }
        return Self.ok(["pins": shown.map(pinJSON), "versions": seenVersions])
    }

    private func reply(id: String, request: APIRequest) -> HTTPResponse {
        guard let body = request.body else { return Self.badRequest }
        var text: String?
        var images: [PinImage] = []
        if let boundary = Self.boundary(request) {
            // `multipart/form-data`: one `text` part and up to 3 `image` parts.
            let parts = Multipart.parse(body, boundary: boundary)
            text = parts.first { $0.name == "text" }.map { String(decoding: $0.data, as: UTF8.self) }
            let imageParts = parts.filter { $0.name == "image" }
            guard imageParts.count <= APIRequests.maxImages else { return Self.tooManyImages }
            for part in imageParts {
                guard part.data.count <= APIRequests.maxImageBytes else { return Self.imageTooLarge }
                guard ImageSignature.contentType(of: part.data) != nil else { return Self.unsupported }
                images.append(Self.image(for: part.data))
            }
        } else {
            text = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["text"] as? String
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.unicodeScalars.count <= PinThread.maxReplyLength else { return Self.badRequest }
        let reply = PinReply(id: UUID().uuidString.lowercased(), author: .you, text: text, createdAt: now(), images: images)
        let found: Bool = lock.pintivLocked {
            updateLocked(id) { pin in
                pin.replies.append(reply)
                if pin.replies.count > PinThread.maxReplies { pin.replies.removeFirst(pin.replies.count - PinThread.maxReplies) }
            }
        }
        return found ? Self.ok(replyJSON(reply), status: 201) : Self.notFound
    }

    private func upvote(id: String, on: Bool) -> HTTPResponse {
        let state: UpvoteState? = lock.pintivLocked {
            var state: UpvoteState?
            _ = updateLocked(id) { pin in
                if pin.upvoted != on {
                    pin.upvoted = on
                    pin.upvotes = max(0, pin.upvotes + (on ? 1 : -1))
                }
                state = UpvoteState(upvotes: pin.upvotes, upvoted: pin.upvoted)
            }
            return state
        }
        guard let state else { return Self.notFound }
        return Self.ok(["upvotes": state.upvotes, "upvoted": state.upvoted])
    }

    /// A reaction on or off (idempotent); `thumbs_up` is the upvote.
    private func react(id: String, key: PinReactionKey, on: Bool) -> HTTPResponse {
        let pin: Pin? = lock.pintivLocked {
            var changed: Pin?
            _ = updateLocked(id) { pin in
                if key == .thumbsUp {
                    if pin.upvoted != on {
                        pin.upvoted = on
                        pin.upvotes = max(0, pin.upvotes + (on ? 1 : -1))
                    }
                } else if pin.reacted.contains(key) != on {
                    if on { pin.reacted.insert(key) } else { pin.reacted.remove(key) }
                    pin.reactionCounts[key] = max(0, (pin.reactionCounts[key] ?? 0) + (on ? 1 : -1))
                }
                changed = pin
            }
            return changed
        }
        guard let pin else { return Self.notFound }
        return Self.ok(["reactions": reactionsJSON(pin), "upvotes": pin.upvotes, "upvoted": pin.upvoted])
    }

    // MARK: Submissions with a pin

    /// Keeps a submission sent with a pin as one of `mine` on its screen (once per idempotency key).
    /// Its `image` parts (up to 3, any other part ignored) come back on its thread; `type` may be
    /// missing or null.
    func remember(_ request: APIRequest) {
        guard let boundary = Self.boundary(request), let body = request.body else { return }
        let parts = Multipart.parse(body, boundary: boundary)
        let images = parts.filter { $0.name == "image" && ImageSignature.contentType(of: $0.data) != nil }
            .prefix(APIRequests.maxImages).map { Self.image(for: $0.data) }
        guard let metaPart = parts.first(where: { $0.name == "meta" }),
              let meta = (try? JSONSerialization.jsonObject(with: metaPart.data)) as? [String: Any],
              let annotation = meta["annotation"] as? [String: Any],
              let x = (annotation["x"] as? NSNumber)?.doubleValue, let y = (annotation["y"] as? NSNumber)?.doubleValue,
              let screen = meta["screenId"] as? String, !screen.isEmpty else { return }
        let key = request.headers["Idempotency-Key"] ?? UUID().uuidString
        let comment = DeviceInfo.prefix(meta["comment"] as? String ?? "", scalars: 5000)
        let version = (meta["appVersion"] as? String).map { String($0.prefix(64)) } ?? currentVersion
        lock.pintivLocked {
            guard !rememberedKeys.contains(key) else { return }
            rememberedKeys.insert(key)
            var pins = pinsLocked(screen: screen)
            let pin = Pin(id: UUID().uuidString.lowercased(), screen: screen, number: (pins.map(\.number).max() ?? 0) + 1,
                          x: min(1, max(0, x)), y: min(1, max(0, y)), statusId: "open",
                          type: (meta["type"] as? String).flatMap(FeedbackType.init(rawValue:)), version: version,
                          createdAt: now(), mine: true, upvotes: 0, upvoted: false, comment: comment, author: .you,
                          anchor: PinAnchor.parse(meta["anchor"]), replies: [], images: Array(images))
            pins.append(pin)
            screens[screen] = pins
            mineOrder.append(pin.id)
            if mineOrder.count > Self.maxMine {
                let dropped = mineOrder.removeFirst()
                for (name, list) in screens { screens[name] = list.filter { $0.id != dropped } }
            }
        }
    }

    // MARK: Store (call with the lock held)

    private func pinsLocked(screen: String) -> [Pin] {
        if let pins = screens[screen] { return pins }
        let pins = fixtures(screen: screen)
        screens[screen] = pins
        screenOrder.append(screen)
        if screenOrder.count > Self.maxScreens {
            let dropped = screenOrder.removeFirst()
            screens[dropped] = nil
        }
        return pins
    }

    private func pinLocked(_ id: String) -> Pin? {
        for pins in screens.values { if let pin = pins.first(where: { $0.id == id }) { return pin } }
        return nil
    }

    private func updateLocked(_ id: String, _ change: (inout Pin) -> Void) -> Bool {
        for (screen, pins) in screens {
            guard let index = pins.firstIndex(where: { $0.id == id }) else { continue }
            var list = pins
            change(&list[index])
            screens[screen] = list
            return true
        }
        return false
    }

    // MARK: Fixtures

    /// Up to three versions older than `version` (`2.4.1` → `2.4.0`, `2.3.9`, `2.3.8`).
    static func olderVersions(than version: String) -> [String] {
        var parts = version.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count == version.split(separator: ".").count else { return ["0.9", "0.8", "0.7"] }
        var older: [String] = []
        while older.count < 3, let index = parts.lastIndex(where: { $0 > 0 }) {
            parts[index] -= 1
            for later in parts.indices where later > index { parts[later] = 9 }
            older.append(parts.map(String.init).joined(separator: "."))
        }
        return older.isEmpty ? ["0.9", "0.8", "0.7"] : older
    }

    /// A stable UUID for a screen's fixture pin or reply.
    static func fixtureId(screen: String, index: Int) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in screen.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return String(format: "%08x-0000-4000-8000-%012lx", hash, index)
    }

    private func fixtures(screen: String) -> [Pin] {
        let older = Self.olderVersions(than: currentVersion)
        let versions = [currentVersion, currentVersion] + older + Array(repeating: older.last ?? currentVersion, count: 3)
        let day: TimeInterval = 86_400
        let current = now()
        let samples: [(Double, Double, String, FeedbackType, Double, Int, String)] = [
            (0.26, 0.22, "open", .problem, 1, 3, "The heading on this screen is cut off when the text is large."),
            (0.72, 0.34, "planned", .idea, 3, 7, "It would help to have a way to sort this list."),
            (0.42, 0.56, "fixed", .problem, 12, 1, "This button didn't respond on the first tap."),
            (0.78, 0.71, "open", .idea, 45, 0, "A short hint here would make the next step clearer."),
            (0.50, 0.93, "planned", .problem, 100, 2, "The spacing at the bottom of the screen looks uneven."),
        ]
        return samples.enumerated().map { index, sample in
            let (x, y, status, type, age, upvotes, comment) = sample
            var replies: [PinReply] = []
            if index % 2 == 0 {
                replies.append(PinReply(id: Self.fixtureId(screen: screen, index: 100 + index), author: .tester,
                                        text: "I see this too.", createdAt: current.addingTimeInterval(-age * day + 3600)))
            }
            if index < 3 {
                replies.append(PinReply(id: Self.fixtureId(screen: screen, index: 200 + index), author: .team,
                                        text: "Thanks, we're looking into it.",
                                        createdAt: current.addingTimeInterval(-age * day + 7200)))
            }
            return Pin(id: Self.fixtureId(screen: screen, index: index + 1), screen: screen, number: index + 1, x: x, y: y,
                       statusId: status, type: type, version: versions[index], createdAt: current.addingTimeInterval(-age * day),
                       mine: false, upvotes: upvotes, upvoted: false, comment: comment, author: .tester,
                       identifiedName: names ? Self.identifiedName : nil, anchor: nil,
                       replies: replies, reactionCounts: [.eyes: index % 3, .heart: (index + 1) % 4, .tada: index == 1 ? 2 : 0])
        }
    }

    // MARK: JSON

    private static let dates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private func pinJSON(_ pin: Pin) -> [String: Any] {
        var object: [String: Any] = [
            "id": pin.id, "number": pin.number, "x": pin.x, "y": pin.y,
            "statusId": pin.statusId ?? NSNull(), "type": pin.type?.rawValue ?? NSNull(), "version": pin.version,
            "upvotes": pin.upvotes, "replies": pin.replies.count, "mine": pin.mine, "upvoted": pin.upvoted,
            "preview": DeviceInfo.prefix(pin.comment, scalars: PinSummary.maxPreviewLength),
            "reactions": reactionsJSON(pin), "editedAt": NSNull(), "byline": Self.bylineJSON(pin),
        ]
        if let anchor = pin.anchor { object["anchor"] = anchor.jsonObject() }
        return object
    }

    /// The comment's `byline`, as the server shows it to the caller.
    static func bylineJSON(_ pin: Pin) -> [String: Any] {
        if let name = pin.identifiedName, pin.author == .tester {
            return ["kind": "identified", "name": name, "initial": String(name.prefix(1)).uppercased()]
        }
        return bylineJSON(pin.author, reply: false)
    }

    /// The `byline` of a role: "You", "A tester" (a reply's: "Another tester") or "The team".
    static func bylineJSON(_ author: PinAuthor, reply: Bool) -> [String: Any] {
        switch author {
        case .you: return ["kind": "you", "name": "You", "initial": "Y"]
        case .team: return ["kind": "team", "name": "The team", "initial": "T"]
        case .tester: return ["kind": "tester", "name": reply ? "Another tester" : "A tester", "initial": "A"]
        }
    }

    private func threadJSON(_ pin: Pin) -> [String: Any] {
        var object: [String: Any] = [
            "id": pin.id, "author": pin.author.rawValue, "comment": pin.comment,
            "statusId": pin.statusId ?? NSNull(), "type": pin.type?.rawValue ?? NSNull(), "version": pin.version,
            "createdAt": Self.dates.string(from: pin.createdAt), "upvotes": pin.upvotes, "upvoted": pin.upvoted,
            "reactions": reactionsJSON(pin), "editedAt": NSNull(),
            "replies": pin.replies.map(replyJSON), "byline": Self.bylineJSON(pin),
        ]
        // Images reach their author only.
        if pin.author == .you { object["images"] = pin.images.map(Self.imageJSON) }
        return object
    }

    private func replyJSON(_ reply: PinReply) -> [String: Any] {
        var object: [String: Any] = ["id": reply.id, "author": reply.author.rawValue, "text": reply.text,
                                     "createdAt": Self.dates.string(from: reply.createdAt ?? now()), "editedAt": NSNull(),
                                     "byline": Self.bylineJSON(reply.author, reply: true)]
        if reply.author == .you { object["images"] = reply.images.map(Self.imageJSON) }
        return object
    }

    /// The five reactions, in the spec's order; `thumbs_up` is the upvote.
    private func reactionsJSON(_ pin: Pin) -> [[String: Any]] {
        PinReactionKey.allCases.map { key in
            let count = key == .thumbsUp ? pin.upvotes : pin.reactionCounts[key] ?? 0
            let reacted = key == .thumbsUp ? pin.upvoted : pin.reacted.contains(key)
            return ["reaction": key.rawValue, "emoji": key.emoji, "count": count, "reacted": reacted]
        }
    }

    private static func imageJSON(_ image: PinImage) -> [String: Any] {
        ["id": image.id, "url": image.url.absoluteString, "width": image.width, "height": image.height]
    }

    /// A stub link for an uploaded image, with its size read from its header (nothing decoded):
    /// at most 2,048 pixels on its long side, as the server would store it.
    static func image(for data: Data) -> PinImage {
        let id = UUID().uuidString.lowercased()
        var width = 1536, height = 2048
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           pixelWidth > 0, pixelHeight > 0 {
            let scale = min(1, 2048 / Double(max(pixelWidth, pixelHeight)))
            width = max(1, min(2048, Int((Double(pixelWidth) * scale).rounded())))
            height = max(1, min(2048, Int((Double(pixelHeight) * scale).rounded())))
        }
        let url = URL(string: "http://\(imageHost)/v1/sdk/me/images/\(id)?token=stub") ?? URL(fileURLWithPath: "/")
        return PinImage(id: id, url: url, width: width, height: height)
    }

    /// A multipart request's boundary (nil for any other body).
    static func boundary(_ request: APIRequest) -> String? {
        guard let contentType = request.headers["Content-Type"], contentType.hasPrefix("multipart/form-data"),
              let range = contentType.range(of: "boundary=") else { return nil }
        return String(contentType[range.upperBound...])
    }

    private static let json = ["Content-Type": "application/json"]

    private static func ok(_ object: [String: Any], status: Int = 200) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: json, body: body)
    }

    private static let notFound = HTTPResponse(status: 404, headers: json,
                                               body: Data(#"{"error":{"code":"not_found","message":"stub"}}"#.utf8))
    /// The pins routes' answer when the server doesn't serve pins to this build (`pinsOff=1`).
    static let featureOff = HTTPResponse(status: 403, headers: json,
                                         body: Data(#"{"error":{"code":"feature_off","message":"stub"}}"#.utf8))
    private static let tooManyImages = HTTPResponse(status: 400, headers: json,
                                                    body: Data(#"{"error":{"code":"too_many_images","message":"stub"}}"#.utf8))
    private static let imageTooLarge = HTTPResponse(status: 413, headers: json,
                                                    body: Data(#"{"error":{"code":"image_too_large","message":"stub"}}"#.utf8))
    private static let unsupported = HTTPResponse(status: 415, headers: json,
                                                  body: Data(#"{"error":{"code":"unsupported_media_type","message":"stub"}}"#.utf8))
    private static let badRequest = HTTPResponse(status: 400, headers: json,
                                                 body: Data(#"{"error":{"code":"invalid_request","message":"stub"}}"#.utf8))
}
#endif
