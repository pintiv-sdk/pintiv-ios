import FeedbackNetwork

/// Which pintiv API the SDK sends to, picked with `Pintiv.configure(projectKey:apiHost:)`.
///
/// An enum, so no other host can be set in any build: there is no way to pass a URL. The same
/// two values exist in Debug and Release builds (TestFlight builds are Release builds).
///
/// A typical host app picks staging for its internal builds and production for App Store builds,
/// by build configuration, for example with a Swift flag that only the internal configuration
/// sets (`SWIFT_ACTIVE_COMPILATION_CONDITIONS = PINTIV_STAGING`):
///
/// ```swift
/// #if PINTIV_STAGING
/// Pintiv.configure(projectKey: stagingProjectKey, apiHost: .staging)
/// #else
/// Pintiv.configure(projectKey: productionProjectKey)   // apiHost: .production, the default
/// #endif
/// ```
///
/// Each host has its own projects and keys: use the key of a project on the host you pick.
public enum PintivAPIHost: Sendable, Equatable, CaseIterable {
    /// `https://api.pintiv.com`: the default.
    case production
    /// `https://staging.api.pintiv.com`: for internal and test builds of the app, until it ships.
    case staging

    /// The host name requests go to (always over HTTPS).
    public var hostName: String {
        base.host
    }

    /// The API base this value maps to: two fixed HTTPS hosts, nothing else.
    var base: APIBase {
        switch self {
        case .production: return .production
        case .staging: return .staging
        }
    }
}
