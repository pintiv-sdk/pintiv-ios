import Foundation

/// The SDK's version, sent in each submission's `meta.sdkVersion` and in `X-Pintiv-Sdk-Version` on
/// `GET /v1/sdk/config`: the one place it is set.
package enum PintivSDKInfo {
    package static let version = "0.10.0"
}

/// What `GET /v1/sdk/config` tells the API about the SDK and the app, for the project's install
/// status, as the pintiv API's specification defines it: which SDK, its version and the app's bundle ID, in
/// three headers on that request (and the events batches) only. Under a wrapper (`PintivWrapper`,
/// the React Native SDK's) the platform and version are the wrapper's, and `X-Pintiv-Native-Sdk-Version`
/// and `X-Pintiv-Os` add this SDK's; a native app never sends those two. Nothing about the device, the
/// OS version, the installation or the app's user.
package struct InstallReport: Sendable, Equatable {
    package static let platformHeader = "X-Pintiv-Platform"
    package static let sdkVersionHeader = "X-Pintiv-Sdk-Version"
    package static let appIdHeader = "X-Pintiv-App-Id"
    /// A wrapper's only: this SDK's own version, and its OS.
    package static let nativeSdkVersionHeader = "X-Pintiv-Native-Sdk-Version"
    package static let osHeader = "X-Pintiv-Os"
    /// Every header the report may send.
    package static let headerNames = [platformHeader, sdkVersionHeader, appIdHeader, nativeSdkVersionHeader, osHeader]

    /// The spec's `ProjectPlatform` for this SDK.
    package static let platform = "ios"

    package var sdkVersion: String
    /// The host app's bundle ID; nil when the app has none (the header is left out then).
    package var appId: String?
    /// The SDK wrapping this one (nil in a native app).
    package var wrapper: PintivWrapper?

    /// This app's bundle ID, read once (`Bundle` is safe off the main thread).
    private static let native = InstallReport(bundleIdentifier: Bundle.main.bundleIdentifier)

    /// This app's report: its bundle ID, and the wrapper as it is now.
    package static var current: InstallReport {
        var report = native
        report.wrapper = PintivWrapper.current
        return report
    }

    package init(bundleIdentifier: String?, sdkVersion: String = PintivSDKInfo.version, wrapper: PintivWrapper? = nil) {
        self.sdkVersion = sdkVersion
        self.wrapper = wrapper
        appId = bundleIdentifier.flatMap(InstallReport.validAppId)
    }

    /// The bundle ID when it is a plain one (`^[A-Za-z0-9][A-Za-z0-9._-]{0,254}$`, the spec's
    /// `SdkAppId`); nil for anything else, so a header value never carries spaces, control
    /// characters or non-ASCII text.
    package static func validAppId(_ value: String) -> String? {
        let scalars = value.unicodeScalars
        guard let first = scalars.first, scalars.count <= 255 else { return nil }
        func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
        }
        guard isAlphanumeric(first),
              scalars.allSatisfy({ isAlphanumeric($0) || $0 == "." || $0 == "_" || $0 == "-" }) else { return nil }
        return value
    }

    /// The headers, without `X-Pintiv-App-Id` when there is no app ID.
    package var headers: [String: String] {
        var headers = [
            InstallReport.platformHeader: InstallReport.platform,
            InstallReport.sdkVersionHeader: sdkVersion,
        ]
        if let wrapper {
            headers[InstallReport.platformHeader] = wrapper.platform
            headers[InstallReport.sdkVersionHeader] = wrapper.version
            headers[InstallReport.nativeSdkVersionHeader] = sdkVersion
            headers[InstallReport.osHeader] = InstallReport.platform
        }
        if let appId { headers[InstallReport.appIdHeader] = appId }
        return headers
    }
}

/// The kind of build the SDK runs in, sent as `X-Pintiv-Build` on the in-app features' routes (pins,
/// threads, replies, upvotes, similar, My feedback and seen: the ones the spec gives the header; the
/// server uses it for features set to `testers`), on the config and the two capture routes for
/// App Review (on the config with the app's version and build: `AppBuild`), and on submissions (the
/// server counts a tester build's first report as App Review's). Nothing about the device, the user
/// or the app beyond it.
package enum BuildKind: String, Sendable, Equatable, CaseIterable {
    /// The SDK compiled with `DEBUG`.
    case debug
    /// A TestFlight install (the sandbox App Store receipt).
    case testflight
    /// An internal build: the app configured pintiv's staging host.
    case `internal`
    /// Anything else: an App Store install.
    case store

    package static let headerName = "X-Pintiv-Build"

    /// The kind from what the SDK detects; when several hold, debug wins over TestFlight, and
    /// TestFlight over internal.
    package static func detect(isDebugBuild: Bool, isTestFlight: Bool, isInternalBuild: Bool) -> BuildKind {
        if isDebugBuild { return .debug }
        if isTestFlight { return .testflight }
        if isInternalBuild { return .internal }
        return .store
    }

    /// The kind from the install's raw facts (see `BuildFacts`). A pure function, tested for every
    /// combination.
    package static func detect(_ facts: BuildFacts) -> BuildKind {
        detect(isDebugBuild: facts.isDebugBuild, isTestFlight: facts.isTestFlight,
               isInternalBuild: facts.isInternalBuild)
    }
}

/// What the SDK can learn about the install, and the rule that decides which installs are tester
/// builds. Only a Debug build or a TestFlight install counts:
///
/// - TestFlight: the App Store receipt is the sandbox one AND the app has no embedded provisioning
///   profile. Ad hoc, enterprise and development installs carry a profile (and can carry the
///   sandbox receipt's name too), so they are not TestFlight.
/// - The staging host counts as internal only in a Debug build or a TestFlight install, so an App
///   Store, ad hoc or enterprise install configured with the staging host is still a store build.
/// - Everything else (App Store, ad hoc, enterprise, a Release build run from Xcode) is a store build.
package struct BuildFacts: Equatable, Sendable {
    /// The App Store receipt's file name for the sandbox (TestFlight and some other installs).
    package static let sandboxReceiptName = "sandboxReceipt"
    /// The App Store receipt's file name for an App Store install.
    package static let storeReceiptName = "receipt"

    /// The SDK compiled with `DEBUG`.
    package var isDebugBuild: Bool
    /// The last path component of the App Store receipt's URL (nil when there is none). The file
    /// itself is never read.
    package var receiptName: String?
    /// Whether the app bundle holds `embedded.mobileprovision`.
    package var hasProvisioningProfile: Bool
    /// Whether the app configured pintiv's staging host.
    package var isStagingHost: Bool

    package init(isDebugBuild: Bool, receiptName: String?, hasProvisioningProfile: Bool, isStagingHost: Bool) {
        self.isDebugBuild = isDebugBuild
        self.receiptName = receiptName
        self.hasProvisioningProfile = hasProvisioningProfile
        self.isStagingHost = isStagingHost
    }

    /// A TestFlight install: the sandbox receipt and no provisioning profile.
    package var isTestFlight: Bool {
        receiptName == Self.sandboxReceiptName && !hasProvisioningProfile
    }

    /// The staging host, in a build that may count as internal (Debug or TestFlight).
    package var isInternalBuild: Bool {
        isStagingHost && (isDebugBuild || isTestFlight)
    }

    /// The warning a debug log shows when an App Store receipt meets the staging host (a staging
    /// build promoted to the App Store): such an install is a store build. Nil otherwise.
    package var stagingOnStoreWarning: String? {
        guard isStagingHost, receiptName == Self.storeReceiptName, !hasProvisioningProfile else { return nil }
        return "pintiv: this App Store install is configured with apiHost: .staging. It counts as an App Store "
            + "build (no tester features, no App Review). Configure App Store builds with .production."
    }
}

/// Where the API lives: `https://api.pintiv.com` (production, the default) or
/// `https://staging.api.pintiv.com` (staging), as the app picks with `Pintiv.configure`, unless an
/// internal or debug-only setting points the SDK elsewhere. Plain `http` is accepted for the
/// loopback host only (a local server in tests and samples); every other base must be `https`.
package struct APIBase: Sendable, Equatable {
    package let scheme: String
    package let host: String
    package let port: Int?

    package static let production = APIBase(scheme: "https", host: "api.pintiv.com", port: nil)
    package static let staging = APIBase(scheme: "https", host: "staging.api.pintiv.com", port: nil)

    private init(scheme: String, host: String, port: Int?) {
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    /// A base from a URL, or nil when it isn't allowed: anything but `https`, except `http` on
    /// 127.0.0.1 or localhost; a path other than `/`, a query, a fragment or a user.
    package init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        guard url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil else { return nil }
        switch scheme {
        case "https":
            break
        case "http" where APIBase.isLoopback(host):
            break
        default:
            return nil
        }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    static func isLoopback(_ host: String) -> Bool {
        host == "127.0.0.1" || host == "localhost"
    }

    /// Where a project's session, config and draft are kept for this API: the project key alone
    /// for production (as before hosts could change), and the host, port and key for any other
    /// base, so nothing kept for one API is ever used with another.
    package func scope(projectKey: String) -> String {
        guard self != .production else { return projectKey }
        return "\(host):\(port.map(String.init) ?? "443")|\(projectKey)"
    }

    /// The base as a URL string (`https://api.pintiv.com`), as saved with a report in the outbox.
    package var urlString: String {
        url(path: "")?.absoluteString ?? "\(scheme)://\(host)"
    }

    /// The URL of an API path with an optional query. Nil only when the parts can't make a URL.
    package func url(path: String, query: [URLQueryItem] = []) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = path
        if !query.isEmpty {
            components.queryItems = query
            // `URLComponents` leaves `+` as is, which servers read as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }
}

/// What every request the SDK sends needs: the project key and the installation's ID, plus the
/// identity token and the end-user session where a route takes them.
package struct RequestCredentials: Sendable, Equatable {
    package var projectKey: String
    package var installId: String
    /// The host app's HS256 identity token (`Authorization: Bearer`): submissions, the config
    /// (for the person's `updates`) and the in-app features' routes.
    package var identityToken: String?
    /// The end-user session (`X-Pintiv-Session`).
    package var sessionToken: String?
    /// The API these credentials belong to, read with them: every request built from them goes
    /// there, even if the app switches hosts meanwhile, so a session or key never reaches an API
    /// it wasn't read for. Nil (tests) means the transport's current base.
    package var base: APIBase?
    /// The kind of build (`X-Pintiv-Build`), read with the rest.
    package var build: BuildKind

    package init(projectKey: String, installId: String, identityToken: String? = nil, sessionToken: String? = nil,
                 base: APIBase? = nil, build: BuildKind = .store) {
        self.projectKey = projectKey
        self.installId = installId
        self.identityToken = identityToken
        self.sessionToken = sessionToken
        self.base = base
        self.build = build
    }

    /// Where this project's session, config and draft are kept for `base` (production when nil).
    package var scope: String {
        (base ?? .production).scope(projectKey: projectKey)
    }
}

/// One request, before it becomes a `URLRequest`: kept as plain values so the tests and the
/// contract test can read exactly what the SDK sends.
package struct APIRequest: Sendable, Equatable {
    package enum Method: String, Sendable {
        case get = "GET"
        case post = "POST"
        case put = "PUT"
        case patch = "PATCH"
        case delete = "DELETE"
    }

    /// One query parameter, kept as plain values (percent-encoded when the URL is made).
    package struct QueryItem: Sendable, Equatable {
        package var name: String
        package var value: String

        package init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    /// The spec's `operationId`, for the contract test and debug logs.
    package var operationId: String
    package var method: Method
    package var path: String
    package var headers: [String: String]
    package var body: Data?
    /// The API it goes to (its credentials' base); nil for the transport's current base.
    package var base: APIBase? = nil
    /// The query, in order (empty for every route but `GET /v1/sdk/pins`).
    package var query: [QueryItem] = []
    /// The largest body the transport reads for it (the API's answers are small; a page of pins
    /// or a thread can be bigger). At most `HTTPTransport.largestResponseBytes`.
    package var maxResponseBytes: Int = HTTPTransport.maxResponseBytes
    /// Whether it may go over a network in Low Data Mode (`URLRequest.allowsConstrainedNetworkAccess`).
    /// True for what the person is waiting on; false for uploads nobody waits on (resends of saved
    /// reports, usage counts, error reports), which then wait for another network.
    package var allowsConstrainedNetworkAccess = true
    /// How long it may take, when longer than the transport's own limits (the change signal's
    /// long poll, which the API holds for up to 25 s): nil for those limits.
    package var timeout: TimeInterval? = nil

    /// The `URLRequest`'s idle limit for a request with its own `timeout`: a second past it, so the
    /// transport's own limit ends it first. Never exactly 60: URLSession takes a request's
    /// `timeoutInterval` of 60 (its default) as unset and applies the session's 15 s instead, which
    /// would end the long poll the API holds for 25 s.
    static func idleTimeout(_ timeout: TimeInterval) -> TimeInterval {
        let seconds = max(HTTPTransport.requestTimeout, timeout) + 1
        return seconds == 60 ? 61 : seconds
    }

    /// The request as `URLSession` sends it. Under a wrapper (`PintivWrapper.current`), its
    /// `User-Agent` names the wrapper, then this SDK (in place of the system's, or the diagnostics'
    /// fixed `pintiv-ios`); a native app's requests are unchanged.
    package func urlRequest(base: APIBase, wrapper: PintivWrapper? = PintivWrapper.current) -> URLRequest? {
        guard let url = base.url(path: path, query: query.map { URLQueryItem(name: $0.name, value: $0.value) }) else {
            return nil
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: timeout.map(APIRequest.idleTimeout) ?? HTTPTransport.requestTimeout)
        request.httpMethod = method.rawValue
        request.httpShouldHandleCookies = false
        request.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let wrapper { request.setValue(wrapper.userAgent(), forHTTPHeaderField: PintivWrapper.userAgentHeader) }
        request.httpBody = body
        return request
    }
}

/// The sign-in providers that open in the in-app browser.
package enum WebSignInProvider: String, Sendable, CaseIterable {
    case google
    case apple
}

/// Builds every request the SDK sends, exactly as the pintiv API's specification describes it.
package enum APIRequests {
    static let jsonType = "application/json"

    /// The headers every request carries.
    @inline(never)
    private static func baseHeaders(_ credentials: RequestCredentials) -> [String: String] {
        [
            "X-Project-Key": credentials.projectKey,
            "X-Install-Id": credentials.installId,
            "Accept": jsonType,
        ]
    }

    /// `GET /v1/sdk/config`, with the install report's headers (this request only), for an open
    /// from a named Send feedback button `X-Pintiv-Placement` (and `X-Pintiv-Screen`), and the
    /// identity token when the app gave one (the answer then says whether the app's identity
    /// covers the person's update emails, `updates`).
    ///
    /// For App Review it also names the build: `X-Pintiv-Build` (the kind of build) and, when
    /// the app's are valid, `X-Pintiv-App-Version` and `X-Pintiv-App-Build`; the server answers
    /// `reviewBuild.capture` true only for a tester build named in full.
    ///
    /// `ifNoneMatch`: the `ETag` the copy in use came with: the API may answer `304` when nothing
    /// changed.
    package static func config(_ credentials: RequestCredentials, report: InstallReport = .current,
                               placement: ConfigPlacement? = nil, app: AppBuild? = .current,
                               ifNoneMatch: String? = nil) -> APIRequest {
        var headers = baseHeaders(credentials).merging(report.headers) { base, _ in base }
        if let ifNoneMatch { headers["If-None-Match"] = ifNoneMatch }
        headers[BuildKind.headerName] = credentials.build.rawValue
        headers.merge(appBuildHeaders(app)) { base, _ in base }
        if let placement { headers.merge(placement.headers) { base, _ in base } }
        if let token = credentials.identityToken { headers["Authorization"] = "Bearer \(token)" }
        // The end-user session, when the caller passed one (the check for "Is this fixed for
        // you?" does, so the server finds the asks of a person signed in to pintiv).
        if let session = credentials.sessionToken { headers["X-Pintiv-Session"] = session }
        return APIRequest(operationId: "getSdkConfig", method: .get, path: "/v1/sdk/config",
                          headers: headers, body: nil, base: credentials.base)
    }

    /// `GET /v1/sdk/config/changes?since=`: the change signal's long poll, with the config
    /// request's key and install ID only. The API holds it until the config version is no longer
    /// `since` (at most about 25 s); it is dropped after `ConfigChangeWatcher.requestTimeout`.
    package static func configChanges(_ credentials: RequestCredentials, since: String) -> APIRequest {
        var request = APIRequest(operationId: "waitForSdkConfigChange", method: .get, path: "/v1/sdk/config/changes",
                                 headers: baseHeaders(credentials), body: nil, base: credentials.base)
        request.query = [APIRequest.QueryItem(name: "since", value: since)]
        request.timeout = ConfigChangeWatcher.requestTimeout
        return request
    }

    /// `POST /v1/sdk/events`: a batch of the SDK's usage events (`body`, `{"events": [...]}`),
    /// with the config request's headers (the install report's included).
    package static func sdkEvents(_ credentials: RequestCredentials, body: Data,
                                  report: InstallReport = .current) -> APIRequest {
        var headers = baseHeaders(credentials).merging(report.headers) { base, _ in base }
        headers["Content-Type"] = jsonType
        var request = APIRequest(operationId: "postSdkAnalyticsEvents", method: .post, path: "/v1/sdk/events",
                                 headers: headers, body: body, base: credentials.base)
        // Counts nobody waits on: never over a network in Low Data Mode.
        request.allowsConstrainedNetworkAccess = false
        return request
    }

    /// `POST /v1/submissions`: `meta` as JSON and, when there is one, the masked screenshot, as
    /// `multipart/form-data`, then up to 3 attached images (`image` parts, in order). The identity
    /// token and the session go along when the SDK has them, and the kind of build (`X-Pintiv-Build`)
    /// always, as on the review-build routes.
    package static func submission(_ credentials: RequestCredentials, idempotencyKey: String,
                                   meta: SubmissionMeta, screenshot: Data?, images: [Data] = [],
                                   boundary: String = Multipart.makeBoundary()) -> APIRequest? {
        guard let metaJSON = try? meta.jsonData() else { return nil }
        return submission(credentials, idempotencyKey: idempotencyKey, metaJSON: metaJSON, screenshot: screenshot,
                          images: images, boundary: boundary)
    }

    /// `POST /v1/submissions` with `meta` already as JSON (a saved report sends the bytes it
    /// first sent, and the same images in the same order, so the server sees the same request
    /// under the same key). Nil when there are more than 3 images or one isn't a JPEG, PNG or
    /// WebP: leaving one out would change the request under its key.
    package static func submission(_ credentials: RequestCredentials, idempotencyKey: String,
                                   metaJSON: Data, screenshot: Data?, images: [Data] = [],
                                   boundary: String = Multipart.makeBoundary()) -> APIRequest? {
        var parts = [Multipart.Part(name: "meta", fileName: nil, contentType: jsonType, data: metaJSON)]
        if let screenshot, let type = ImageSignature.screenshotType(of: screenshot) {
            parts.append(Multipart.Part(name: "screenshot", fileName: ImageSignature.fileName("screenshot", contentType: type),
                                        contentType: type, data: screenshot))
        }
        guard let imageParts = imageParts(images) else { return nil }
        parts += imageParts
        var headers = baseHeaders(credentials)
        headers["Idempotency-Key"] = idempotencyKey
        headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
        // The kind of build: never part of the idempotency check (the server hashes `meta`, the
        // screenshot and the images), so a saved report resent under its key goes with the kind of
        // this launch.
        headers[BuildKind.headerName] = credentials.build.rawValue
        if let token = credentials.identityToken { headers["Authorization"] = "Bearer \(token)" }
        if let session = credentials.sessionToken { headers["X-Pintiv-Session"] = session }
        return APIRequest(operationId: "createSubmission", method: .post, path: "/v1/submissions",
                          headers: headers, body: Multipart.body(parts, boundary: boundary), base: credentials.base)
    }

    /// The most images a submission or a reply carries (`image` parts).
    package static let maxImages = 3
    /// The largest image part the server takes (2 MB; one byte more gets `413` `image_too_large`).
    package static let maxImageBytes = 2_097_152

    /// The `image` parts (`image1.jpg`, `image2.jpg`, …, in order); nil when there are more
    /// than 3, or one is empty, over 2 MB or not a JPEG, PNG or WebP by its signature.
    @inline(never)
    static func imageParts(_ images: [Data]) -> [Multipart.Part]? {
        guard images.count <= maxImages else { return nil }
        var parts: [Multipart.Part] = []
        for (index, image) in images.enumerated() {
            guard !image.isEmpty, image.count <= maxImageBytes, let type = ImageSignature.contentType(of: image) else {
                return nil
            }
            parts.append(Multipart.Part(name: "image", fileName: ImageSignature.fileName("image\(index + 1)", contentType: type),
                                        contentType: type, data: image))
        }
        return parts
    }

    /// `POST /v1/auth/email/start`.
    package static func emailStart(_ credentials: RequestCredentials, email: String) -> APIRequest {
        jsonRequest("startEmailSignin", path: "/v1/auth/email/start", credentials, body: ["email": email])
    }

    /// `POST /v1/auth/email/verify`.
    package static func emailVerify(_ credentials: RequestCredentials, email: String, code: String) -> APIRequest {
        jsonRequest("verifyEmailSignin", path: "/v1/auth/email/verify", credentials, body: ["email": email, "code": code])
    }

    /// `POST /v1/auth/exchange`.
    package static func exchange(_ credentials: RequestCredentials, code: String, codeVerifier: String) -> APIRequest {
        jsonRequest("exchangeSigninCode", path: "/v1/auth/exchange", credentials,
                    body: ["code": code, "codeVerifier": codeVerifier])
    }

    /// `GET /v1/auth/session` (nil without a session: the route needs one).
    package static func getSession(_ credentials: RequestCredentials) -> APIRequest? {
        guard let session = credentials.sessionToken else { return nil }
        var headers = baseHeaders(credentials)
        headers["X-Pintiv-Session"] = session
        return APIRequest(operationId: "getSession", method: .get, path: "/v1/auth/session", headers: headers, body: nil,
                          base: credentials.base)
    }

    /// `DELETE /v1/auth/session` (nil without a session: the route needs one).
    package static func deleteSession(_ credentials: RequestCredentials) -> APIRequest? {
        guard let session = credentials.sessionToken else { return nil }
        var headers = baseHeaders(credentials)
        headers["X-Pintiv-Session"] = session
        return APIRequest(operationId: "deleteSession", method: .delete, path: "/v1/auth/session", headers: headers, body: nil,
                          base: credentials.base)
    }

    /// The URL of `GET /v1/auth/{provider}/start`, opened in the in-app browser (which sends no
    /// custom headers, so the key and install ID are query parameters).
    package static func providerStartURL(base: APIBase, provider: WebSignInProvider, projectKey: String,
                                         installId: String, codeChallenge: String) -> URL? {
        base.url(path: "/v1/auth/\(provider.rawValue)/start", query: [
            URLQueryItem(name: "projectKey", value: projectKey),
            URLQueryItem(name: "installId", value: installId),
            URLQueryItem(name: "codeChallenge", value: codeChallenge),
            URLQueryItem(name: "codeChallengeMethod", value: "S256"),
        ])
    }

    // MARK: Pins

    /// The most values one comma-separated filter carries (the spec's 50).
    static let maxFilterValues = 50
    static let maxFilterValueLength = 64
    /// The largest page of pins read (200 pins with previews and anchors).
    package static let maxPinsResponseBytes = 512 * 1024
    /// The largest thread read (100 replies of up to 2,000 characters).
    package static let maxThreadResponseBytes = 1024 * 1024

    /// The headers of the in-app features' routes (pins, threads, replies, upvotes, similar, My
    /// feedback, seen): `X-Pintiv-Build`, which the spec gives these routes (and the submissions
    /// route, and, for App Review, the config and the capture routes), and the identity
    /// token and the session when the SDK has them, so the server can tell `mine` and the author.
    @inline(never)
    static func pinsHeaders(_ credentials: RequestCredentials) -> [String: String] {
        var headers = baseHeaders(credentials)
        headers[BuildKind.headerName] = credentials.build.rawValue
        if let token = credentials.identityToken { headers["Authorization"] = "Bearer \(token)" }
        if let session = credentials.sessionToken { headers["X-Pintiv-Session"] = session }
        return headers
    }

    /// An `Idempotency-Key` the API takes (1 to 128 of letters, digits, `.`, `_` and `-`), else nil.
    package static func validIdempotencyKey(_ key: String) -> String? {
        let scalars = key.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= 128 else { return nil }
        let allowed = scalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
                || $0 == "-" || $0 == "_" || $0 == "."
        }
        return allowed ? key : nil
    }

    /// A new key for a reply or an answer (a UUID, lowercased).
    package static func newIdempotencyKey() -> String { UUID().uuidString.lowercased() }

    /// A feedback ID that can sit in a path as is (letters, digits, `-` and `_`, at most 64), else nil.
    package static func validFeedbackId(_ id: String) -> String? {
        let scalars = id.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= 64 else { return nil }
        let allowed = scalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
        return allowed ? id : nil
    }

    /// A filter's values, comma-joined: empty, over-long and comma-holding values dropped, the
    /// first 50 kept, duplicates once. Nil when none is left (the parameter is left out).
    /// `pins(_:query:)` refuses a filter whose values were all dropped rather than widen it.
    @inline(never)
    static func joinedFilter(_ values: [String]) -> String? {
        var seen = Set<String>()
        var kept: [String] = []
        for value in values where !value.isEmpty && value.unicodeScalars.count <= maxFilterValueLength
            && !value.contains(",") && !seen.contains(value) {
            seen.insert(value)
            kept.append(value)
            if kept.count == maxFilterValues { break }
        }
        return kept.isEmpty ? nil : kept.joined(separator: ",")
    }

    /// `GET /v1/sdk/pins` (nil for an empty screen name: the route needs one; nil too when the
    /// caller filtered on versions or statuses and every value was dropped, because leaving the
    /// parameter out would ask for all of them instead). `since` is `now` minus the "When" window,
    /// as a date-time; all time leaves it out.
    package static func pins(_ credentials: RequestCredentials, query: PinsQuery, now: Date = Date()) -> APIRequest? {
        let screen = DeviceInfo.prefix(query.screen, scalars: SubmissionBuilder.maxScreenIdLength)
        guard !screen.isEmpty else { return nil }
        let versions = joinedFilter(query.versions)
        let statuses = joinedFilter(query.statusIds)
        // Empty strings alone are no filter (all); anything else that was all dropped is refused.
        if versions == nil, query.versions.contains(where: { !$0.isEmpty }) { return nil }
        if statuses == nil, query.statusIds.contains(where: { !$0.isEmpty }) { return nil }
        var items = [APIRequest.QueryItem(name: "screen", value: screen)]
        items.append(.init(name: "scope", value: query.scope.rawValue))
        if let versions { items.append(.init(name: "versions", value: versions)) }
        if let since = query.since.parameter(now: now) { items.append(.init(name: "since", value: since)) }
        if let statuses { items.append(.init(name: "status", value: statuses)) }
        let allTypes: [FeedbackType] = [.idea, .problem]
        let types = allTypes.filter(query.types.contains).map(\.rawValue)
        if !types.isEmpty, types.count < allTypes.count {
            items.append(.init(name: "type", value: types.joined(separator: ",")))
        }
        return APIRequest(operationId: "getSdkPins", method: .get, path: "/v1/sdk/pins", headers: pinsHeaders(credentials),
                          body: nil, base: credentials.base, query: items, maxResponseBytes: maxPinsResponseBytes)
    }

    /// `GET /v1/sdk/feedback/{id}/thread` (nil for an ID that can't sit in a path).
    package static func thread(_ credentials: RequestCredentials, feedbackId: String) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        return APIRequest(operationId: "getSdkThread", method: .get, path: "/v1/sdk/feedback/\(id)/thread",
                          headers: pinsHeaders(credentials), body: nil, base: credentials.base,
                          maxResponseBytes: maxThreadResponseBytes)
    }

    /// `POST /v1/sdk/feedback/{id}/replies` (nil for a bad ID, or a text that is empty once
    /// trimmed or over 2,000 code points).
    /// With `images`, the body is `multipart/form-data`: the `text` part, then up to 3
    /// `image` parts (`image1.jpg`, …), in order; nil when there are more than 3 or one is
    /// empty, over 2 MB or not a JPEG, PNG or WebP. Without images it is the JSON `{ text }`.
    /// `idempotencyKey`: made at the reply's first Send and sent again on every retry of the same
    /// text and images, so a reply whose answer was lost is posted once (the server answers the
    /// retry with the reply it made). A key that isn't one the API takes is left out.
    package static func reply(_ credentials: RequestCredentials, feedbackId: String, text: String,
                              images: [Data] = [], idempotencyKey: String? = nil,
                              boundary: String = Multipart.makeBoundary()) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= PinThread.maxReplyLength else { return nil }
        var headers = pinsHeaders(credentials)
        if let key = idempotencyKey.flatMap(validIdempotencyKey) { headers["Idempotency-Key"] = key }
        let body: Data
        if images.isEmpty {
            guard let json = try? JSONSerialization.data(withJSONObject: ["text": trimmed], options: [.sortedKeys]) else {
                return nil
            }
            headers["Content-Type"] = jsonType
            body = json
        } else {
            guard let imageParts = imageParts(images) else { return nil }
            // UTF-8, the form's default (the spec's encoding names `text/plain` alone).
            let textPart = Multipart.Part(name: "text", fileName: nil, contentType: "text/plain",
                                          data: Data(trimmed.utf8))
            headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
            body = Multipart.body([textPart] + imageParts, boundary: boundary)
        }
        return APIRequest(operationId: "createSdkReply", method: .post, path: "/v1/sdk/feedback/\(id)/replies",
                          headers: headers, body: body, base: credentials.base)
    }

    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/reactions/{reaction}` (nil for a bad ID).
    /// One of the five goes as its old key, as before (its answer is the older five); any other emoji
    /// goes as itself, percent-encoded in the URL (its answer is the emoji given). `from`, for the
    /// server's counts only (`SdkReactionFrom`): where it was picked, sent as `?from=` when one of
    /// `reactionSources`.
    package static func reaction(_ credentials: RequestCredentials, feedbackId: String, reaction: PinReactionKey,
                                 on: Bool, from: String? = nil) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        var request = APIRequest(operationId: on ? "putSdkReaction" : "deleteSdkReaction", method: on ? .put : .delete,
                                 path: "/v1/sdk/feedback/\(id)/reactions/\(reaction.rawValue)",
                                 headers: pinsHeaders(credentials), body: nil, base: credentials.base)
        request.query = reactionFromQuery(from)
        return request
    }

    /// `?from=` for a reaction route: only a source the spec lists (`SdkReactionFrom`).
    static func reactionFromQuery(_ from: String?) -> [APIRequest.QueryItem] {
        guard let from, UsageEventSpec.reactionSources.contains(from) else { return [] }
        return [APIRequest.QueryItem(name: "from", value: from)]
    }

    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/replies/{replyId}/reactions/{reaction}`
    /// (nil for a bad ID). The route takes emoji only: the reaction goes as its emoji,
    /// percent-encoded in the URL.
    package static func replyReaction(_ credentials: RequestCredentials, feedbackId: String, replyId: String,
                                      reaction: PinReactionKey, on: Bool, from: String? = nil) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId), let reply = validFeedbackId(replyId) else { return nil }
        var request = APIRequest(operationId: on ? "putSdkReplyReaction" : "deleteSdkReplyReaction",
                                 method: on ? .put : .delete,
                                 path: "/v1/sdk/feedback/\(id)/replies/\(reply)/reactions/\(reaction.emoji)",
                                 headers: pinsHeaders(credentials), body: nil, base: credentials.base)
        request.query = reactionFromQuery(from)
        return request
    }

    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/upvote` (nil for a bad ID).
    package static func upvote(_ credentials: RequestCredentials, feedbackId: String, on: Bool) -> APIRequest? {
        guard let id = validFeedbackId(feedbackId) else { return nil }
        return APIRequest(operationId: on ? "putSdkUpvote" : "deleteSdkUpvote", method: on ? .put : .delete,
                          path: "/v1/sdk/feedback/\(id)/upvote", headers: pinsHeaders(credentials), body: nil,
                          base: credentials.base)
    }

    @inline(never)
    private static func jsonRequest(_ operationId: String, path: String, _ credentials: RequestCredentials,
                                    body: [String: String]) -> APIRequest {
        var headers = baseHeaders(credentials)
        headers["Content-Type"] = jsonType
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
        return APIRequest(operationId: operationId, method: .post, path: path, headers: headers, body: data,
                          base: credentials.base)
    }
}

/// `multipart/form-data` bodies, built in memory.
package enum Multipart {
    package struct Part: Sendable, Equatable {
        package var name: String
        package var fileName: String?
        package var contentType: String
        package var data: Data
    }

    package static func makeBoundary() -> String {
        "pintiv-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    package static func body(_ parts: [Part], boundary: String) -> Data {
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }
        for part in parts {
            append("--\(boundary)\r\n")
            var disposition = "Content-Disposition: form-data; name=\"\(part.name)\""
            if let fileName = part.fileName { disposition += "; filename=\"\(fileName)\"" }
            append(disposition + "\r\n")
            append("Content-Type: \(part.contentType)\r\n\r\n")
            body.append(part.data)
            append("\r\n")
        }
        append("--\(boundary)--\r\n")
        return body
    }

    /// Splits a body back into its parts (for the tests and the contract test).
    package static func parse(_ body: Data, boundary: String) -> [Part] {
        let delimiter = Data("--\(boundary)".utf8)
        var parts: [Part] = []
        var searchStart = body.startIndex
        var ranges: [Range<Data.Index>] = []
        while let range = body.range(of: delimiter, in: searchStart..<body.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        for (index, range) in ranges.enumerated() where index + 1 < ranges.count {
            // Each part: CRLF, headers, CRLF CRLF, data, CRLF, then the next delimiter.
            var chunk = body[range.upperBound..<ranges[index + 1].lowerBound]
            guard chunk.starts(with: Data("\r\n".utf8)) else { continue }
            chunk = chunk.dropFirst(2)
            guard let split = chunk.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let headerText = String(decoding: chunk[chunk.startIndex..<split.lowerBound], as: UTF8.self)
            var data = Data(chunk[split.upperBound..<chunk.endIndex])
            if data.suffix(2) == Data("\r\n".utf8) { data = Data(data.dropLast(2)) }
            var name = "", fileName: String?, contentType = ""
            for line in headerText.components(separatedBy: "\r\n") {
                let lower = line.lowercased()
                if lower.hasPrefix("content-type:") {
                    contentType = line.dropFirst("content-type:".count).trimmingCharacters(in: .whitespaces)
                } else if lower.hasPrefix("content-disposition:") {
                    name = Multipart.quoted("name", in: line) ?? ""
                    fileName = Multipart.quoted("filename", in: line)
                }
            }
            parts.append(Part(name: name, fileName: fileName, contentType: contentType, data: data))
        }
        return parts
    }

    private static func quoted(_ key: String, in line: String) -> String? {
        guard let start = line.range(of: "; \(key)=\"") else { return nil }
        let rest = line[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[rest.startIndex..<end])
    }
}

/// The image type from the file's signature (as the server judges it).
package enum ImageSignature {
    package static func contentType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(8))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "image/jpeg" }
        if bytes == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] { return "image/png" }
        if isWebP(data) { return "image/webp" }
        return nil
    }

    /// The screenshot's type: JPEG or PNG only (the spec's `screenshot` part takes no WebP).
    package static func screenshotType(of data: Data) -> String? {
        let type = contentType(of: data)
        return type == "image/jpeg" || type == "image/png" ? type : nil
    }

    /// `RIFF`, 4 bytes of size, then `WEBP`.
    private static func isWebP(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        guard bytes.count == 12 else { return false }
        return bytes[0..<4] == [0x52, 0x49, 0x46, 0x46] && bytes[8..<12] == [0x57, 0x45, 0x42, 0x50]
    }

    /// The file name a part of this type goes with (`<stem>.jpg`, `.png` or `.webp`).
    package static func fileName(_ stem: String, contentType: String) -> String {
        switch contentType {
        case "image/png": return stem + ".png"
        case "image/webp": return stem + ".webp"
        default: return stem + ".jpg"
        }
    }
}
