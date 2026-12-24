import FeedbackNetwork
import Foundation

// Who sees the features behind their own level (drawing, similar, My feedback, the screenshot
// prompt, shake): each one's level from the config (`off`, `testers`, `everyone`)
// and the install's tester status, worked out as pins' is (debug, TestFlight, internal, or an
// identity token with `tester: true`). Pure logic, unit-tested.

/// One of the features behind its own level in the config.
enum PintivFeature: String, CaseIterable, Sendable {
    case drawing
    case similar
    case myFeedback
    case screenshotPrompt
    case shake

    func level(in levels: FeatureLevels) -> FeatureLevel {
        switch self {
        case .drawing: return levels.drawing
        case .similar: return levels.similar
        case .myFeedback: return levels.myFeedback
        case .screenshotPrompt: return levels.screenshotPrompt
        case .shake: return levels.shake
        }
    }
}

enum FeatureGate {
    /// Whether `level` lets this install see the feature: `everyone`, or `testers` and this install
    /// is one. `off`: never.
    static func isOn(_ level: FeatureLevel, identityIsTester: Bool, environment: PinsGate.Environment) -> Bool {
        switch level {
        case .off: return false
        case .everyone: return true
        case .testers: return PinsGate.isTester(identityIsTester: identityIsTester, environment: environment)
        }
    }

    /// Whether `feature` is on for this install under `setup`.
    static func isOn(_ feature: PintivFeature, _ setup: FeaturesSetup,
                     environment: PinsGate.Environment = PinsGate.currentEnvironment) -> Bool {
        isOn(feature.level(in: setup.levels), identityIsTester: setup.identityIsTester, environment: environment)
    }
}

/// What those features need from the network. In the app it is `PintivNetwork`; tests give a
/// fake. Every call is safe from any thread and never throws: failures come back as `APIFailure`.
protocol FeaturesClient: AnyObject, Sendable {
    /// The config's feature levels, `branding.poweredBy` and `statuses`, from the cached config.
    func featuresSetup() -> FeaturesSetup
    /// `POST /v1/sdk/similar`.
    func similar(screen: String, text: String) async -> Result<[SimilarItem], APIFailure>
    /// `GET /v1/sdk/me/feedback`.
    func myFeedback() async -> Result<[MyFeedbackItem], APIFailure>
    /// `POST /v1/sdk/me/feedback/{id}/seen`.
    func markSeen(feedbackId: String) async -> Result<Void, APIFailure>
    /// `GET /v1/sdk/feedback/{id}/thread`.
    func thread(feedbackId: String) async -> Result<PinThread, APIFailure>
    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/upvote`.
    func setUpvote(feedbackId: String, on: Bool) async -> Result<UpvoteState, APIFailure>
    /// The Branding kept from an earlier launch, while no config is in memory yet; nil once one
    /// is, or with none kept.
    func keptBranding() -> BrandingConfig?
    /// `GET /v1/sdk/me/feedback?archived=true`: what the person archived.
    func myArchivedFeedback() async -> Result<[MyFeedbackItem], APIFailure>
    /// Whether the config in use turned feedback off. Memory only.
    var isRemotelyDisabled: Bool { get }
}

extension FeaturesClient {
    /// Fakes: from their setup.
    var isRemotelyDisabled: Bool { featuresSetup().remoteOff }

    /// Fakes: nothing kept.
    func keptBranding() -> BrandingConfig? { nil }

    /// Fakes without an archived list: none archived.
    func myArchivedFeedback() async -> Result<[MyFeedbackItem], APIFailure> { .success([]) }
}

extension PintivNetwork: FeaturesClient {}
