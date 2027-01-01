import Foundation

/// The words for the person's own feedback: the thread's ⋯ menu (Edit, Delete), the editor and
/// Delete's confirmation. English only for now.
enum OwnFeedbackStrings {
    // The ⋯ menu.
    static let edit = "Edit"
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
    static let undo = "Undo"
    static let undoHint = "Puts it back on your screen."
    /// Announced once the server took it.
    static let deletedAnnouncement = "Deleted"
    static let restoredAnnouncement = "Restored"

    // Failures: the thread stays, and the line shows under the comment (or the reply).
    static let deleteFailed = "Couldn't delete. Try again."
    // After the thread closed (the notice, feedback open or closed).
    static let editNotSavedKept = "Your edit wasn't saved. It's kept in its thread to save again."
    static let deleteFailedOpenIt = "Couldn't delete. Open it to try again."
    static let undoFailed = "Couldn't undo. Try again."
}
