import Foundation

/// The SDK part an error of pintiv's own happened in: the API's `where` (`SDK_PARTS`, shared by
/// every platform's SDK).
package enum DiagnosticsPart: String, Sendable, CaseIterable {
    case start
    case config
    case button
    case shortcut
    case open
    case capture
    case mask
    case sheet
    case draw
    case pins
    case thread
    case upload
    case outbox
    case identity
    case storage
    case network
    case other
}

/// One of pintiv's own frames: where the fail-safe caught the error (its file's name, never a
/// path; the function; the line). The API's `SdkDiagnosticsFrame`.
package struct DiagnosticsFrame: Sendable, Equatable, Hashable {
    package var function: String?
    package var file: String
    package var line: Int

    /// `file` is reduced to its last path component and checked against the API's patterns: a
    /// value they wouldn't take is left out (the function) or replaced (`pintiv.swift`, line 0).
    package init(function: String?, file: String, line: Int) {
        let name = file.split(separator: "/").last.map(String.init) ?? file
        self.file = DiagnosticsReport.matches(name, DiagnosticsReport.filePattern) ? name : "pintiv.swift"
        self.function = function.flatMap { DiagnosticsReport.matches($0, DiagnosticsReport.functionPattern) ? $0 : nil }
        self.line = min(max(0, line), DiagnosticsReport.maxLine)
    }
}

/// A report's `severity` (the spec's `SdkDiagnosticsReport`): `crash` when what the SDK was doing
/// failed (pintiv caught an error of its own, or a feature stopped for the session), `warning` when
/// it went on (a retry that went, a fallback). The API counts a report without one as a crash; this
/// SDK always sends it.
package enum DiagnosticsSeverity: String, Sendable, CaseIterable {
    case crash
    case warning
}

/// One report, as `POST /v1/sdk/diagnostics` takes it (`SdkDiagnosticsReport` in the spec):
/// the SDK and its version (`ios` and this SDK's, or, under a wrapper SDK (`PintivWrapper`), the
/// wrapper's key and version: the spec's "a wrapper's own, not its native SDK's"), the OS's name
/// (`iOS`) and version, the error's type, the SDK part, the frame where pintiv caught it, how many
/// times it happened and its severity. Never a message (an exception's reason or an error's
/// description can hold the app's or the user's text), and nothing about the app, the device or
/// the person.
package struct DiagnosticsReport: Sendable, Equatable {
    /// This SDK's `platform`, in a native app.
    package static let nativePlatform = "ios"
    package static let osName = "iOS"
    /// The API's patterns.
    static let sdkVersionPattern = "^[0-9]{1,4}(\\.[0-9]{1,4}){0,3}([-+][A-Za-z0-9.-]{1,32})?$"
    static let kindPattern = "^[A-Za-z_][A-Za-z0-9_.$]{0,99}$"
    static let filePattern = "^[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}$"
    static let functionPattern = "^[A-Za-z0-9_$.<>()\\[\\]#:, -]{1,200}$"
    static let osVersionPattern = "^(?:[0-9]{1,5}(?:\\.[0-9]{1,5}){0,3}|unknown)$"
    static let maxLine = 10_000_000
    package static let maxCount = 1_000_000

    /// `ios`, or the wrapper's key (`react_native`, `flutter`, `capacitor`, `kmp`).
    package var platform: String
    /// This SDK's version, or the wrapper's.
    package var sdkVersion: String
    package var osVersion: String
    package var kind: String
    package var part: DiagnosticsPart
    package var frame: DiagnosticsFrame?
    package var count: Int
    package var severity: DiagnosticsSeverity

    /// - Parameters:
    ///   - severity: what the report counts as (no default: each place that reports says which).
    ///   - sdkVersion: this SDK's version (tests pass their own).
    ///   - wrapper: the wrapper SDK the app runs under (`PintivWrapper.current`, read when the
    ///     report is made), or nil in a native app. Its key and version replace `ios` and
    ///     `sdkVersion`; a wrapper version the API's `sdkVersion` pattern wouldn't take (so the
    ///     report would be refused) leaves the native identity instead.
    package init(kind: String, part: DiagnosticsPart, frame: DiagnosticsFrame?, severity: DiagnosticsSeverity,
                 count: Int = 1, sdkVersion: String = PintivSDKInfo.version,
                 osVersion: String = DiagnosticsReport.currentOSVersion,
                 wrapper: PintivWrapper? = PintivWrapper.current) {
        self.kind = DiagnosticsReport.kind(kind)
        self.part = part
        self.frame = frame
        self.severity = severity
        self.count = min(max(1, count), DiagnosticsReport.maxCount)
        if let wrapper, DiagnosticsReport.matches(wrapper.version, DiagnosticsReport.sdkVersionPattern) {
            self.platform = wrapper.platform
            self.sdkVersion = wrapper.version
        } else {
            self.platform = DiagnosticsReport.nativePlatform
            self.sdkVersion = sdkVersion
        }
        self.osVersion = DiagnosticsReport.matches(osVersion, DiagnosticsReport.osVersionPattern) ? osVersion : "unknown"
    }

    /// The error's type as the API takes it; `Error` for anything it wouldn't.
    package static func kind(_ raw: String) -> String {
        matches(raw, kindPattern) ? raw : "Error"
    }

    /// The type of a Swift error, as the API takes it: `DecodingError`, `CancellationError`, or for a
    /// nested type its last part; `Error` otherwise. Never the error's description or values.
    package static func kind(of error: Error) -> String {
        let name = String(describing: type(of: error))
        // `Outer.Inner` stays; generic parameters (`Box<Int>`) and anything else go.
        let plain = name.split(separator: "<").first.map(String.init) ?? name
        return kind(plain)
    }

    /// `17.4`, `17.4.1` or `26.0` (ProcessInfo: safe on any thread, no UIKit).
    package static let currentOSVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var text = "\(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion > 0 { text += ".\(version.patchVersion)" }
        return text
    }()

    /// Whether the whole of `value` matches `pattern` (ICU's `$` alone would also take a value
    /// ending in a line break, which the API refuses).
    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
            && !value.contains(where: \.isNewline)
    }

    /// The report's identity for "once per launch": its severity, type, part and frame.
    package var fingerprint: String {
        "\(severity.rawValue)|\(kind)|\(part.rawValue)|\(frame?.file ?? ""):\(frame?.line ?? 0):\(frame?.function ?? "")"
    }

    /// The JSON body: exactly the spec's fields, nothing else.
    package func body() -> Data? {
        var object: [String: Any] = [
            "platform": platform,
            "sdkVersion": sdkVersion,
            "osName": Self.osName,
            "osVersion": osVersion,
            "kind": kind,
            "where": part.rawValue,
            "count": count,
            "severity": severity.rawValue,
        ]
        if let frame {
            var item: [String: Any] = ["file": frame.file, "line": frame.line]
            if let function = frame.function { item["function"] = function }
            object["stack"] = [item]
        }
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

extension APIRequests {
    /// `POST /v1/sdk/diagnostics`: the project key alone (no install ID, identity token, session or
    /// app ID), a fixed `User-Agent` and `Accept-Language` (so the system's, with the app's name,
    /// build and the device's languages, isn't sent), and the report.
    /// Never over a network in Low Data Mode (nobody waits on it; it is then dropped, as any
    /// report that doesn't get through).
    package static func sdkDiagnostics(projectKey: String, base: APIBase?, body: Data) -> APIRequest {
        var request = APIRequest(operationId: "postSdkDiagnostics", method: .post, path: "/v1/sdk/diagnostics",
                   headers: [
                       "X-Project-Key": projectKey,
                       "Content-Type": jsonType,
                       "Accept": jsonType,
                       "User-Agent": "pintiv-ios",
                       "Accept-Language": "en",
                   ],
                   body: body, base: base)
        request.allowsConstrainedNetworkAccess = false
        return request
    }
}

/// Sends pintiv's own errors to pintiv (`POST /v1/sdk/diagnostics`), so a bad SDK release shows
/// before a customer reports it.
///
/// - **Once per fingerprint per launch:** the first time an error (severity, type, part, frame) happens, a
///   report is scheduled `sendDelay` later, off the main thread; repeats before then add to its
///   `count`, and repeats after it are only counted (never sent again). At most
///   `maxReportsPerLaunch` fingerprints per launch: past them, nothing more is kept or sent.
/// - **Never retried, never stored:** one attempt; offline, refused or failed, it is dropped.
///   Nothing is written to disk.
/// - **Off:** `setEnabled(false)` (the app's `diagnostics: false`) drops what waits and takes
///   nothing more. Without a project key (before `configure`), a report is dropped. While the app
///   has pintiv turned off (`allowed` false, read right before each send), nothing goes either.
/// - **Where it goes:** the project key and the API base are read when the error is recorded and
///   kept with it, so a report never goes to a project or host the app switched to afterwards.
///
/// Every member may be called from any thread and never throws; nothing blocks the caller beyond
/// a short lock.
package final class DiagnosticsReporter: @unchecked Sendable {
    package static let maxReportsPerLaunch = 10
    package static let sendDelay: TimeInterval = 3

    /// Where a report goes: the project key and the API base, read when it is recorded. Nil: dropped.
    package typealias Target = @Sendable () -> (projectKey: String, base: APIBase?)?
    /// Runs `work` after `delay` seconds, off the main thread. Tests run it by hand.
    package typealias Scheduler = @Sendable (_ delay: TimeInterval, _ work: @escaping @Sendable () async -> Void) -> Void

    package static let liveScheduler: Scheduler = { delay, work in
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, delay)) {
            Task.detached(priority: .utility) { await work() }
        }
    }

    private let transport: @Sendable () -> HTTPTransporting?
    private let target: Target
    private let schedule: Scheduler
    /// Whether the app lets pintiv upload now (`Pintiv.isEnabled`), read right before a report
    /// goes (never under this class's lock): false drops it.
    private let allowed: @Sendable () -> Bool

    private struct Entry {
        var report: DiagnosticsReport
        var sent: Bool
        var projectKey: String
        var base: APIBase?
    }

    private let lock = NSLock()
    /// Guarded by `lock`, as is everything below.
    private var entries: [String: Entry] = [:]
    private var enabled = true
    /// Bumped by `setEnabled(false)`: a report scheduled before isn't sent.
    private var generation = 0

    /// - Parameter transport: read when a report is sent (so nothing is made until then).
    package init(transport: @escaping @Sendable () -> HTTPTransporting?, target: @escaping Target,
                 schedule: @escaping Scheduler = DiagnosticsReporter.liveScheduler,
                 allowed: @escaping @Sendable () -> Bool = { true }) {
        self.transport = transport
        self.target = target
        self.schedule = schedule
        self.allowed = allowed
    }

    /// On (the default) or off. Off drops what waits and takes nothing until on again.
    package func setEnabled(_ on: Bool) {
        lock.pintivLocked {
            guard enabled != on else { return }
            enabled = on
            if !on {
                entries = entries.filter { $0.value.sent }
                generation += 1
            }
        }
    }

    package var isEnabled: Bool { lock.pintivLocked { enabled } }

    /// Records `report`: a new fingerprint is scheduled for sending; a known one only counts.
    /// Returns whether a send was scheduled. Cheap: safe on the main thread.
    @discardableResult
    package func record(_ report: DiagnosticsReport) -> Bool {
        let key = report.fingerprint
        // Read before the lock: the target's own locks are never taken inside this one.
        let destination = lock.pintivLocked { enabled } ? target() : nil
        let started: Int? = lock.pintivLocked {
            guard enabled else { return nil }
            if var entry = entries[key] {
                entry.report.count = min(entry.report.count + 1, DiagnosticsReport.maxCount)
                entries[key] = entry
                return nil
            }
            guard entries.count < Self.maxReportsPerLaunch,
                  let destination, !destination.projectKey.isEmpty else { return nil }
            entries[key] = Entry(report: report, sent: false, projectKey: destination.projectKey,
                                 base: destination.base)
            return generation
        }
        guard let started else { return false }
        schedule(Self.sendDelay) { [weak self] in await self?.send(key, generation: started) }
        return true
    }

    /// The reports recorded this launch, sent or waiting (tests).
    package var recorded: [DiagnosticsReport] {
        lock.pintivLocked { entries.values.map(\.report).sorted { $0.fingerprint < $1.fingerprint } }
    }

    /// Sends the waiting report for `key`, once; dropped on any failure.
    package func send(_ key: String, generation started: Int) async {
        // Turned off by the app since it was recorded: dropped, never sent.
        guard allowed() else {
            PintivNetLog.debug("diagnostics: report dropped (pintiv is off)")
            return
        }
        let entry: Entry? = lock.pintivLocked {
            guard enabled, generation == started, var entry = entries[key], !entry.sent else { return nil }
            entry.sent = true
            entries[key] = entry
            return entry
        }
        guard let entry else { return }
        guard let transport = transport(), let body = entry.report.body() else {
            PintivNetLog.debug("diagnostics: report dropped (no body)")
            return
        }
        let request = APIRequests.sdkDiagnostics(projectKey: entry.projectKey, base: entry.base, body: body)
        // The last check before it goes.
        guard allowed() else {
            PintivNetLog.debug("diagnostics: report dropped (pintiv is off)")
            return
        }
        switch await transport.send(request) {
        case .success(let response) where response.isSuccess:
            PintivNetLog.debug("diagnostics: report sent")
        default:
            PintivNetLog.debug("diagnostics: report dropped (not sent)")
        }
    }
}
