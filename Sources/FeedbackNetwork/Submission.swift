import Foundation

/// The app and device facts every submission carries.
package struct DeviceInfo: Sendable, Equatable {
    package var appVersion: String
    package var build: String
    package var osVersion: String
    package var deviceModel: String
    package var locale: String

    package init(appVersion: String, build: String, osVersion: String, deviceModel: String, locale: String) {
        self.appVersion = appVersion
        self.build = build
        self.osVersion = osVersion
        self.deviceModel = deviceModel
        self.locale = locale
    }

    /// Read from the bundle, `ProcessInfo` and `uname` (no UIKit, so any thread may call it).
    package static func current(bundle: Bundle = .main, locale: Locale = .current) -> DeviceInfo {
        let info = bundle.infoDictionary ?? [:]
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var os = "\(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion > 0 { os += ".\(version.patchVersion)" }
        return DeviceInfo(appVersion: field(info["CFBundleShortVersionString"] as? String, max: 64),
                          build: field(info["CFBundleVersion"] as? String, max: 64),
                          osVersion: os,
                          deviceModel: field(modelIdentifier(), max: 128),
                          locale: bcp47(locale.identifier))
    }

    static func field(_ value: String?, max: Int) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "unknown" : prefix(trimmed, scalars: max)
    }

    /// The first `count` Unicode scalars (the spec's lengths count code points, not characters).
    package static func prefix(_ value: String, scalars count: Int) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: value.unicodeScalars.prefix(count))
        return String(scalars)
    }

    static func modelIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// A locale identifier as a BCP 47 tag the spec accepts (`en_US@rg=…` → `en-US`); `und` when
    /// it can't be made to fit.
    package static func bcp47(_ identifier: String) -> String {
        let base = identifier.split(separator: "@").first.map(String.init) ?? ""
        let tag = base.replacingOccurrences(of: "_", with: "-")
        let pattern = "^[A-Za-z]{2,3}([_-][A-Za-z0-9]{1,8})*$"
        guard (2...35).contains(tag.count), tag.range(of: pattern, options: .regularExpression) != nil else { return "und" }
        return tag
    }
}

/// The `meta` part of `POST /v1/submissions`, as the spec's `SubmissionMeta` lists it.
package struct SubmissionMeta: Sendable, Equatable {
    package var comment: String
    package var type: FeedbackType?
    package var screenId: String?
    package var device: DeviceInfo
    /// This SDK's version; under a wrapper (`PintivWrapper`), the wrapper's, as the spec's
    /// `SubmissionMeta.sdkVersion` says (the request's `User-Agent` names both). `platform` stays `ios`.
    package var sdkVersion = PintivWrapper.current?.version ?? PintivSDKInfo.version
    package var contactEmail: String?
    /// With a screenshot only.
    package var pin: DraftPin?
    /// About the whole screen (`meta.target: screen`): never with `pin` or
    /// `anchor`, which the JSON then leaves out whatever they hold.
    package var wholeScreen = false
    /// With a screenshot only.
    package var capture: CaptureMetadata?
    /// The app's context (`Pintiv.context`): at most 20 pairs the server keeps. Nil or empty:
    /// `context` isn't sent.
    package var context: [String: String]?
    /// What the pin points at (pins on): sent only with `pin`, at most 1 KB.
    package var anchor: PinAnchor?
    /// The drawing's marks (with a screenshot only), already within the server's limits
    /// (`DrawAnnotations.sendable`). Nil or empty: `annotations` isn't sent.
    package var annotations: [DrawAnnotation]?
    /// The person's choice about update emails for this feedback: `false` when they turned them
    /// off, `true` when they turned them back on; nil (not sent) when they chose nothing.
    package var updates: Bool?

    /// The JSON the spec asks for: `type` and `screenId` are always there (null when unknown),
    /// optional fields only when set.
    package func jsonObject() -> [String: Any] {
        var object: [String: Any] = [
            "comment": comment,
            "type": type?.rawValue ?? NSNull(),
            "screenId": screenId ?? NSNull(),
            "appVersion": device.appVersion,
            "build": device.build,
            "platform": "ios",
            "osVersion": device.osVersion,
            "deviceModel": device.deviceModel,
            "sdkVersion": sdkVersion,
            "locale": device.locale,
        ]
        if let contactEmail { object["contactEmail"] = contactEmail }
        if let context, !context.isEmpty { object["context"] = context }
        if wholeScreen {
            object["target"] = "screen"
        } else if let pin {
            object["annotation"] = ["type": "pin", "x": SubmissionMeta.decimal(pin.x), "y": SubmissionMeta.decimal(pin.y)]
            if let anchor = anchor?.sendable { object["anchor"] = anchor.jsonObject() }
        }
        if let annotations, !annotations.isEmpty { object["annotations"] = annotations.map { $0.jsonObject() } }
        if let updates { object["updates"] = updates }
        if let capture {
            object["capture"] = [
                "width": capture.width,
                "height": capture.height,
                "orientation": capture.orientation.rawValue,
                "scale": capture.scale,
                "safeArea": ["top": capture.safeAreaTop, "bottom": capture.safeAreaBottom],
                "keyboardVisible": capture.keyboardVisible,
            ]
            // The level the screenshot was masked at: product analytics only, never stored.
            if let hiding = capture.screenshotHiding { object["screenshotHiding"] = hiding }
        }
        return object
    }

    package func jsonData() throws -> Data {
        try JSONSerialization.data(withJSONObject: jsonObject(), options: [.sortedKeys])
    }

    /// The rounded value as a decimal, so the JSON says `0.1235`, not `0.12350000000000001`.
    static func decimal(_ value: Double) -> NSDecimalNumber {
        NSDecimalNumber(string: String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), rounded(value)))
    }

    /// 0 to 1, at most four decimal places.
    static func rounded(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (min(1, max(0, value)) * 10_000).rounded() / 10_000
    }
}

/// Why a submission (or a sign-in request) failed, mapped from the response.
package enum APIFailure: Error, Sendable, Equatable {
    /// No project key was configured.
    case notConfigured
    /// The remote off switch is on (`403 feedback_disabled`, or the config said so).
    case feedbackDisabled
    /// The network failed on every try.
    case network
    /// The server failed (`5xx`) on every try.
    case server(status: Int)
    /// `429`: too many requests; `retryAfter` when the server said how long.
    case rateLimited(retryAfter: TimeInterval?)
    /// `400` (`invalid_request`), or the SDK refused to send something the spec forbids.
    case invalidRequest
    /// `400 invalid_code` (sign-in).
    case invalidCode
    /// `401`: the key, identity token or session (`code` says which).
    case unauthorized(code: String?)
    /// `404 signin_method_unavailable`.
    case signInMethodUnavailable
    /// `409`: the idempotency key was used for another submission.
    case conflict
    /// `409 edit_closed` on a pins route: the team has acted on the feedback (a reply, or a status
    /// people can see), so its author can no longer edit it, nor delete a reply written before.
    /// Only the pins routes tell it apart: everywhere else a `409` stays `conflict`.
    case editClosed
    /// `413`, or a screenshot over `upload.maxBytes` (refused before sending).
    case payloadTooLarge
    /// `415`.
    case unsupportedMediaType
    /// A `2xx` whose body wasn't what the spec says.
    case invalidResponse
    /// Cancelled (for example by `Pintiv.reset()`).
    case cancelled
    /// `403 feature_off`: the feature the route belongs to (pins) is off for this install's level.
    case featureOff
    /// Any other status.
    case unexpected(status: Int)

    /// `400` `too_many_images` is `invalidRequest` (the SDK never sends more than 3), and `413`
    /// `image_too_large` is `payloadTooLarge`, as every other refusal of those statuses.
    package static func from(_ response: HTTPResponse, now: Date) -> APIFailure {
        let code = response.errorCode
        switch response.status {
        case 400: return code == "invalid_code" ? .invalidCode : .invalidRequest
        case 401: return .unauthorized(code: code)
        case 403 where code == "feature_off": return .featureOff
        case 403: return .feedbackDisabled
        case 404: return .signInMethodUnavailable
        case 409: return .conflict
        case 413: return .payloadTooLarge
        case 415: return .unsupportedMediaType
        case 429: return .rateLimited(retryAfter: RetryAfter.seconds(response.headers["retry-after"], now: now))
        case 500...599: return .server(status: response.status)
        default: return .unexpected(status: response.status)
        }
    }

    package static func from(_ failure: TransportFailure) -> APIFailure {
        switch failure {
        case .network: return .network
        case .cancelled: return .cancelled
        case .invalidRequest: return .invalidRequest
        }
    }

    /// Whether the server said the end-user session is no longer good.
    package var isInvalidSession: Bool { self == .unauthorized(code: "invalid_session") }
}

/// Network events, counts only. FeedbackUI turns them into `PintivEvent`s.
package enum NetworkEvent: String, Sendable, CaseIterable {
    case submitted
    case submitFailed
    case retried
    case signInStarted
    case signInCompleted
    case signInFailed
}

/// Why a send failed (`submitFailed`'s `reason`). A small closed set, no text from the answer.
package enum SubmitFailureReason: String, Sendable, CaseIterable {
    /// `401`: the project key, the identity token or the sign-in session was refused (and the
    /// comment couldn't be kept for a newer one).
    case unauthorized
    /// Refused for good for what it holds (`400` and any other refusal).
    case refused
    /// Too large (`413`, or over the project's upload limit before sending).
    case tooLarge
    /// A type the server doesn't take (`415`).
    case unsupported
    /// Feedback is off: the project turned it off (`403`), the feature is off, or the app turned
    /// pintiv off (`isEnabled = false`).
    case disabled
    /// No answer on every try, and it couldn't be kept on the device.
    case network
    /// The server couldn't take it now (`408`, `429`, `5xx`) on every try, and it couldn't be kept.
    case server

    package init(_ failure: APIFailure) {
        switch failure {
        case .unauthorized: self = .unauthorized
        case .payloadTooLarge: self = .tooLarge
        case .unsupportedMediaType: self = .unsupported
        case .feedbackDisabled, .featureOff, .notConfigured: self = .disabled
        case .network, .cancelled: self = .network
        case .server, .rateLimited, .unexpected(status: 408): self = .server
        case .invalidRequest, .invalidCode, .signInMethodUnavailable, .conflict, .editClosed, .invalidResponse,
             .unexpected: self = .refused
        }
    }
}

/// Sends a request, retrying it as `RetryPolicy` says (each retry reports `retried`).
package struct RetryingSender: Sendable {
    package var transport: HTTPTransporting
    package var clock: PintivClock
    package var policy: RetryPolicy
    package var onRetry: @Sendable () -> Void
    /// Asked right before each try, the first included: false stops it (`cancelled`), nothing sent.
    package var mayContinue: @Sendable () -> Bool = { true }

    package func send(_ request: APIRequest) async -> Result<HTTPResponse, TransportFailure> {
        var retries = 0
        while true {
            guard mayContinue() else { return .failure(.cancelled) }
            let outcome = await transport.send(request)
            if Task.isCancelled { return .failure(.cancelled) }
            switch policy.decide(outcome, retriesSoFar: retries, now: clock.now()) {
            case .stop:
                return outcome
            case .retry(let delay):
                retries += 1
                PintivNetLog.debug("\(request.operationId) retry \(retries) in \(String(format: "%.1f", delay)) s")
                onRetry()
                do {
                    try await clock.sleep(seconds: delay)
                } catch {
                    return .failure(.cancelled)
                }
            }
        }
    }
}

/// `POST /v1/submissions` for a draft: validated against the spec's limits before it is sent,
/// retried up to 3 times with the draft's own idempotency key, a success only on a `2xx`.
package enum SubmissionBuilder {
    static let maxCommentLength = 5000
    static let maxScreenIdLength = 200

    /// The meta and screenshot for a draft, or why it can't be sent.
    /// `context` is checked again against the spec's limits (the first 20 valid pairs in sorted
    /// key order), so whatever the caller passes, the server drops nothing.
    package static func build(_ draft: Draft, device: DeviceInfo, maxUploadBytes: Int,
                              context: [String: String] = [:]) -> Result<(SubmissionMeta, Data?), APIFailure> {
        let comment = draft.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty, comment.unicodeScalars.count <= maxCommentLength else { return .failure(.invalidRequest) }
        var screenshot = draft.screenshot
        if screenshot?.isEmpty == true { screenshot = nil }
        if let data = screenshot {
            guard ImageSignature.screenshotType(of: data) != nil else { return .failure(.unsupportedMediaType) }
            guard data.count <= maxUploadBytes else { return .failure(.payloadTooLarge) }
        }
        if case .failure(let failure) = checkImages(draft.images) { return .failure(failure) }
        var email = draft.contactEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = email, !(3...320).contains(value.unicodeScalars.count) || !value.contains("@") { email = nil }
        let screenId = draft.screenId.flatMap { $0.isEmpty ? nil : DeviceInfo.prefix($0, scalars: maxScreenIdLength) }
        var meta = SubmissionMeta(comment: comment, type: draft.type, screenId: screenId, device: device,
                                  contactEmail: email,
                                  pin: screenshot == nil ? nil : draft.pin,
                                  capture: screenshot == nil ? nil : draft.capture.map(clamped),
                                  context: keptContext(context),
                                  anchor: screenshot == nil || draft.pin == nil ? nil : draft.anchor?.sendable,
                                  annotations: screenshot == nil ? nil : sendableAnnotations(draft.annotations),
                                  updates: draft.updatesChoice)
        if draft.wholeScreen {
            meta.wholeScreen = true
            meta.pin = nil
            meta.anchor = nil
        }
        return .success((meta, screenshot))
    }

    /// The attached images as the server takes them: at most 3 (`invalidRequest`), each
    /// non-empty (`invalidRequest`), at most 2,097,152 bytes (`payloadTooLarge`) and a JPEG, PNG
    /// or WebP by its signature (`unsupportedMediaType`). Never trimmed: what is sent is what the
    /// person attached, or nothing.
    package static func checkImages(_ images: [Data]) -> Result<Void, APIFailure> {
        guard images.count <= APIRequests.maxImages else { return .failure(.invalidRequest) }
        for image in images {
            guard !image.isEmpty else { return .failure(.invalidRequest) }
            guard image.count <= APIRequests.maxImageBytes else { return .failure(.payloadTooLarge) }
            guard ImageSignature.contentType(of: image) != nil else { return .failure(.unsupportedMediaType) }
        }
        return .success(())
    }

    /// The drawing's marks within the server's limits; nil when none is left.
    static func sendableAnnotations(_ marks: [DrawAnnotation]) -> [DrawAnnotation]? {
        guard !marks.isEmpty else { return nil }
        let kept = DrawAnnotations.sendable(marks)
        return kept.isEmpty ? nil : kept
    }

    /// The pairs the server keeps, at most `IdentityStore.maxContextKeys` (the first in sorted key
    /// order); nil when none is left.
    static func keptContext(_ context: [String: String]) -> [String: String]? {
        let valid = context.filter { IdentityStore.isValidContextPair($0.key, $0.value) }
        var kept: [String: String] = [:]
        for key in valid.keys.sorted().prefix(IdentityStore.maxContextKeys) { kept[key] = valid[key] }
        return kept.isEmpty ? nil : kept
    }

    static func clamped(_ capture: CaptureMetadata) -> CaptureMetadata {
        var value = capture
        value.width = min(10_000, max(1, value.width))
        value.height = min(10_000, max(1, value.height))
        value.scale = value.scale.isFinite && value.scale > 0 ? min(10, value.scale) : 1
        value.safeAreaTop = value.safeAreaTop.isFinite ? min(10_000, max(0, value.safeAreaTop)) : 0
        value.safeAreaBottom = value.safeAreaBottom.isFinite ? min(10_000, max(0, value.safeAreaBottom)) : 0
        // Only a value the API knows (it answers 400 to any other): anything else isn't sent.
        if let hiding = value.screenshotHiding, !ScreenshotHidingValue.all.contains(hiding) { value.screenshotHiding = nil }
        return value
    }

    /// The submission's ID from a `201`, if the body has one.
    package static func submissionId(from response: HTTPResponse) -> String? {
        guard response.body.count <= HTTPTransport.maxResponseBytes,
              let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else { return nil }
        return object["id"] as? String
    }
}
