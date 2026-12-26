import FeedbackNetwork
import Foundation

// Similar feedback in the comment sheet (feature `similar`): as the person types,
// feedback already left on this screen that sounds alike, each with an upvote button. The draft
// text goes to the server only for this (`POST /v1/sdk/similar`); it is never logged or put in an
// event. Failures stay quiet: no list and no error.

/// Asks for similar feedback as the comment changes: from `minWords` words, after a `pause` in
/// typing (debounced), measured on the SDK's clock so tests move it by hand. One request at a time;
/// an answer for a text that is no longer the comment is dropped; a text is never asked twice.
/// Main thread only.
@MainActor
final class SimilarLookup {
    /// Never asked with fewer words than this ("Sounds like…").
    nonisolated static let minWords = 3
    static let pause: TimeInterval = 0.4
    /// How many answers (and shown lists) are remembered, so going back to a text asks nothing.
    static let maxRemembered = 16

    /// The items on show (at most `SimilarItem.maxItems`); empty: no card.
    private(set) var items: [SimilarItem] = []
    /// The list on show changed.
    var onItems: (([SimilarItem]) -> Void)?

    private let client: FeaturesClient
    private let screen: String
    private let clock: PintivClock
    /// The comment, trimmed.
    private var current = ""
    private var waitTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var inFlight: String?
    /// A text whose pause ended while another request was running: asked when that one ends.
    private var queued: String?
    private var answers: [String: [SimilarItem]] = [:]
    private var answerOrder: [String] = []
    /// The lists already counted by `similarShown` (their IDs, in order).
    private var shownLists: [[String]] = []
    /// A list waiting to be counted as shown: the comment sheet has no room for "Sounds like" yet.
    private var pendingShown: [String]?
    /// Whether the comment sheet has room for "Sounds like" (on a short screen it gives way, and a
    /// list isn't counted as shown until it shows).
    var canShow = true {
        didSet { if canShow != oldValue, canShow { countShown() } }
    }
    private var isStopped = false
    /// The dock's comment was sent and is held for Undo: nothing is asked or shown until `resume`.
    private var isPaused = false
    /// The project and host the lookup was made under: its answers and items belong to them.
    private let scope: Scope
    /// Whether the app lets pintiv upload now (`Pintiv.isEnabled`), asked right before each
    /// request: off, the text never leaves the device.
    var uploadsAllowed: () -> Bool = { PintivStore.shared.read(\.isEnabled) }

    private struct Scope: Equatable {
        var projectKey: String?
        var apiHost: PintivAPIHost

        static var current: Scope {
            let store = PintivStore.shared
            return Scope(projectKey: store.read(\.projectKey), apiHost: store.read(\.apiHost))
        }
    }

    init(client: FeaturesClient, screen: String, clock: PintivClock) {
        self.client = client
        self.screen = screen
        self.clock = clock
        scope = .current
    }

    /// False once the project key or host changed since the lookup was made: it stops, forgets
    /// its answers and hides its items (another project's feedback is never shown or upvoted).
    func isStillInScope() -> Bool {
        guard scope != .current else { return true }
        stop()
        answers = [:]
        answerOrder = []
        if !items.isEmpty {
            items = []
            onItems?([])
        }
        return false
    }

    /// A lookup when `similar` is on for this install under the config, and the draft has a
    /// screen ID; nil otherwise (no call, no list).
    static func make(features: FeaturesClient?, setup: FeaturesSetup?, screen: String?, clock: PintivClock,
                     environment: PinsGate.Environment = PinsGate.currentEnvironment) -> SimilarLookup? {
        guard let features, let setup, let screen, !screen.isEmpty,
              FeatureGate.isOn(.similar, setup, environment: environment) else { return nil }
        return SimilarLookup(client: features, screen: screen, clock: clock)
    }

    /// The comment changed: the pending call (if any) is dropped and a new pause starts.
    func textChanged(_ text: String) {
        guard !isStopped, !isPaused, isStillInScope() else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != current else { return }
        current = trimmed
        waitTask?.cancel()
        waitTask = nil
        queued = nil
        guard Self.wordCount(trimmed) >= Self.minWords else {
            show([])
            return
        }
        if let known = answers[trimmed] {
            show(known)
            return
        }
        let clock = clock
        waitTask = Task { [weak self] in
            do {
                try await clock.sleep(seconds: Self.pause)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isStopped, !self.isPaused, self.current == trimmed else { return }
            self.waitTask = nil
            self.ask(trimmed)
        }
    }

    /// The words in `text`: runs of letters or digits split by spaces and punctuation, counted up
    /// to `minWords` (no more is needed). An apostrophe or hyphen between two letters stays inside
    /// the word ("can't", "doesn’t", "e-mail" are one word each).
    nonisolated static func wordCount(_ text: String) -> Int {
        let scalars = Array(text.unicodeScalars)
        let joiners: Set<Unicode.Scalar> = ["'", "\u{2019}", "-"]
        var count = 0
        var inWord = false
        for (index, scalar) in scalars.enumerated() {
            let joins = inWord && joiners.contains(scalar) && index + 1 < scalars.count
                && CharacterSet.alphanumerics.contains(scalars[index + 1])
            let isWordPart = joins || CharacterSet.alphanumerics.contains(scalar)
            if isWordPart, !inWord {
                count += 1
                if count >= minWords { return count }
            }
            inWord = isWordPart
        }
        return count
    }

    /// No more calls, and late answers are dropped (the composer closed).
    func stop() {
        isStopped = true
        waitTask?.cancel()
        waitTask = nil
        requestTask?.cancel()
        requestTask = nil
        queued = nil
    }

    /// The dock's comment was sent (held for Undo): the line hides, the pending pause is dropped and
    /// nothing more is asked. A request already in flight finishes and is remembered, not shown.
    func pause() {
        guard !isStopped, !isPaused else { return }
        isPaused = true
        waitTask?.cancel()
        waitTask = nil
        queued = nil
        show([])
    }

    /// Undo brought the dock's comment back: the lookup goes on with `text` (a remembered answer
    /// shows at once; otherwise the usual pause, then one request).
    func resume(_ text: String) {
        guard !isStopped, isPaused else { return }
        isPaused = false
        current = ""
        textChanged(text)
    }

    private func ask(_ text: String) {
        guard !isPaused else { return }
        if let known = answers[text] {
            show(known)
            return
        }
        guard inFlight == nil else {
            queued = text
            return
        }
        // Turned off (consent withdrawn) while the person typed: nothing is asked.
        guard uploadsAllowed() else { return }
        inFlight = text
        let client = client
        let screen = screen
        requestTask = Task { [weak self] in
            let result = await client.similar(screen: screen, text: text)
            self?.finish(text, result)
        }
    }

    private func finish(_ text: String, _ result: Result<[SimilarItem], APIFailure>) {
        requestTask = nil
        inFlight = nil
        guard !isStopped, isStillInScope() else { return }
        let list: [SimilarItem]
        switch result {
        case .success(let items):
            list = Array(items.prefix(SimilarItem.maxItems))
        case .failure:
            // 403 feature_off, 413, 415, 429, the network, an unreadable answer: no list, no error.
            PintivUILog.debug("similar feedback unavailable")
            list = []
        }
        remember(text, list)
        guard !isPaused else { return }
        if text == current { show(list) }
        if let next = queued {
            queued = nil
            if next == current { ask(next) }
        }
    }

    private func remember(_ text: String, _ list: [SimilarItem]) {
        if answers[text] == nil { answerOrder.append(text) }
        answers[text] = list
        while answerOrder.count > Self.maxRemembered {
            answers[answerOrder.removeFirst()] = nil
        }
    }

    private func show(_ list: [SimilarItem]) {
        guard list != items else { return }
        items = list
        onItems?(list)
        let ids = list.map(\.id)
        pendingShown = ids.isEmpty ? nil : ids
        countShown()
    }

    /// Counts the list waiting (once per list), when the sheet can show it.
    private func countShown() {
        guard canShow, let ids = pendingShown else { return }
        pendingShown = nil
        guard !shownLists.contains(ids) else { return }
        shownLists.append(ids)
        if shownLists.count > Self.maxRemembered { shownLists.removeFirst() }
        SimilarEvents.emit(.shown(count: ids.count))
    }
}

/// Similar feedback's events, counts only.
enum SimilarUIEvent: Equatable {
    /// A list showed: how many items.
    case shown(count: Int)
    /// An item was upvoted instead of sending.
    case upvoted
}

@MainActor
enum SimilarEvents {
    /// Test hook: every event, in order.
    static var eventsForTests: [SimilarUIEvent]?

    static func emit(_ event: SimilarUIEvent) {
        eventsForTests?.append(event)
        let (name, properties) = mapped(event)
        PintivStore.shared.emit(name, properties: properties)
    }

    /// The public event and its properties. Counts are never negative.
    nonisolated static func mapped(_ event: SimilarUIEvent) -> (PintivEvent, PintivEventProperties) {
        switch event {
        case let .shown(count): return (.similarShown, PintivEventProperties(count: max(0, count)))
        case .upvoted: return (.similarUpvoted, .none)
        }
    }
}
