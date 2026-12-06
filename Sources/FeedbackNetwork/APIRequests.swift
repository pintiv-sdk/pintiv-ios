import Foundation

/// The SDK's version, sent in each submission's `meta.sdkVersion` and in `X-Pintiv-Sdk-Version` on
/// `GET /v1/sdk/config`: the one place it is set.
package enum PintivSDKInfo {
    package static let version = "0.1.0"
}

/// What `GET /v1/sdk/config` tells the API about the SDK and the app, for the project's install
/// status, as the pintiv API's specification defines it: which SDK, its version and the app's bundle ID, in
/// three headers on that request only. Never `X-Pintiv-Os` (the React Native SDK's: the native SDK
/// implies it), and nothing about the device, the OS version, the installation or the app's user.
package struct InstallReport: Sendable, Equatable {
    package static let platformHeader = "X-Pintiv-Platform"
    package static let sdkVersionHeader = "X-Pintiv-Sdk-Version"
    package static let appIdHeader = "X-Pintiv-App-Id"
    /// Every header the report may send.
    package static let headerNames = [platformHeader, sdkVersionHeader, appIdHeader]

    /// The spec's `ProjectPlatform` for this SDK.
    package static let platform = "ios"

    package var sdkVersion: String
    /// The host app's bundle ID; nil when the app has none (the header is left out then).
    package var appId: String?

    /// This app's report, read once (`Bundle` is safe off the main thread).
    package static let current = InstallReport(bundleIdentifier: Bundle.main.bundleIdentifier)

    package init(bundleIdentifier: String?, sdkVersion: String = PintivSDKInfo.version) {
        self.sdkVersion = sdkVersion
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
        if let appId { headers[InstallReport.appIdHeader] = appId }
        return headers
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

    /// The URL of an API path with an optional query. Nil only when the parts can't make a URL.
    package func url(path: String, query: [URLQueryItem] = []) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }
}

/// What every request the SDK sends needs: the project key and the installation's ID, plus the
/// identity token and the end-user session where a route takes them.
package struct RequestCredentials: Sendable, Equatable {
    package var projectKey: String
    package var installId: String
    /// The host app's HS256 identity token (`Authorization: Bearer`), submissions only.
    package var identityToken: String?
    /// The end-user session (`X-Pintiv-Session`).
    package var sessionToken: String?
    /// The API these credentials belong to, read with them: every request built from them goes
    /// there, even if the app switches hosts meanwhile, so a session or key never reaches an API
    /// it wasn't read for. Nil (tests) means the transport's current base.
    package var base: APIBase?

    package init(projectKey: String, installId: String, identityToken: String? = nil, sessionToken: String? = nil,
                 base: APIBase? = nil) {
        self.projectKey = projectKey
        self.installId = installId
        self.identityToken = identityToken
        self.sessionToken = sessionToken
        self.base = base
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
        case delete = "DELETE"
    }

    /// The spec's `operationId`, for the contract test and debug logs.
    package var operationId: String
    package var method: Method
    package var path: String
    package var headers: [String: String]
    package var body: Data?
    /// The API it goes to (its credentials' base); nil for the transport's current base.
    package var base: APIBase? = nil

    package func urlRequest(base: APIBase) -> URLRequest? {
        guard let url = base.url(path: path) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: HTTPTransport.requestTimeout)
        request.httpMethod = method.rawValue
        request.httpShouldHandleCookies = false
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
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

    private static func baseHeaders(_ credentials: RequestCredentials) -> [String: String] {
        [
            "X-Project-Key": credentials.projectKey,
            "X-Install-Id": credentials.installId,
            "Accept": jsonType,
        ]
    }

    /// `GET /v1/sdk/config`, with the install report's headers (this request only).
    package static func config(_ credentials: RequestCredentials, report: InstallReport = .current) -> APIRequest {
        let headers = baseHeaders(credentials).merging(report.headers) { base, _ in base }
        return APIRequest(operationId: "getSdkConfig", method: .get, path: "/v1/sdk/config",
                          headers: headers, body: nil, base: credentials.base)
    }

    /// `POST /v1/submissions`: `meta` as JSON and, when there is one, the masked screenshot, as
    /// `multipart/form-data`. The identity token and the session go along when the SDK has them.
    package static func submission(_ credentials: RequestCredentials, idempotencyKey: String,
                                   meta: SubmissionMeta, screenshot: Data?,
                                   boundary: String = Multipart.makeBoundary()) -> APIRequest? {
        guard let metaJSON = try? meta.jsonData() else { return nil }
        var parts = [Multipart.Part(name: "meta", fileName: nil, contentType: jsonType, data: metaJSON)]
        if let screenshot, let type = ImageSignature.contentType(of: screenshot) {
            parts.append(Multipart.Part(name: "screenshot", fileName: type == "image/png" ? "screenshot.png" : "screenshot.jpg",
                                        contentType: type, data: screenshot))
        }
        var headers = baseHeaders(credentials)
        headers["Idempotency-Key"] = idempotencyKey
        headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
        if let token = credentials.identityToken { headers["Authorization"] = "Bearer \(token)" }
        if let session = credentials.sessionToken { headers["X-Pintiv-Session"] = session }
        return APIRequest(operationId: "createSubmission", method: .post, path: "/v1/submissions",
                          headers: headers, body: Multipart.body(parts, boundary: boundary), base: credentials.base)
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
        return nil
    }
}
