import Foundation

// App Review: tester builds save each screen once per build, masked, and which tap led to the
// next screen. This file is the network side: the config's answer, the app's build, the two capture routes and the small
// outbox of screens that couldn't be sent. No UI; FeedbackUI decides when to capture.

/// `GET /v1/sdk/config`'s `reviewBuild` (`SdkReviewBuild`): whether this build saves its screens,
/// the caps, and the screens the team asked testers to open. Absent or malformed: `.off`.
package struct BuildReviewConfig: Sendable, Equatable {
    package var capture: Bool
    /// The longest edge, in pixels, a screen's image is scaled to (at most 1,600).
    package var maxImageEdge: Int
    /// The most screens one build stores (400).
    package var maxScreensPerBuild: Int
    /// The screen keys the team asked this build's testers to open (data only: the SDK shows
    /// nothing for them yet).
    package var openRequests: [String]

    package static let defaultMaxImageEdge = 1600
    package static let defaultMaxScreensPerBuild = 400
    package static let maxOpenRequests = 100

    package static let off = BuildReviewConfig(capture: false, maxImageEdge: defaultMaxImageEdge,
                                               maxScreensPerBuild: defaultMaxScreensPerBuild, openRequests: [])

    package init(capture: Bool, maxImageEdge: Int = BuildReviewConfig.defaultMaxImageEdge,
                 maxScreensPerBuild: Int = BuildReviewConfig.defaultMaxScreensPerBuild, openRequests: [String] = []) {
        self.capture = capture
        self.maxImageEdge = min(BuildReviewConfig.defaultMaxImageEdge, max(64, maxImageEdge))
        self.maxScreensPerBuild = min(BuildReviewConfig.defaultMaxScreensPerBuild, max(1, maxScreensPerBuild))
        self.openRequests = Array(openRequests.prefix(BuildReviewConfig.maxOpenRequests))
    }

    /// Reads `reviewBuild` leniently, but never turns capture on unless the answer says exactly
    /// `capture: true`: anything else (absent, not an object, not a boolean) is `.off`.
    package static func parse(_ value: Any?) -> BuildReviewConfig {
        guard let object = value as? [String: Any], let capture = object["capture"] as? Bool,
              // `as? Bool` also takes JSON's 1 (an NSNumber): only a real boolean counts.
              (object["capture"] as? NSNumber).map(BuildReviewConfig.isBoolean) ?? false else { return .off }
        let edge = (object["maxImageEdge"] as? Int) ?? defaultMaxImageEdge
        let screens = (object["maxScreensPerBuild"] as? Int) ?? defaultMaxScreensPerBuild
        var keys: [String] = []
        if let list = object["openRequests"] as? [Any] {
            var seen = Set<String>()
            for case let key as String in list where BuildReviewKey.isValid(key) && seen.insert(key).inserted {
                keys.append(key)
                if keys.count == maxOpenRequests { break }
            }
        }
        return BuildReviewConfig(capture: capture, maxImageEdge: edge, maxScreensPerBuild: screens,
                                 openRequests: capture ? keys : [])
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

/// A screen key (`ReviewBuildScreenKey`): 1 to 200 characters, no control characters. The key
/// is the app's own identifier for the screen (`Pintiv.screen`, else the view controller's class
/// name), never text read from the screen.
package enum BuildReviewKey {
    package static let maxLength = 200

    package static func isValid(_ key: String) -> Bool {
        let count = key.count
        guard count >= 1, count <= maxLength else { return false }
        return !key.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// The key as the server takes it: control characters removed, cut to 200 characters. Nil
    /// when nothing is left.
    package static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let scalars = raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
        let cleaned = String(String.UnicodeScalarView(scalars).prefix(maxLength))
        return isValid(cleaned) ? cleaned : nil
    }
}

/// The host app's version and build number (`CFBundleShortVersionString`, `CFBundleVersion`), as
/// `X-Pintiv-App-Version` and `X-Pintiv-App-Build` send them: only when each matches the spec's
/// pattern (`^[0-9A-Za-z][0-9A-Za-z._+() -]{0,63}$`); otherwise nil and the header is left out
/// (the server then never turns capture on).
package struct AppBuild: Sendable, Equatable {
    package var version: String
    package var buildNumber: String

    package static let versionHeader = "X-Pintiv-App-Version"
    package static let buildHeader = "X-Pintiv-App-Build"

    package init?(version: String?, buildNumber: String?) {
        guard let version = version.flatMap(AppBuild.valid), let buildNumber = buildNumber.flatMap(AppBuild.valid) else {
            return nil
        }
        self.version = version
        self.buildNumber = buildNumber
    }

    /// The running app's, read once (`Bundle` is safe off the main thread).
    package static let current = AppBuild(
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        buildNumber: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)

    package static func valid(_ value: String) -> String? {
        let scalars = Array(value.unicodeScalars)
        guard (1...64).contains(scalars.count), let first = scalars.first, isAlphanumeric(first) else { return nil }
        let allowed = scalars.allSatisfy { scalar in
            isAlphanumeric(scalar) || "._+() -".unicodeScalars.contains(scalar)
        }
        return allowed ? value : nil
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar) || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }
}

/// The build a capture comes from (`ReviewBuildRef`).
package struct BuildReviewRef: Sendable, Equatable, Hashable {
    package var platform = "ios"
    package var version: String
    package var buildNumber: String
    package var channel: String

    package init(app: AppBuild, kind: BuildKind) {
        version = app.version
        buildNumber = app.buildNumber
        channel = kind.rawValue
    }

    package var json: [String: Any] {
        ["platform": platform, "version": version, "buildNumber": buildNumber, "channel": channel]
    }

    /// The ref as its synthesized `Decodable` read it (`json`'s four fields, every one required).
    init(stored json: inout StoredJSONReader) {
        version = json.string("version")
        buildNumber = json.string("buildNumber")
        channel = json.string("channel")
        platform = json.string("platform")
    }
}

/// One tap that led from a screen to the next: the screen reached and the area tapped, as
/// fractions of the screen (`ReviewBuildArea`).
package struct BuildReviewTap: Sendable, Equatable {
    package var toScreenKey: String
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(toScreenKey: String, x: Double, y: Double, width: Double, height: Double) {
        self.toScreenKey = toScreenKey
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    package var json: [String: Any] {
        ["toScreenKey": toScreenKey,
         "area": ["x": x, "y": y, "width": width, "height": height]]
    }
}

/// The answer to a screen (`ReviewBuildScreenResult`).
package enum BuildReviewScreenStatus: String, Sendable, Equatable {
    case stored
    case exists
    case imageNeeded = "image_needed"

    static func parse(_ response: HTTPResponse) -> BuildReviewScreenStatus? {
        guard response.status == 200 || response.status == 201, response.body.count <= HTTPTransport.maxResponseBytes,
              let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let status = (object["status"] as? String).flatMap(BuildReviewScreenStatus.init(rawValue:)) else {
            return nil
        }
        return status
    }
}

/// How a capture request ended, as the recorder needs it.
package enum BuildReviewFailure: Error, Sendable, Equatable {
    /// No connection, or a timeout: worth keeping and trying later.
    case offline
    /// `429` or `5xx`: try later (`retryAfter` seconds when the server said).
    case retryLater(retryAfter: TimeInterval?)
    /// `403`: the gates refused (off, plan, archived, not a tester build). Stop for this launch.
    case refused(code: String?)
    /// `413` `review_build_limit` or another limit: this screen (or this build) can't be stored.
    case limit
    /// `401`: the identity token was refused. Kept, and tried again later.
    case unauthorized
    /// `409` `screen_not_saved` (taps).
    case screenNotSaved
    /// Any other answer, or a request the SDK couldn't build.
    case failed
}

extension APIRequests {
    /// `X-Pintiv-App-Version` and `X-Pintiv-App-Build`, when the app's are valid.
    @inline(never)
    static func appBuildHeaders(_ app: AppBuild?) -> [String: String] {
        guard let app else { return [:] }
        return [AppBuild.versionHeader: app.version, AppBuild.buildHeader: app.buildNumber]
    }

    /// The capture routes' headers: the key, the install, `X-Pintiv-Build` and the identity token
    /// when the app gave one (the server counts testers by it).
    @inline(never)
    static func buildReviewHeaders(_ credentials: RequestCredentials, channel: String) -> [String: String] {
        var headers = [
            "X-Project-Key": credentials.projectKey,
            "X-Install-Id": credentials.installId,
            "Accept": jsonType,
            BuildKind.headerName: channel,
        ]
        if let token = credentials.identityToken { headers["Authorization"] = "Bearer \(token)" }
        return headers
    }

    /// `POST /v1/sdk/review-build/screens`: `meta` (the build and the key) and, when the server
    /// asked for it, the masked JPEG (`image`). Never over a network in Low Data Mode. Nil when
    /// the key isn't valid, the image isn't a JPEG, or `meta` would be over 4 KB.
    package static func buildReviewScreen(_ credentials: RequestCredentials, ref: BuildReviewRef, screenKey: String,
                                          image: Data?, boundary: String = Multipart.makeBoundary()) -> APIRequest? {
        guard BuildReviewKey.isValid(screenKey),
              let meta = try? JSONSerialization.data(withJSONObject: ["build": ref.json, "screenKey": screenKey],
                                                     options: [.sortedKeys]),
              meta.count <= 4096 else { return nil }
        var parts = [Multipart.Part(name: "meta", fileName: nil, contentType: jsonType, data: meta)]
        if let image {
            guard ImageSignature.screenshotType(of: image) == "image/jpeg" else { return nil }
            parts.append(Multipart.Part(name: "image", fileName: "screen.jpg", contentType: "image/jpeg", data: image))
        }
        var headers = buildReviewHeaders(credentials, channel: ref.channel)
        headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
        var request = APIRequest(operationId: "postSdkReviewBuildScreen", method: .post,
                                 path: "/v1/sdk/review-build/screens", headers: headers,
                                 body: Multipart.body(parts, boundary: boundary), base: credentials.base)
        request.allowsConstrainedNetworkAccess = false
        return request
    }

    /// `POST /v1/sdk/review-build/taps`: 1 to 20 taps from one stored screen. Never over a
    /// network in Low Data Mode. Nil for no taps, over 20, or a key or area the spec refuses.
    package static func buildReviewTaps(_ credentials: RequestCredentials, ref: BuildReviewRef, fromScreenKey: String,
                                        taps: [BuildReviewTap]) -> APIRequest? {
        guard BuildReviewKey.isValid(fromScreenKey), (1...20).contains(taps.count),
              taps.allSatisfy({ BuildReviewKey.isValid($0.toScreenKey) && BuildReviewArea.isValid($0) }) else { return nil }
        let body: [String: Any] = ["build": ref.json, "fromScreenKey": fromScreenKey, "taps": taps.map(\.json)]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              data.count <= 16 * 1024 else { return nil }
        var headers = buildReviewHeaders(credentials, channel: ref.channel)
        headers["Content-Type"] = jsonType
        var request = APIRequest(operationId: "postSdkReviewBuildTaps", method: .post, path: "/v1/sdk/review-build/taps",
                                 headers: headers, body: data, base: credentials.base)
        request.allowsConstrainedNetworkAccess = false
        return request
    }
}

/// The area math for taps (`ReviewBuildArea`): fractions of the screen, 0 to 1, with
/// `x + width` and `y + height` at most 1 and a width and height over 0.
package enum BuildReviewArea {
    /// The smallest side an area keeps (a point-sized tap still marks a findable spot).
    package static let minimumSide = 0.01

    /// `rect` (in the same coordinates as `bounds`) as fractions of `bounds`, clipped to it.
    /// Nil when it falls outside, or either is empty or not finite.
    package static func fractions(of rect: CGRect, in bounds: CGRect) -> (x: Double, y: Double, width: Double, height: Double)? {
        guard bounds.width > 0, bounds.height > 0, bounds.minX.isFinite, bounds.minY.isFinite,
              rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        let clipped = rect.standardized.intersection(bounds)
        guard !clipped.isNull, clipped.width > 0 || clipped.height > 0 else { return nil }
        var x = Double((clipped.minX - bounds.minX) / bounds.width)
        var y = Double((clipped.minY - bounds.minY) / bounds.height)
        var width = max(minimumSide, Double(clipped.width / bounds.width))
        var height = max(minimumSide, Double(clipped.height / bounds.height))
        width = min(1, width)
        height = min(1, height)
        x = min(max(0, x), 1 - width)
        y = min(max(0, y), 1 - height)
        // Rounded to 4 places, so a JSON double never lands a hair over 1 when summed.
        func rounded(_ value: Double) -> Double { (value * 10_000).rounded(.down) / 10_000 }
        return (rounded(x), rounded(y), max(rounded(width), minimumSide), max(rounded(height), minimumSide))
    }

    package static func isValid(_ tap: BuildReviewTap) -> Bool {
        let values = [tap.x, tap.y, tap.width, tap.height]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }), tap.width > 0, tap.height > 0 else { return false }
        return tap.x + tap.width <= 1 && tap.y + tap.height <= 1
    }
}

extension PintivNetwork {
    /// The credentials for a capture request (with the identity token, never the session).
    package func buildReviewCredentials() -> RequestCredentials? {
        credentials(identity: true)
    }

    /// Sends one screen: without `image` it asks whether the server needs it; with it, stores it.
    /// One try, no retry (the recorder keeps the image in its outbox on `.offline` and
    /// `.retryLater`). Off the main thread.
    package func sendBuildReviewScreen(credentials: RequestCredentials, ref: BuildReviewRef, screenKey: String,
                                       image: Data?) async -> Result<BuildReviewScreenStatus, BuildReviewFailure> {
        guard let request = APIRequests.buildReviewScreen(credentials, ref: ref, screenKey: screenKey, image: image) else {
            return .failure(.failed)
        }
        // Not while the app has pintiv off (`isEnabled`), checked right before it goes: kept, as
        // offline (what waits on the device is the recorder's to keep or delete).
        guard uploadsAllowedNow else { return .failure(.offline) }
        switch await transport.send(request) {
        case .failure(let failure):
            // Cancelled or offline: kept for later, never dropped.
            return .failure(failure == .invalidRequest ? .failed : .offline)
        case .success(let response):
            if let status = BuildReviewScreenStatus.parse(response) { return .success(status) }
            return .failure(PintivNetwork.buildReviewFailure(response, now: clock.now()))
        }
    }

    /// Sends taps from one stored screen. One try, no retry.
    package func sendBuildReviewTaps(credentials: RequestCredentials, ref: BuildReviewRef, fromScreenKey: String,
                                     taps: [BuildReviewTap]) async -> Result<Int, BuildReviewFailure> {
        guard let request = APIRequests.buildReviewTaps(credentials, ref: ref, fromScreenKey: fromScreenKey, taps: taps) else {
            return .failure(.failed)
        }
        // Not while the app has pintiv off (`isEnabled`), checked right before it goes: kept, as
        // offline (what waits on the device is the recorder's to keep or delete).
        guard uploadsAllowedNow else { return .failure(.offline) }
        switch await transport.send(request) {
        case .failure(let failure):
            // Cancelled or offline: kept for later, never dropped.
            return .failure(failure == .invalidRequest ? .failed : .offline)
        case .success(let response):
            if response.status == 200 {
                let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]
                return .success((object?["recorded"] as? Int) ?? 0)
            }
            return .failure(PintivNetwork.buildReviewFailure(response, now: clock.now()))
        }
    }

    static func buildReviewFailure(_ response: HTTPResponse, now: Date) -> BuildReviewFailure {
        switch response.status {
        case 401: return .unauthorized
        case 403: return .refused(code: response.errorCode)
        case 409 where response.errorCode == "screen_not_saved": return .screenNotSaved
        case 413: return .limit
        case 429: return .retryLater(retryAfter: RetryAfter.seconds(response.headers["retry-after"], now: now))
        case 408, 500...599: return .retryLater(retryAfter: nil)
        default: return .failed
        }
    }
}

/// Screens that couldn't be sent (no connection, or the server busy): the masked JPEG and its
/// build and key, in a folder of their own (`Application Support/pintiv/build-review/`, never
/// backed up), sent again the next time the build saves screens in a launch. Bounded: at most
/// `maxItems` screens and `maxBytes` in all (the oldest dropped first), each kept `maxAge` at
/// most: the ones past it go whenever the outbox is read, which the launch check that deletes old
/// kept drafts also does in every build, App Review recording or not. Only ever masked images: the
/// capture paints its masks before any image exists.
package final class BuildReviewOutbox: @unchecked Sendable {
    package struct Item: Sendable, Equatable {
        package var id: String
        package var scope: String
        package var ref: BuildReviewRef
        package var screenKey: String
        package var createdAt: Date
        package var bytes: Int
    }

    package static let maxItems = 20
    package static let maxBytes = 10 * 1024 * 1024
    package static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    package let directory: URL
    private let clock: PintivClock
    private let lock = NSLock()
    private let fileManager = FileManager.default

    package init(directory: URL, clock: PintivClock = SystemClock()) {
        self.directory = directory
        self.clock = clock
    }

    package static func defaultDirectory() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("pintiv", isDirectory: true)
            .appendingPathComponent("build-review", isDirectory: true)
    }

    /// Keeps a masked JPEG for later. Drops the oldest past the caps. False when it couldn't be
    /// written (nothing is left behind then).
    @discardableResult
    package func save(scope: String, ref: BuildReviewRef, screenKey: String, jpeg: Data) -> Bool {
        guard jpeg.count > 0, jpeg.count <= BuildReviewOutbox.maxBytes, BuildReviewKey.isValid(screenKey) else { return false }
        return lock.pintivLocked {
            guard prepareDirectoryLocked() else { return false }
            var items = itemsLocked()
            // One per screen and build: a newer one replaces it.
            for old in items where old.scope == scope && old.ref == ref && old.screenKey == screenKey {
                removeLocked(old.id)
            }
            items.removeAll { $0.scope == scope && $0.ref == ref && $0.screenKey == screenKey }
            let item = Item(id: UUID().uuidString, scope: scope, ref: ref, screenKey: screenKey,
                            createdAt: clock.now(), bytes: jpeg.count)
            do {
                // The app's default data protection, as the reports' outbox: never forced here.
                try jpeg.write(to: imageURL(item.id), options: [.atomic])
                let meta = try item.storedJSON()
                try meta.write(to: metaURL(item.id), options: [.atomic])
            } catch {
                removeLocked(item.id)
                return false
            }
            items.append(item)
            trimLocked(items)
            return true
        }
    }

    /// What waits, oldest first, after dropping what's too old or unreadable.
    package func items() -> [Item] {
        lock.pintivLocked {
            let items = itemsLocked()
            return trimLocked(items)
        }
    }

    package func image(_ item: Item) -> Data? {
        lock.pintivLocked {
            guard let data = try? Data(contentsOf: imageURL(item.id)), data.count == item.bytes else { return nil }
            return data
        }
    }

    package func remove(_ id: String) {
        lock.pintivLocked { removeLocked(id) }
    }

    /// Everything goes. The UI layer calls it on `Pintiv.reset()`, when `isEnabled` is set to false,
    /// and at the launch check in an App Store build or with pintiv off.
    package func removeAll() {
        lock.pintivLocked {
            try? fileManager.removeItem(at: directory)
        }
    }

    package var isEmpty: Bool {
        lock.pintivLocked {
            ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).isEmpty
        }
    }

    // MARK: Internals (the lock held)

    private func metaURL(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }
    private func imageURL(_ id: String) -> URL { directory.appendingPathComponent(id + ".jpg") }

    private func prepareDirectoryLocked() -> Bool {
        if fileManager.fileExists(atPath: directory.path) { return true }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            var url = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    private func itemsLocked() -> [Item] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        var items: [Item] = []
        var known = Set<String>()
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            guard let data = try? Data(contentsOf: metaURL(id)), data.count <= 8192,
                  let item = Item(storedJSON: data), item.id == id,
                  fileManager.fileExists(atPath: imageURL(id).path) else {
                removeLocked(id)
                continue
            }
            items.append(item)
            known.insert(id)
        }
        // An image without its meta (an interrupted write) goes.
        for name in names where name.hasSuffix(".jpg") {
            let id = String(name.dropLast(4))
            if !known.contains(id) { try? fileManager.removeItem(at: imageURL(id)) }
        }
        return items.sorted { $0.createdAt < $1.createdAt }
    }

    /// Drops the too old, then the oldest past the caps. Returns what's kept, oldest first.
    @discardableResult
    private func trimLocked(_ items: [Item]) -> [Item] {
        let now = clock.now()
        var kept: [Item] = []
        for item in items {
            let age = now.timeIntervalSince(item.createdAt)
            if age > BuildReviewOutbox.maxAge || age < -60 { removeLocked(item.id) } else { kept.append(item) }
        }
        while kept.count > BuildReviewOutbox.maxItems || kept.reduce(0, { $0 + $1.bytes }) > BuildReviewOutbox.maxBytes {
            removeLocked(kept.removeFirst().id)
        }
        return kept
    }

    private func removeLocked(_ id: String) {
        try? fileManager.removeItem(at: metaURL(id))
        try? fileManager.removeItem(at: imageURL(id))
    }
}

// An item's file: the JSON its synthesized `Codable` wrote with a default `JSONEncoder` (the
// date as seconds since the reference date, the ref as a nested object), read and written by hand.
extension BuildReviewOutbox.Item {
    /// The item in `data`, nil when it isn't one (a field missing or of another type).
    package init?(storedJSON data: Data) {
        guard var json = StoredJSONReader(data),
              let ref = json.object("ref", { BuildReviewRef(stored: &$0) }) else { return nil }
        self.init(id: json.string("id"), scope: json.string("scope"), ref: ref, screenKey: json.string("screenKey"),
                  createdAt: json.referenceDate("createdAt"), bytes: json.int("bytes"))
        if json.failed { return nil }
    }

    /// The item's file, as `init(storedJSON:)` reads it.
    package func storedJSON() throws -> Data {
        try StoredJSONWriter.data([
            "id": id, "scope": scope, "ref": ref.json, "screenKey": screenKey,
            "createdAt": try StoredJSONWriter.referenceDate(createdAt), "bytes": bytes,
        ])
    }
}
