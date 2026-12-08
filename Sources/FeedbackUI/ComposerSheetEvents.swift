import Foundation

// The comment sheet's lowering and the discard question (frame 8), counts only: each maps to a
// public `PintivEvent`, with no properties.

enum ComposerSheetEvent: Equatable, CaseIterable {
    case lowered
    case restored
    case pinMovedBeforeSend
    case discardAsked
    case discarded
}

@MainActor
enum ComposerSheetEvents {
    /// Test hook: every event, in order.
    static var eventsForTests: [ComposerSheetEvent]?

    static func emit(_ event: ComposerSheetEvent) {
        eventsForTests?.append(event)
        PintivStore.shared.emit(mapped(event))
    }

    nonisolated static func mapped(_ event: ComposerSheetEvent) -> PintivEvent {
        switch event {
        case .lowered: return .composerLowered
        case .restored: return .composerRestored
        case .pinMovedBeforeSend: return .pinMovedBeforeSend
        case .discardAsked: return .feedbackDiscardAsked
        case .discarded: return .feedbackDiscarded
        }
    }
}

/// When the strip's × asks "Discard this feedback?" first: something is typed (more than spaces)
/// and the feedback is still being written. Sending, sent, upvoting or upvoted: × closes as before.
enum DiscardRule {
    static func asksFirst(comment: String, isSending: Bool, isFinished: Bool, isUpvoting: Bool = false) -> Bool {
        guard canDiscard(isSending: isSending, isFinished: isFinished, isUpvoting: isUpvoting) else { return false }
        return !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether "Discard" may still drop the feedback: nothing was sent or upvoted (or started to
    /// be) since the question was asked. Otherwise the answer is ignored and the sheet closes as
    /// it would anyway.
    static func canDiscard(isSending: Bool, isFinished: Bool, isUpvoting: Bool) -> Bool {
        !isSending && !isFinished && !isUpvoting
    }
}

/// The words of the lowered sheet (frame 8) and the discard question.
enum ComposerSheetStrings {
    static let barTitle = "Your feedback"
    static let continueTitle = "Continue"
    static let barHint = "Opens the comment sheet again."
    static let movePinHint = "Tap or drag to move the pin"
    static let handleLabel = "Comment sheet"
    static let lower = "Lower"
    static let expand = "Expand"
    static let loweredAnnouncement = "Comment sheet lowered. Tap or drag to move the pin."
    static let discardTitle = "Discard this feedback?"
    static let discard = "Discard"
    static let keepEditing = "Keep editing"

    /// The bar's one line: the first line of what's typed, trimmed (empty when nothing is). The
    /// bar truncates it to one line.
    static func preview(_ comment: String) -> String {
        let firstLine = comment
            .split(whereSeparator: { $0.isNewline })
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        // Capped: the bar shows one line, so a long comment needn't be laid out whole.
        return String((firstLine ?? "").prefix(200))
    }
}
