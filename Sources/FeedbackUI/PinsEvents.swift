import FeedbackNetwork
import Foundation

// Pins' events, counts only: each maps to a public `PintivEvent` and its properties, sent
// to the host's `onEvent` and `onEventWithProperties` handlers.

enum PinsUIEvent: Equatable {
    /// Pins showed: how many, and how each was placed.
    case shown(count: Int, anchored: Int, byScroll: Int, byScreen: Int, offscreen: Int)
    case opened
    case stepped
    case upvoted
    case unupvoted
    case replySent
    case scopeChanged(PinsScope)
    case filtersApplied(count: Int)
    case screenshotRemoved
    /// A reaction other than thumbs up (which is `upvoted`/`unupvoted`) was given or taken back.
    /// For the tests' log only: the thread's model sends `reactionAdded`/`reactionRemoved` itself
    /// (`CommentEvents.reaction`, in pin mode), so nothing is mapped here.
    case reacted(PinReactionKey, on: Bool)
}

@MainActor
enum PinsEvents {
    static func emit(_ event: PinsUIEvent) {
        guard let (name, properties) = mapped(event) else { return }
        PintivStore.shared.emit(name, properties: properties)
    }

    /// The public event and its properties (nil: none on the wire yet). Counts are never negative.
    nonisolated static func mapped(_ event: PinsUIEvent) -> (PintivEvent, PintivEventProperties)? {
        switch event {
        case let .shown(count, anchored, byScroll, byScreen, offscreen):
            return (.pinsShown, PintivEventProperties(count: max(0, count), anchored: max(0, anchored),
                                                      byScroll: max(0, byScroll), byScreen: max(0, byScreen),
                                                      offscreen: max(0, offscreen)))
        case .opened: return (.pinOpened, .none)
        case .stepped: return (.pinsStepped, .none)
        case .upvoted: return (.pinUpvoted, .none)
        case .unupvoted: return (.pinUnupvoted, .none)
        case .replySent: return (.pinReplySent, .none)
        case let .scopeChanged(scope): return (.pinsScopeChanged, PintivEventProperties(scope: scope.rawValue))
        case let .filtersApplied(count): return (.pinsFiltersApplied, PintivEventProperties(count: max(0, count)))
        case .screenshotRemoved: return (.screenshotRemoved, .none)
        case .reacted: return nil
        }
    }

    /// `shown`'s counts for a set of placements.
    nonisolated static func shown(_ placements: [PinPlacement]) -> PinsUIEvent {
        var anchored = 0, byScroll = 0, byScreen = 0, offscreen = 0
        for placement in placements {
            switch placement.kind {
            case .anchored: anchored += 1
            case .byScroll: byScroll += 1
            case .byScreen: byScreen += 1
            case .offscreenAbove, .offscreenBelow: offscreen += 1
            }
        }
        return .shown(count: placements.count, anchored: anchored, byScroll: byScroll, byScreen: byScreen,
                      offscreen: offscreen)
    }
}
