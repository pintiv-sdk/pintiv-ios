import FeedbackNetwork
import Foundation

/// The words for reporting someone else's feedback and hiding a person, and My feedback's Hidden
/// people. English only for now. A person without a name the server gives (not signed in, not
/// identified) is "this person".
enum ModerationStrings {
    // The ⋯ menu on someone else's feedback.
    static let report = "Report"
    /// "Hide Sam", or "Hide this person".
    static func hideMenu(_ name: String?) -> String { "Hide \(name ?? thisPerson)" }
    static let thisPerson = "this person"

    // Report: why.
    static let reasonsTitle = "What’s wrong with it?"
    static func reason(_ reason: ReportReason) -> String {
        switch reason {
        case .spam: return "It’s spam"
        case .abusive: return "It’s rude or abusive"
        case .privateInformation: return "It shows private information"
        case .somethingElse: return "Something else"
        }
    }
    static let reportButton = "Report"
    static let reportHint = "Hides it for you and tells the team why."
    static let pickReasonHint = "Pick a reason first."
    static let reportFailed = "Couldn't report. Try again."
    /// After: gone for the person right away.
    static let reported = "Reported. You won’t see it again."
    static let undoHint = "Shows it again."
    static let undoFailed = "Couldn't undo. Try again."

    // Hide a person: the confirmation.
    /// "Hide everything from Sam?"
    static func hideTitle(_ name: String?) -> String { "Hide everything from \(name ?? thisPerson)?" }
    /// "You won’t see Sam’s pins, comments or reactions in this app. Sam isn’t told."
    static func hideMessage(_ name: String?) -> String {
        guard let name else {
            return "You won’t see this person’s pins, comments or reactions in this app. They aren’t told."
        }
        return "You won’t see \(name)’s pins, comments or reactions in this app. \(name) isn’t told."
    }
    static func hideConfirm(_ name: String?) -> String { hideMenu(name) }
    static let cancel = "Cancel"
    static let hideFailed = "Couldn't hide. Try again."
    /// The server's limit on hidden people (500): no "Try again", it can't work yet.
    static let hideLimit = "You can't hide more people. Show someone again in My feedback first."
    static let hiddenAnnouncement = "Hidden"

    // My feedback › Hidden people.
    static let hiddenPeopleTitle = "Hidden people"
    static let hiddenPeopleNote = "You don’t see their pins, comments or reactions in this app. They aren’t told."
    /// My feedback's link: "Hidden people", its count beside it.
    static func hiddenPeopleLinkLabel(_ count: Int) -> String { "Hidden people, \(max(0, count))" }
    static let hiddenPeopleLinkHint = "Shows the people you hid."
    static let backFromHiddenPeople = "Back to My feedback"
    /// "Hidden Dec 26".
    static func hiddenOn(_ day: String) -> String { "Hidden \(day)" }
    static let showAgain = "Show again"
    static let showAgainHint = "Brings their pins, comments and reactions back."
    static let showAgainFailed = "Couldn't show again. Try again."
    static let shownAgainAnnouncement = "Shown again"
    static let hiddenPeopleEmpty = "Nobody is hidden."
}
