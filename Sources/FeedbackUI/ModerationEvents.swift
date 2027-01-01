import FeedbackNetwork
import Foundation

/// The events of reporting someone else's feedback, hiding a person, My feedback's Hidden people
/// and its empty state's button: the web SDK's events for the same steps, with its properties
/// (what was reported, `on`: `feedback`; the reason picked, one of four; how many people are
/// hidden), and three of iOS's own. Never the comment, a name or an ID.
@MainActor
enum ModerationEvents {
    enum Kind {
        case menuShown
        case reasonsShown
        case reported(ReportReason)
        case reportFailed
        case reportUndone
        case reportUndoFailed
        case hideShown
        case hidden
        case hideFailed
        case hiddenPeopleLinkShown(count: Int)
        case hiddenPeopleShown(count: Int)
        case shownAgain
        case showAgainFailed
        case leaveFeedbackShown
        case leaveFeedbackTapped
    }

    /// Reports go on someone else's feedback (its comment) only: the replies' aren't offered.
    static let reportedOn = "feedback"

    @_optimize(size)
    static func emit(_ kind: Kind) {
        let event: PintivEvent
        var target: String?
        var reason: String?
        var count: Int?
        switch kind {
        case .menuShown: event = .reportHideMenuShown
        case .reasonsShown:
            event = .reportStarted
            target = reportedOn
        case .reported(let picked):
            event = .feedbackReported
            target = reportedOn
            reason = picked.rawValue
        case .reportFailed, .reportUndoFailed:
            event = .reportFailed
            target = reportedOn
        case .reportUndone:
            event = .reportUndone
            target = reportedOn
        case .hideShown: event = .hidePersonStarted
        case .hidden: event = .personHidden
        case .hideFailed: event = .personHideFailed
        case .hiddenPeopleLinkShown(let people):
            event = .hiddenPeopleShown
            count = max(0, people)
        case .hiddenPeopleShown(let people):
            event = .hiddenPeopleOpened
            count = max(0, people)
        case .shownAgain: event = .personShownAgain
        case .showAgainFailed: event = .personShowAgainFailed
        case .leaveFeedbackShown: event = .myFeedbackLeaveFeedbackShown
        case .leaveFeedbackTapped: event = .myFeedbackLeaveFeedbackTapped
        }
        PintivStore.shared.emit(event, properties: PintivEventProperties(count: count, reason: reason, target: target))
    }
}
