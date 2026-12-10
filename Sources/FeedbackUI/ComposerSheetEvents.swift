import Foundation

// The discard question, counts only: each maps to a public `PintivEvent`, with no properties.

enum ComposerSheetEvent: Equatable, CaseIterable {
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
        case .discardAsked: return .feedbackDiscardAsked
        case .discarded: return .feedbackDiscarded
        }
    }
}

/// When the strip's × asks "Discard this feedback?" first: something is typed (more than spaces).
enum DiscardRule {
    static func asksFirst(comment: String) -> Bool {
        !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The words of the discard question.
enum ComposerSheetStrings {
    static let discardTitle = "Discard this feedback?"
    static let discard = "Discard"
    static let keepEditing = "Keep editing"
}
