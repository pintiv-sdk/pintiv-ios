import FeedbackNetwork
import Foundation

// Pins' events, counts only: each maps to a public `PintivEvent` and its properties, sent
// to the host's `onEventWithProperties` handler (and the deprecated `onEvent` one).

enum PinsUIEvent: Equatable {
    /// Pins showed: how many, and how each was placed.
    case shown(count: Int, anchored: Int, byScroll: Int, byScreen: Int, offscreen: Int)
    case opened
    case stepped
    /// An edge marker ("↑ n above", "↓ n below") was tapped: it goes to the next pin that way.
    case markerTapped
    /// The upvote given or taken back: from the thread's upvote box (the only way to it).
    case upvoted(from: PinThreadModel.UpvoteSource)
    case unupvoted(from: PinThreadModel.UpvoteSource)
    case replySent
    case scopeChanged(PinsScope)
    /// The filter button opened the filters sheet.
    case filtersOpened
    /// "Show N pins": the badge's count, and which filters differ from their defaults (names only).
    case filtersApplied(count: Int, filters: [PinFilterField])
    case screenshotRemoved
    /// A reaction, 👍 included (an ordinary one), was given or taken back.
    /// For the tests' log only: the thread's model sends `reactionAdded`/`reactionRemoved` itself
    /// (`CommentEvents.reaction`, in pin mode), so nothing is mapped here.
    case reacted(PinReactionKey, on: Bool)
    /// App Review: a review pin's thread opened.
    case reviewPinOpened
    /// App Review: the tip "Your team asked you to open …" showed.
    case reviewAskShown
    /// App Review: the tip's "Got it".
    case reviewAskDismissed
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
        case .markerTapped: return (.edgeMarkerClicked, .none)
        case let .upvoted(from): return (.pinUpvoted, PintivEventProperties(from: from.rawValue))
        case let .unupvoted(from): return (.pinUnupvoted, PintivEventProperties(from: from.rawValue))
        case .replySent: return (.pinReplySent, .none)
        case let .scopeChanged(scope): return (.pinsScopeChanged, PintivEventProperties(scope: scope.rawValue))
        case .filtersOpened: return (.pinsFiltersOpened, .none)
        case let .filtersApplied(count, filters):
            return (.pinsFiltersApplied, PintivEventProperties(count: max(0, count), filters: filters.map(\.rawValue)))
        case .screenshotRemoved: return (.screenshotRemoved, .none)
        case .reacted: return nil
        case .reviewPinOpened: return (.buildReviewTeamPinOpened, .none)
        case .reviewAskShown: return (.buildReviewAskShown, .none)
        case .reviewAskDismissed: return (.buildReviewAskDismissed, .none)
        }
    }

    /// `shown`'s counts for a set of placements.
    nonisolated static func shown(_ all: [PinPlacement]) -> PinsUIEvent {
        // A pin whose anchor isn't on the sheet on show isn't shown.
        let placements = all.filter { $0.kind != .notHere }
        var anchored = 0, byScroll = 0, byScreen = 0, offscreen = 0
        for placement in placements {
            switch placement.kind {
            case .anchored: anchored += 1
            case .byScroll: byScroll += 1
            case .byScreen: byScreen += 1
            case .offscreenAbove, .offscreenBelow: offscreen += 1
            case .notHere: break
            }
        }
        return .shown(count: placements.count, anchored: anchored, byScroll: byScroll, byScreen: byScreen,
                      offscreen: offscreen)
    }
}
