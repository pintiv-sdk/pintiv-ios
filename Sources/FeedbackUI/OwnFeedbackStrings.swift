import Foundation

/// The words for the person's own feedback: the thread's ⋯ menu (Edit, Archive, Delete), the
/// editor, Delete's confirmation, the "Archived" toast and My feedback › Archived. English only
/// for now.
enum OwnFeedbackStrings {
    // The ⋯ menu.
    static let edit = "Edit"
    static let archive = "Archive"
    static let delete = "Delete"
    static let replyActions = "Reply actions"
    static let deleteReply = "Delete reply"

    // Edit: the comment becomes the field, with Cancel and Save under it.
    static let editLabel = "Edit the text"
    static let save = "Save"
    static let savedAnnouncement = "Saved"
    static let saveFailed = "Couldn't save. Try again."
    /// A `409 edit_closed` on Save: the text stays in the field.
    static let editClosed = "The team has replied, so this can't be edited now."
    /// A `409 edit_closed` on a reply's Delete, under that reply.
    static let replyEditClosed = "The team has replied, so this can't be changed now."

    // Delete's confirmation (the system alert).
    static let deleteFeedbackTitle = "Delete this comment?"
    static let deleteFeedbackMessage = "The pin and its thread go for everyone. This can't be undone."
    static let deleteReplyTitle = "Delete this reply?"
    static let deleteReplyMessage = "It goes for everyone. This can't be undone."
    static let cancel = "Cancel"

    // After.
    static let archivedToast = "Archived. It's in My feedback › Archived."
    static let undo = "Undo"
    static let undoHint = "Puts it back on your screen."
    /// Announced once the server took it.
    static let archivedAnnouncement = "Archived"
    static let deletedAnnouncement = "Deleted"
    static let restoredAnnouncement = "Restored"

    // Failures: the thread stays, and the line shows under the comment (or the reply).
    static let archiveFailed = "Couldn't archive. Try again."
    static let deleteFailed = "Couldn't delete. Try again."
    // After the thread closed (the notice, feedback open or closed).
    static let editNotSavedKept = "Your edit wasn't saved. It's kept in its thread to save again."
    static let deleteFailedOpenIt = "Couldn't delete. Open it to try again."
    static let restoreFailed = "Couldn't restore. Try again."
    static let undoFailed = "Couldn't undo. Try again."

    // My feedback › Archived.
    static let archivedTitle = "Archived"
    static let backFromArchived = "Back to My feedback"
    static let restore = "Restore"
    static let restoreHint = "Puts it back in My feedback."
    static let archivedChip = "Archived"
    static let archivedEmpty = "Nothing archived."

    /// My feedback's last row: "Archived (2)".
    static func archivedRow(_ count: Int) -> String { "Archived (\(max(0, count)))" }

    /// "Kept here 90 days, then off your list. The team still has them."
    static func keptNote(days: Int) -> String {
        "Kept here \(days) \(days == 1 ? "day" : "days"), then off your list. The team still has them."
    }

    /// "On your list until Mar 11".
    static func onListUntil(_ date: String) -> String { "On your list until \(date)" }
}
