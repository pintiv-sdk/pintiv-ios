import FeedbackNetwork
import SwiftUI
import UIKit

// App Review on the phone (the code name stays `buildReview`). In a tester build
// with App Review on (never an App Store install), pin mode also shows the team's review pins set
// to Team and testers on this screen of this build: a filled pin with its author's
// initials, beside the numbered pins. Tapping one opens its thread: the author's initials,
// name and the Team label, the replies (testers' and the team's, each of the team's with its
// member's initials, name and the Team label), each message's reactions (any emoji) with the
// add-reaction button, whose bar is pin mode's quick reactions and + (the full emoji picker), and
// the Reply field. When the team asked this build's
// testers to open a screen, pin mode shows a tip saying which, until "Got it" hides it for
// this build. Everything lives in pin mode's own layer (pintiv's overlay window, never captured);
// nothing runs until feedback opens, and nothing of it is logged but counts.

// MARK: The gate and the client

/// What pin mode needs for App Review: the setup read from the cached config when feedback opened
/// (nil: off) and the routes.
struct ReviewPinsContext {
    var setup: ReviewPinsSetup
    /// The screen's key, as App Review's captures send it (nil: no review pins and no fetch).
    var screenKey: String?
}

/// App Review's calls in pin mode. The SDK's network; fakes in tests.
protocol ReviewPinsClient: AnyObject, Sendable {
    /// From the cached config (memory only): nil when App Review is off for this build.
    func reviewPinsSetup() -> ReviewPinsSetup?
    /// `GET /v1/sdk/review-build/pins`.
    func reviewPins(screen: String, app: AppBuild) async -> Result<[ReviewPin], APIFailure>
    /// `POST /v1/sdk/feedback/{id}/replies` on a review pin.
    func replyToReviewPin(pinId: String, text: String, app: AppBuild) async -> Result<PinReply, APIFailure>
    /// As above, with the reply's `Idempotency-Key` (the same on every retry of the same text).
    func replyToReviewPin(pinId: String, text: String, app: AppBuild,
                          idempotencyKey: String?) async -> Result<PinReply, APIFailure>
    /// `PUT` (on) or `DELETE` (off) a reaction on a review pin (`replyId` nil) or on one of its
    /// replies: the message's reactions after the change.
    func setReviewPinReaction(pinId: String, replyId: String?, reaction: PinReactionKey, on: Bool,
                              app: AppBuild) async -> Result<ReplyReactionState, APIFailure>
}

extension ReviewPinsClient {
    /// Fakes that don't look at the key: the reply as before.
    func replyToReviewPin(pinId: String, text: String, app: AppBuild,
                          idempotencyKey: String?) async -> Result<PinReply, APIFailure> {
        await replyToReviewPin(pinId: pinId, text: text, app: app)
    }
}

extension PintivNetwork: ReviewPinsClient {}

/// Whether pin mode shows App Review, from what the SDK knows. Pure; unit-tested.
enum ReviewPinsGate {
    /// The context, or nil: App Review is on for this build (`setup`), the build isn't an App
    /// Store install (checked again here, whatever the setup says), and feedback was asked to open
    /// in this launch (nothing runs before).
    static func context(setup: ReviewPinsSetup?, buildKind: BuildKind, hasOpened: Bool,
                        screen: String?) -> ReviewPinsContext? {
        guard let setup, hasOpened, buildKind != .store, setup.buildKind != .store else { return nil }
        return ReviewPinsContext(setup: setup, screenKey: BuildReviewKey.clean(screen))
    }
}

/// The tip's screen: the first screen the team asked for that isn't the one on show (asking to
/// open the screen already open says nothing). Nil: no tip. Pure.
enum ReviewAskLogic {
    static func screen(openRequests: [String], current: String?) -> String? {
        let current = BuildReviewKey.clean(current)
        return openRequests.first { BuildReviewKey.isValid($0) && $0 != current }
    }
}

/// The builds whose tip was dismissed ("Got it"), kept on the device in the app's defaults (the
/// build's version and build number only, never a person or a screen), at most `maxBuilds`, the
/// oldest dropped first. Read and written off the main thread, in order; `Pintiv.reset()` clears
/// it.
@MainActor
final class ReviewAskStore {
    static let shared = ReviewAskStore()

    nonisolated static let key = "dev.pintiv.reviewAsk.dismissed"
    nonisolated static let maxBuilds = 20
    private nonisolated static let queue = DispatchQueue(label: "pintiv.reviewAsk.store", qos: .utility)
    /// The suite's name; nil: the app's standard defaults (tests use their own suite).
    var suiteName: String?
    /// What was read (nil until the first read finished).
    private(set) var dismissed: [String]?
    /// Bumped by `clear()`: a read that started before it is dropped.
    private var generation = 0

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private nonisolated static func defaults(_ suiteName: String?) -> UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// The list as stored: strings only, at most `maxBuilds`, each at most 200 characters.
    nonisolated static func decode(_ value: Any?) -> [String] {
        guard let list = value as? [Any] else { return [] }
        return Array(list.compactMap { ($0 as? String).flatMap { $0.count <= 200 ? $0 : nil } }.suffix(maxBuilds))
    }

    /// Whether `buildKey`'s tip was dismissed; `completion` on the main thread (at once when read
    /// already).
    func isDismissed(_ buildKey: String, completion: @escaping @MainActor (Bool) -> Void) {
        if let dismissed {
            completion(dismissed.contains(buildKey))
            return
        }
        let suiteName = suiteName
        let started = generation
        Self.queue.async {
            let list = Self.decode(Self.defaults(suiteName).array(forKey: Self.key))
            DispatchQueue.main.async {
                PintivFailSafe.onMain(.pins) {
                    let store = self
                    if store.generation == started, store.dismissed == nil { store.dismissed = list }
                    completion((store.dismissed ?? list).contains(buildKey))
                }
            }
        }
    }

    /// "Got it": kept for `buildKey`.
    func dismiss(_ buildKey: String) {
        var list = (dismissed ?? []).filter { $0 != buildKey }
        list.append(buildKey)
        list = Array(list.suffix(Self.maxBuilds))
        let read = dismissed != nil
        dismissed = list
        let suiteName = suiteName
        Self.queue.async {
            let defaults = Self.defaults(suiteName)
            // Not read yet in this launch: merged with what's stored, so nothing kept is lost.
            var stored = read ? list : Self.decode(defaults.array(forKey: Self.key)).filter { $0 != buildKey } + [buildKey]
            stored = Array(stored.suffix(Self.maxBuilds))
            defaults.set(stored, forKey: Self.key)
        }
    }

    /// `Pintiv.reset()`: forgotten.
    func clear() {
        generation &+= 1
        dismissed = []
        let suiteName = suiteName
        Self.queue.async { Self.defaults(suiteName).removeObject(forKey: Self.key) }
    }

    /// For tests: waits for the store's queue (its writes) to finish.
    nonisolated static func drainForTests() {
        queue.sync {}
    }

    func resetForTests(suiteName: String?) {
        self.suiteName = suiteName
        dismissed = nil
        generation &+= 1
    }
}

// MARK: Strings

/// App Review's words in pin mode. English only for now.
enum ReviewPinsStrings {
    static let teamLabel = PinsStrings.teamBadge
    static let gotIt = "Got it"
    static let gotItHint = "Hides this tip for this build."
    static let askBody = "No tester has opened it in this build yet. Open it when you can, so your team can review it."
    static let reviewPinHint = "Opens its thread."
    static let threadLabel = "Review pin thread"

    /// "Your team asked you to open Settings".
    static func askTitle(_ screen: String) -> String {
        "Your team asked you to open \(screen)"
    }

    /// VoiceOver's label for a review pin: "Review pin by Alex K., Team: Does the total…".
    static func reviewPinLabel(_ pin: ReviewPin) -> String {
        let preview = DeviceInfo.prefix(pin.comment, scalars: 120)
        return "Review pin by \(pin.byline.name), \(teamLabel): \(preview)"
    }
}

// MARK: The pin

/// A review pin: a 30 pt circle filled with the accent, a 2 pt ring and its author's initials
/// (11 pt semibold) in the edge color (white, or the dark ink on a light accent), with the design's soft shadow. Its touch target is 44 pt.
final class TeamPinView: UIControl {
    static let diameter: CGFloat = 30
    static let touchSide: CGFloat = 44

    let pinId: String
    private let circle = UIView()
    private let label = UILabel()

    /// The ring's and the initials' color: white, or the dark ink on a light accent (`PinEdge`).
    private let edgeColor: UIColor

    init(pin: ReviewPin, theme: PintivTheme) {
        pinId = pin.id
        edgeColor = PinEdge.color(on: theme.primary)
        super.init(frame: CGRect(x: 0, y: 0, width: Self.touchSide, height: Self.touchSide))
        circle.isUserInteractionEnabled = false
        circle.backgroundColor = theme.primary
        circle.layer.cornerRadius = Self.diameter / 2
        circle.layer.borderWidth = 2
        applyRingColor()
        // The design's shadow: #050838 at 16 %, 8 pt down, a 24 pt blur.
        circle.layer.shadowColor = UIColor(red: 0x05 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        circle.layer.shadowOpacity = 0.16
        circle.layer.shadowRadius = 12
        circle.layer.shadowOffset = CGSize(width: 0, height: 8)
        addSubview(circle)
        label.text = pin.byline.shortInitials
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.textColor = edgeColor
        circle.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = ReviewPinsStrings.reviewPinLabel(pin)
        accessibilityHint = ReviewPinsStrings.reviewPinHint
        accessibilityIdentifier = "pintiv.reviewPin"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func applyRingColor() {
        circle.layer.borderColor = edgeColor.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { applyRingColor() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.diameter
        circle.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        circle.layer.shadowPath = UIBezierPath(ovalIn: circle.bounds).cgPath
        label.frame = circle.bounds.insetBy(dx: 3, dy: 3)
    }

    /// The visible circle, in the superview's coordinates.
    var circleFrame: CGRect {
        CGRect(x: center.x - Self.diameter / 2, y: center.y - Self.diameter / 2, width: Self.diameter, height: Self.diameter)
    }
}

// MARK: The thread

@MainActor
final class ReviewPinThreadModel {
    enum ReplyState: Equatable {
        case idle
        case sending
        case failed
    }

    /// A reaction's request: the message's reply ID (nil: the pin), the reaction and on or off.
    typealias React = @Sendable (_ replyId: String?, _ key: PinReactionKey, _ on: Bool) async
        -> Result<ReplyReactionState, APIFailure>

    /// A reaction on one of the thread's messages, for its request in flight: the message's key
    /// (`stateKey`) and the reaction. The ordinary threads' own type, so the SDK carries one set of
    /// its collections' code.
    typealias ReactionToggle = PinThreadModel.ReplyReactionKey

    /// A message's key in the model's collections: the reply's ID, or "" for the pin itself.
    nonisolated static func stateKey(_ target: ReactionTarget) -> String {
        if case .reply(let id) = target { return id }
        return ""
    }

    let pin: ReviewPin
    private(set) var replies: [PinReply] { didSet { onChange?() } }
    /// Each message's reactions, any emoji (counts never negative): the pin's under "", a reply's
    /// under its ID (`stateKey`). Only the thread's own messages (at most 21).
    private var reactionStates: [String: ReactionTally] = [:] { didSet { onChange?() } }
    /// The reactions whose request is in flight (one at a time each).
    private(set) var togglingReactions: Set<ReactionToggle> = []
    /// The message whose quick reactions' bar (the smiley's) is open (one at a time; nil: none).
    var pickerFor: ReactionTarget? { didSet { if pickerFor != oldValue { onChange?() } } }
    private(set) var replyState: ReplyState = .idle { didSet { onChange?() } }
    /// "Reply": at most `PinThread.maxReplyLength` Unicode scalars (cut at a character boundary).
    var replyText = "" {
        didSet {
            if replyText.unicodeScalars.count > PinThread.maxReplyLength {
                replyText = PinThreadModel.capped(replyText)
            }
            if replyText != oldValue, !isRestoring, !isCancelled, !isClosed {
                let text = replyText
                ThreadUnsent.shared.update(unsentKey) { $0.replyText = text }
            }
            onChange?()
        }
    }

    /// The pin's key in `ThreadUnsent`: the typed reply is kept there, and shows again when the
    /// thread reopens (`restoreUnsent`).
    var unsentKey: String { ThreadUnsent.reviewPinKey(pin.id) }
    private var isRestoring = false

    /// The thread shows: the reply kept for this pin comes back (with its last failure's line).
    @_optimize(size)
    func restoreUnsent() {
        guard let entry = ThreadUnsent.shared.entry(unsentKey) else { return }
        isRestoring = true
        defer { isRestoring = false }
        if replyText.isEmpty { replyText = entry.replyText }
        if entry.replyFailed, replyState == .idle { replyState = .failed }
        if entry.replySending, replyState == .idle {
            // Sent from an earlier card and still on its way: shown sending, never as unsent.
            replyState = .sending
            let sentText = entry.replyKeyText
            ThreadUnsent.shared.watchReply(unsentKey, owner: self) { [weak self] reply in
                guard let self, !self.isClosed, self.replyState == .sending, self.replyTask == nil else { return }
                guard let reply else { return self.replyState = .failed }
                self.append(reply)
                if PinThreadModel.capped(self.replyText.trimmingCharacters(in: .whitespacesAndNewlines)) == sentText {
                    self.replyText = ""
                }
                self.replyState = .idle
            }
        }
    }

    /// Adds `reply` to the thread once (a retry the server answered with the reply it made already
    /// is the same reply); only the thread's own messages keep reactions.
    @_optimize(size)
    private func append(_ reply: PinReply) {
        var reply = reply
        reply.images = []
        guard !replies.contains(where: { $0.id == reply.id }) else { return }
        var list = replies
        list.append(reply)
        if list.count > ReviewPin.maxReplies { list.removeFirst(list.count - ReviewPin.maxReplies) }
        let gone = reactionStates.keys.filter { key in !key.isEmpty && !list.contains { $0.id == key } }
        for key in gone { reactionStates[key] = nil }
        replies = list
    }

    /// The reply route: the text and its `Idempotency-Key`.
    typealias Send = @Sendable (_ text: String, _ idempotencyKey: String?) async -> Result<PinReply, APIFailure>

    /// The reply route (nil: none, the field can't send).
    private let send: Send?
    /// The reaction routes (nil: no reactions, the add-reaction button doesn't show).
    private let react: React?
    private var replyTask: Task<Void, Never>?
    private var reactionTasks: [ReactionToggle: Task<Void, Never>] = [:]
    private var isClosed = false
    private var isCancelled = false
    /// A reply went in (its pin's copy in pin mode takes it).
    var onReplied: ((PinReply) -> Void)?
    /// The server took a reaction: the message (`.feedback`: the pin) and its reactions now, the
    /// five and every other emoji it has (its pin's copy in pin mode takes them all), and the
    /// reaction and whether it was added.
    var onReacted: ((ReactionTarget, [PinReaction], PinReactionKey, Bool) -> Void)?
    /// The server refused a reaction: the message's reactions, rolled back (its pin's copy takes
    /// them too: another reaction's answer may have handed it this one's optimistic state). No
    /// event.
    var onRolledBack: ((ReactionTarget, [PinReaction]) -> Void)?
    /// Something the card shows changed.
    var onChange: (() -> Void)?
    /// The clock for "just now" (tests set it).
    var now: () -> Date = Date.init

    convenience init(pin: ReviewPin, send: (@Sendable (String) async -> Result<PinReply, APIFailure>)?, react: React? = nil) {
        let keyed: Send? = send.map { send in { @Sendable text, _ in await send(text) } }
        self.init(pin: pin, keyedSend: keyed, react: react)
    }

    init(pin: ReviewPin, keyedSend send: Send?, react: React? = nil) {
        self.pin = pin
        let kept = Array(pin.replies.suffix(ReviewPin.maxReplies))
        replies = kept
        self.send = send
        self.react = react
        var states: [String: ReactionTally] = [:]
        for (id, reactions) in [("", pin.reactions)] + kept.map({ ($0.id, $0.reactions) }) {
            let tally = Self.tally(reactions)
            if !tally.isEmpty { states[id] = tally }
        }
        reactionStates = states
    }

    /// Reactions by emoji, any emoji, counts never negative; those nobody gave are left out.
    private static func tally(_ reactions: [PinReaction]) -> ReactionTally {
        ReactionTally(reactions.filter { $0.count > 0 || $0.reacted })
    }

    /// The thread takes reactions (the add-reaction button shows).
    var canReact: Bool { react != nil }

    /// A message's reactions: the five in the spec's order, zero counts included, then every other
    /// emoji it has, in the order first seen (👍 is an ordinary reaction on a review pin: no
    /// upvote).
    func reactions(_ target: ReactionTarget) -> [PinReaction] {
        (reactionStates[Self.stateKey(target)] ?? ReactionTally()).list
    }

    /// The smiley's bar: pin mode's quick six (👍 ❤️ 😂 🎉 🔥 👏) with the message's state.
    func quickReactions(_ target: ReactionTarget) -> [PinReaction] {
        let states = reactionStates[Self.stateKey(target)]
        return QuickReactions.keys.map { states?[$0] ?? PinReaction(key: $0) }
    }

    /// The emoji the caller gave on the message (the full picker tints them).
    func reacted(_ target: ReactionTarget) -> Set<PinReactionKey> {
        Set(reactions(target).filter(\.reacted).map(\.key))
    }

    /// What `target` is for the reaction events: the pin itself, or a reply by who wrote it.
    func eventTarget(_ target: ReactionTarget) -> ReactionEventTarget {
        switch target {
        case .feedback: return .feedback
        case .reply(let id): return ReactionEventTarget(replyBy: replies.first { $0.id == id }?.author ?? .tester)
        }
    }

    /// The bar's + opened the full picker for `target`: `emojiPickerOpened`, as in pin mode. The
    /// bar closes.
    func fullPickerOpened(for target: ReactionTarget) {
        if pickerFor == target { pickerFor = nil }
        guard canReact, !isClosed else { return }
        CommentEvents.emojiPickerOpened(target: eventTarget(target))
    }

    /// The chips under a message: the reactions given, as in pin mode's other threads.
    func shownReactions(_ target: ReactionTarget) -> [PinReaction] {
        ThreadReactions.chips(reactions(target))
    }

    /// The smiley: opens the message's picker, or closes it when it's the one open.
    func togglePicker(_ target: ReactionTarget) {
        guard canReact, !isClosed else { return }
        pickerFor = pickerFor == target ? nil : target
    }

    /// A chip, the bar or the full picker (`from`: where in it, for `reactionAdded`): flips at
    /// once and goes back if the server says no; one request at a time per message and reaction.
    /// Any emoji; a 21st different one on a message is refused here, as the server would. The bar
    /// closes.
    func toggleReaction(_ target: ReactionTarget, key: PinReactionKey, from: ReactionFrom? = nil) {
        if pickerFor == target { pickerFor = nil }
        let id = Self.stateKey(target)
        let toggle = ReactionToggle(replyId: id, key: key)
        guard !isClosed, !togglingReactions.contains(toggle), let react else { return }
        let replyId: String?
        let eventTarget: ReactionEventTarget
        switch target {
        case .feedback:
            replyId = nil
            eventTarget = .feedback
        case .reply(let id):
            guard let reply = replies.first(where: { $0.id == id }) else { return }
            replyId = id
            // The event's `target`, taken now.
            eventTarget = ReactionEventTarget(replyBy: reply.author)
        }
        let before = reactionStates[id]?[key] ?? PinReaction(key: key)
        let on = !before.reacted
        if on, before.count == 0,
           (reactionStates[id]?.givenCount() ?? 0) >= PinThreadModel.maxDifferentEmoji { return }
        togglingReactions.insert(toggle)
        reactionStates[id, default: ReactionTally()][key] = PinReaction(key: key, count: max(0, before.count + (on ? 1 : -1)),
                                                                reacted: on)
        // Holds the model until the request ends (bounded by its timeout), so an answer that
        // comes after the popover closed still reaches the pin's copy.
        reactionTasks[toggle] = Task {
            let result = await react(replyId, key, on)
            guard !Task.isCancelled else { return }
            self.applyReaction(result, target: target, toggle: toggle, on: on, before: before, eventTarget: eventTarget,
                               from: from)
        }
    }

    private func applyReaction(_ result: Result<ReplyReactionState, APIFailure>, target: ReactionTarget,
                               toggle: ReactionToggle, on: Bool,
                               before: PinReaction, eventTarget: ReactionEventTarget, from: ReactionFrom?) {
        guard !isCancelled else { return }
        reactionTasks[toggle] = nil
        togglingReactions.remove(toggle)
        let id = toggle.replyId
        // A reply that left the thread meanwhile (the newest 20 are kept) keeps nothing here.
        let inThread: Bool
        if case .reply(let id) = target { inThread = replies.contains { $0.id == id } } else { inThread = true }
        // A reply's route takes the emoji and answers with every emoji the reply has; the pin's
        // route takes the old key for the five, and then answers with the five only (the other
        // emoji stay as they were).
        let complete = !id.isEmpty || !toggle.key.isLegacy
        switch result {
        case .success(let state) where !inThread:
            onReacted?(target, ReactionTally(state.reactions).list, toggle.key, on)
            CommentEvents.reaction(toggle.key, on: on, target: eventTarget, from: from)
        case .failure where !inThread:
            PinsViewLog.debug("review pin reaction failed")
        case .success(let state):
            // The message's reactions now; those still in flight keep their optimistic state.
            var states = complete ? Self.tally(state.reactions) : (reactionStates[id] ?? ReactionTally())
            if !complete {
                for reaction in state.reactions {
                    states[reaction.key] = PinReaction(key: reaction.key, count: max(0, reaction.count),
                                                       reacted: reaction.reacted)
                }
            }
            for flying in togglingReactions where flying.replyId == id {
                states[flying.key] = reactionStates[id]?[flying.key]
            }
            reactionStates[id] = states.isEmpty ? nil : states
            onReacted?(target, reactions(target), toggle.key, on)
            CommentEvents.reaction(toggle.key, on: on, target: eventTarget, from: from)
        case .failure:
            // Back as it was; an emoji nobody had given leaves the message's list again.
            reactionStates[id, default: ReactionTally()][toggle.key] = before.count > 0 || before.reacted ? before : nil
            if reactionStates[id]?.isEmpty == true { reactionStates[id] = nil }
            onRolledBack?(target, reactions(target))
            PinsViewLog.debug("review pin reaction failed")
        }
    }

    var canSendReply: Bool {
        send != nil && replyState != .sending && !isClosed
            && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "just now", "5 minutes ago" (nil without a date).
    func age(_ date: Date?) -> String? {
        date.map { MyFeedbackDates.age($0, now: now()) }
    }

    /// Sends the reply (also the retry after a failure). Off the main thread; the result comes back
    /// to it.
    @_optimize(size)
    func sendReply() {
        guard canSendReply, let send else { return }
        let text = PinThreadModel.capped(replyText.trimmingCharacters(in: .whitespacesAndNewlines))
        // The key made at the first Send of this text: a retry of it sends the same key.
        let key = ThreadUnsent.shared.replyKey(unsentKey, text: text, images: [])
        replyState = .sending
        let store = ThreadUnsent.shared
        store.update(unsentKey) {
            $0.inFlight += 1
            $0.replyFailed = false
            $0.replySending = true
        }
        let started = store.generation
        let hold = BackgroundHold(PinThreadModel.backgroundTasks, name: "pintiv.reply")
        // Holds the model until the answer, also after the thread or pin mode closed: the text stays
        // until the server has it, and a failure then is said in the notice.
        replyTask = Task {
            let result = await send(text, key)
            self.applyReply(result, started: started, key: key, text: text)
            hold.end()
        }
    }

    @_optimize(size)
    private func applyReply(_ result: Result<PinReply, APIFailure>, started: Int, key: String, text: String) {
        let failure = result.failureValue
        let store = ThreadUnsent.shared
        if started == store.generation {
            store.update(unsentKey) {
                $0.inFlight = max(0, $0.inFlight - 1)
                $0.replySending = false
                // Words typed since in a reopened card, under another key, are theirs: kept.
                guard $0.replyKey == key else { return }
                if failure == nil {
                    if PinThreadModel.capped($0.replyText.trimmingCharacters(in: .whitespacesAndNewlines)) == text {
                        $0.replyText = ""
                    }
                    $0.replyKey = nil
                    $0.replyKeyText = ""
                    $0.replyFailed = false
                } else if ThreadUnsent.isTold(failure ?? .cancelled) {
                    $0.replyFailed = true
                }
            }
            if let failure, ThreadUnsent.isTold(failure), isClosed {
                store.replyFailedUnseen(unsentKey, own: false)
                store.notice(.reply)
            }
            if failure.map(ThreadUnsent.isTold) ?? true { store.replyEnded(unsentKey, from: self, reply: result.successValue) }
        }
        guard !isCancelled else { return }
        replyTask = nil
        switch result {
        case .success(var reply):
            // A team pin's reply takes no images.
            reply.images = []
            // Pin mode's copy takes it even when the popover closed meanwhile, so it shows on the
            // next open (and isn't sent twice).
            onReplied?(reply)
            guard !isClosed else { return }
            append(reply)
            replyText = ""
            replyState = .idle
        case .failure:
            replyState = .failed
            PinsViewLog.debug("review pin reply failed")
        }
    }

    /// The popover closed: nothing new starts, but a reply already sent finishes and still
    /// reports (`onReplied`), as pin mode's other threads do.
    func close() {
        isClosed = true
        onChange = nil
    }

    /// Pin mode ended: a reaction in flight is dropped and nothing reports. A reply already sent
    /// finishes: its text stays until the server has it, and a failure is said in the notice.
    func cancel() {
        close()
        isCancelled = true
        reactionTasks.values.forEach { $0.cancel() }
        reactionTasks = [:]
    }
}

/// Fonts for the review thread and the tip: the design's size and weight, scaled with Dynamic Type
/// up to twice the size (as pin mode's cap at the third accessibility size).
enum ReviewPinsFont {
    static func make(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight),
                                                      maximumPointSize: size * 2)
    }
}

/// The Team label's colors on a review pin's comment and the team's replies: in light mode
/// the accent on `primaryContainer` (#2504FD on #EEEBFF by default, as before); in dark mode
/// the design's dark chip, #BDB4FF on #2A2456 (7.5:1), as "Whole screen"'s chip, in place of the
/// light-mode blue on the dark container (1.6:1).
enum ReviewTeamLabelColors {
    static let darkText = PintivTheme.rgb(0xBDB4FF)
    static let darkFill = PintivTheme.rgb(0x2A2456)

    static func text(_ theme: PintivTheme) -> UIColor { inDark(darkText, else: theme.pinNumberOnWhite) }
    static func fill(_ theme: PintivTheme) -> UIColor { inDark(darkFill, else: theme.primaryContainer) }

    private static func inDark(_ dark: UIColor, else light: UIColor) -> UIColor {
        UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light.resolvedColor(with: traits) }
    }
}

/// The comment or a reply: the 24 pt initials avatar, the name (13 pt semibold), the Team label for
/// the team, the age (12 pt, muted), then the text (15 pt).
final class ReviewPinEntryView: UIView {
    /// The avatar's side: 24 pt, scaled with the text as the name is.
    static var avatarSide: CGFloat { UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 24) }
    private let avatar = UIView()
    private let initialsLabel = UILabel()
    private let nameLabel = UILabel()
    private let teamLabel = PaddedLabel()
    private let ageLabel = UILabel()
    private let textLabel = UILabel()

    init(initials: String, name: String, isTeam: Bool, age: String?, text: String, avatarFontSize: CGFloat,
         theme: PintivTheme) {
        super.init(frame: .zero)
        // The accent, or the neutral surface color where it can't be told from the card (`AvatarCircle`).
        avatar.backgroundColor = AvatarCircle.fill(theme.primary, on: theme.surface, theme: theme)
        avatar.isAccessibilityElement = false
        avatar.accessibilityIdentifier = "pintiv.reviewThread.avatar"
        addSubview(avatar)
        initialsLabel.text = initials
        initialsLabel.font = .systemFont(ofSize: avatarFontSize, weight: .semibold)
        initialsLabel.textColor = theme.onPrimary
        initialsLabel.textAlignment = .center
        initialsLabel.adjustsFontSizeToFitWidth = true
        initialsLabel.minimumScaleFactor = 0.5
        initialsLabel.isAccessibilityElement = false
        avatar.addSubview(initialsLabel)
        nameLabel.text = name
        nameLabel.font = ReviewPinsFont.make(13, .semibold, .footnote)
        nameLabel.textColor = theme.onSurface
        addSubview(nameLabel)
        if isTeam {
            teamLabel.text = ReviewPinsStrings.teamLabel
            teamLabel.font = ReviewPinsFont.make(12, .medium, .caption1)
            teamLabel.textColor = ReviewTeamLabelColors.text(theme)
            teamLabel.backgroundColor = ReviewTeamLabelColors.fill(theme)
            teamLabel.layer.cornerRadius = 10
            teamLabel.layer.cornerCurve = .continuous
            teamLabel.clipsToBounds = true
            teamLabel.accessibilityIdentifier = "pintiv.reviewThread.teamLabel"
            addSubview(teamLabel)
        }
        if let age {
            ageLabel.text = age
            ageLabel.font = ReviewPinsFont.make(12, .regular, .caption1)
            ageLabel.textColor = theme.onSurfaceVariant
            addSubview(ageLabel)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        textLabel.attributedText = NSAttributedString(string: text, attributes: [
            .font: ReviewPinsFont.make(15, .regular, .subheadline), .foregroundColor: theme.onSurface,
            .paragraphStyle: paragraph,
        ])
        textLabel.numberOfLines = 0
        addSubview(textLabel)
        // VoiceOver reads it as one: "Alex K., Team, just now, Does the total…".
        isAccessibilityElement = true
        accessibilityLabel = [name, isTeam ? ReviewPinsStrings.teamLabel : nil, age, text].compactMap { $0 }
            .joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The text's top, from the entry's (the add-reaction button sits there, at the line's end).
    var textTop: CGFloat { rowHeight + 6 }

    /// The header row's height: the avatar's, or the name's when the text is larger.
    private var rowHeight: CGFloat {
        max(Self.avatarSide, ceil(nameLabel.font.lineHeight), teamLabel.superview == nil ? 0 : ceil(teamLabel.intrinsicContentSize.height))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = textLabel.sizeThatFits(CGSize(width: size.width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: size.width, height: rowHeight + 6 + ceil(text))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let row = rowHeight
        let side = Self.avatarSide
        avatar.frame = CGRect(x: 0, y: (row - side) / 2, width: side, height: side)
        avatar.layer.cornerRadius = side / 2
        initialsLabel.frame = avatar.bounds.insetBy(dx: 2, dy: 2)
        var x = avatar.frame.maxX + 8
        // The name takes what's left after the label and the age, never less than a third.
        let team = teamLabel.superview == nil ? .zero : teamLabel.intrinsicContentSize
        let age = ageLabel.superview == nil ? .zero : ageLabel.intrinsicContentSize
        let others = (team.width > 0 ? ceil(team.width) + 8 : 0) + (age.width > 0 ? ceil(age.width) + 8 : 0)
        let nameWidth = min(ceil(nameLabel.intrinsicContentSize.width), max(bounds.width / 3, bounds.width - x - others))
        nameLabel.frame = CGRect(x: x, y: 0, width: max(0, nameWidth), height: row)
        x = nameLabel.frame.maxX + 8
        if team.width > 0 {
            teamLabel.frame = CGRect(x: x, y: ((row - ceil(team.height)) / 2).rounded(), width: ceil(team.width), height: ceil(team.height))
            x = teamLabel.frame.maxX + 8
        }
        if age.width > 0 {
            ageLabel.frame = CGRect(x: x, y: 0, width: max(0, min(ceil(age.width), bounds.width - x)), height: row)
        }
        let text = ceil(textLabel.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)
        textLabel.frame = CGRect(x: 0, y: row + 6, width: bounds.width, height: text)
    }
}

/// A button whose tap area reaches 44 points each way, however small it's drawn.
class ReviewTapAreaButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = min(0, (bounds.width - 44) / 2), dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: dx, dy: dy).contains(point)
    }
}

/// The smiley that opens a message's quick reactions' bar (pin mode's six, and + for the full
/// emoji picker), as pin mode's other threads draw it: a 12 pt face on a gray pill (26 by 20, 10 pt corners), tappable over 44 points.
final class ReviewAddReactionButton: ReviewTapAreaButton {
    private let theme: PintivTheme

    init(theme: PintivTheme, identifier: String) {
        self.theme = theme
        super.init(frame: .zero)
        let font = ReviewPinsFont.make(12, .medium, .caption1)
        setImage(UIImage(systemName: "face.smiling", withConfiguration: UIImage.SymbolConfiguration(font: font)),
                 for: .normal)
        tintColor = theme.onSurfaceVariant
        backgroundColor = theme.surfaceContainer
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        accessibilityLabel = PinsStrings.addReaction
        accessibilityIdentifier = identifier
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Whether its bar is open (VoiceOver hears it as selected).
    var isOpen = false {
        didSet { accessibilityTraits = isOpen ? [.button, .selected] : .button }
    }

    /// The pill: the face (14 pt at the default text size) with 6 by 3 around it.
    override var intrinsicContentSize: CGSize {
        let side = ceil(UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 14))
        return CGSize(width: side + 12, height: side + 6)
    }
}

/// A reaction given: the chip "👀 2" under a message (outlined and tinted when the caller gave
/// it), tappable over 44 points, as pin mode's other threads draw it.
final class ReviewReactionChip: UIControl {
    let key: PinReactionKey
    private let theme: PintivTheme
    private let label = UILabel()
    private static let insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)

    init(key: PinReactionKey, theme: PintivTheme, identifierPrefix: String) {
        self.key = key
        self.theme = theme
        super.init(frame: .zero)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        label.font = ReviewPinsFont.make(12, .medium, .caption1)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "\(identifierPrefix).reaction.\(key.rawValue)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var title: String? { label.text }

    /// What the chip shows, to redraw its outline when light or dark mode changes.
    private var shown: PinReaction?

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection), let shown else { return }
        show(shown)
    }

    func show(_ reaction: PinReaction) {
        shown = reaction
        label.text = "\(reaction.emoji) \(max(0, reaction.count))"
        label.textColor = reaction.reacted ? theme.onPrimaryContainer : theme.onSurface
        backgroundColor = reaction.reacted ? theme.primaryContainer : theme.surfaceContainer
        layer.borderWidth = reaction.reacted ? ReactionChipColors.edgeWidth : 0
        let style: UIUserInterfaceStyle = traitCollection.userInterfaceStyle == .dark ? .dark : .light
        layer.borderColor = ReactionChipColors.edge(theme: theme, style: style).cgColor
        accessibilityLabel = PinsStrings.reactionLabel(reaction, showsCount: true)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        let text = label.intrinsicContentSize
        return CGSize(width: ceil(text.width) + Self.insets.left + Self.insets.right,
                      height: ceil(text.height) + Self.insets.top + Self.insets.bottom)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.inset(by: Self.insets)
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.7 : 1 }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = min(0, (bounds.width - 44) / 2), dy = min(0, (bounds.height - 44) / 2)
        return bounds.insetBy(dx: dx, dy: dy).contains(point)
    }
}

/// The hosting controller of the review card's SwiftUI parts: pin mode's quick reactions' bar and
/// the full emoji picker, one `AnyView` host for both (one hosting type more in the SDK, not two).
/// VoiceOver's escape runs `onEscape` (the responder chain would otherwise reach the overlay,
/// which cancels the session).
final class ReviewHostingController: UIHostingController<AnyView> {
    var onEscape: (() -> Void)?

    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.pins, fallback: false) {
            guard let onEscape else { return false }
            onEscape()
            return true
        }
    }
}

/// The smiley's bar under a message: pin mode's quick reactions (`QuickReactionBar`: 👍 ❤️ 😂 🎉
/// 🔥 👏, the caller's own tinted, and + for every emoji), hosted in the card. A column narrower
/// than the bar shrinks it to fit, never past the card.
@MainActor
final class ReviewQuickReactions {
    let host = ReviewHostingController(rootView: AnyView(EmptyView()))
    /// The six as shown, with the message's state.
    private(set) var reactions: [PinReaction] = []
    private let theme: PintivTheme
    /// A tap on one of the six, and on + (the full picker).
    let onPick: (PinReactionKey) -> Void
    let onMore: () -> Void
    /// The room kept under the bar: with the entries' own spacing (16 more), its shadow (10 deep,
    /// 6 down) clears the next entry.
    static let shadowRoom: CGFloat = 4
    /// The design's bar (240 by 42), until it's measured.
    static let fallbackSize = CGSize(width: 240, height: 42)

    init(reactions: [PinReaction], theme: PintivTheme, identifier: String,
         onPick: @escaping (PinReactionKey) -> Void, onMore: @escaping () -> Void, onEscape: @escaping () -> Void) {
        self.theme = theme
        self.onPick = onPick
        self.onMore = onMore
        host.view.backgroundColor = .clear
        host.view.accessibilityIdentifier = identifier
        host.onEscape = onEscape
        show(reactions)
    }

    var view: UIView { host.view }

    /// Shows `reactions` (a change of state redraws the bar in place).
    func show(_ reactions: [PinReaction]) {
        guard reactions != self.reactions else { return }
        self.reactions = reactions
        measured = nil
        let pick = onPick, more = onMore
        host.rootView = AnyView(QuickReactionBar(reactions: reactions, theme: theme,
                                                 onPick: { key in PintivFailSafe.run(.pins) { pick(key) } },
                                                 onMore: { PintivFailSafe.run(.pins) { more() } })
            .fixedSize()
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .ignoresSafeArea())
    }

    /// The bar's measured size, until what it shows changes (a text size change rebuilds the bar).
    private var measured: CGSize?

    /// The bar's own size (the design's until it can be measured), measured once per change.
    var naturalSize: CGSize {
        if let measured { return measured }
        let size = host.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              size.width < 10_000, size.height < 10_000 else { return Self.fallbackSize }
        let rounded = CGSize(width: ceil(size.width), height: ceil(size.height))
        measured = rounded
        return rounded
    }

    /// The scale that fits a bar `natural` wide in `maxWidth`: 1, or less when it's narrower. Pure.
    nonisolated static func scale(natural: CGFloat, maxWidth: CGFloat) -> CGFloat {
        guard natural > 0, maxWidth.isFinite, maxWidth > 0, natural > maxWidth else { return 1 }
        return maxWidth / natural
    }

    /// Places the bar with its top-left at `origin`, at most `maxWidth` wide; returns the size it
    /// takes on screen.
    @discardableResult
    func place(at origin: CGPoint, maxWidth: CGFloat) -> CGSize {
        let size = naturalSize
        let scale = Self.scale(natural: size.width, maxWidth: maxWidth)
        view.transform = .identity
        view.bounds = CGRect(origin: .zero, size: size)
        view.transform = scale < 1 ? CGAffineTransform(scaleX: scale, y: scale) : .identity
        let shown = CGSize(width: size.width * scale, height: size.height * scale)
        view.center = CGPoint(x: origin.x + shown.width / 2, y: origin.y + shown.height / 2)
        return shown
    }
}

/// One message's reactions in the thread card: the add-reaction button, the chips given (any
/// emoji) and the smiley's bar (when open). The card lays them out; this only keeps them.
@MainActor
final class ReviewMessageReactions {
    let target: ReactionTarget
    let addButton: ReviewAddReactionButton
    private(set) var chips: [ReviewReactionChip] = []
    private(set) var picker: ReviewQuickReactions?
    let identifierPrefix: String

    init(target: ReactionTarget, theme: PintivTheme) {
        self.target = target
        identifierPrefix = target == .feedback ? "pintiv.reviewThread" : "pintiv.reviewThread.reply"
        addButton = ReviewAddReactionButton(theme: theme, identifier: identifierPrefix + ".addReaction")
    }

    /// Where the chips go: none given, the smiley at the end of the text's first line; else the
    /// chips then the smiley, in rows under the text.
    var placement: ThreadReactions.Placement { chips.isEmpty ? .lineEnd : .belowText }

    /// Whether a smiley `buttonWidth` wide fits at the line's end, in the `room` the text leaves
    /// beside it with `inset` to the card's edge (and 4 to the text). With the largest text sizes
    /// it doesn't: it goes under the text, as with chips, never over a word. Pure.
    nonisolated static func fitsLineEnd(buttonWidth: CGFloat, room: CGFloat, inset: CGFloat) -> Bool {
        buttonWidth + inset + 4 <= room
    }

    /// Shows `shown` (the chips) and, when `pickerOpen`, the bar of `quick` (its + calls `more`,
    /// VoiceOver's escape `close`), hosted as `parent`'s child; views are kept by key, so
    /// VoiceOver's focus stays on a chip whose count changed.
    func update(shown: [PinReaction], quick: [PinReaction], pickerOpen: Bool, in container: UIView,
                parent: UIViewController?, theme: PintivTheme, toggle: @escaping (PinReactionKey) -> Void,
                more: @escaping () -> Void, close: @escaping () -> Void) {
        var kept: [ReviewReactionChip] = []
        for reaction in shown {
            let chip = chips.first(where: { $0.key == reaction.key }) ?? {
                let made = ReviewReactionChip(key: reaction.key, theme: theme, identifierPrefix: identifierPrefix)
                let key = reaction.key
                made.addAction(UIAction { _ in PintivFailSafe.run(.pins) { toggle(key) } }, for: .touchUpInside)
                container.addSubview(made)
                return made
            }()
            chip.show(reaction)
            kept.append(chip)
        }
        for chip in chips where !kept.contains(where: { $0 === chip }) { chip.removeFromSuperview() }
        chips = kept
        addButton.isOpen = pickerOpen
        if pickerOpen {
            if let picker {
                picker.show(quick)
            } else {
                let made = ReviewQuickReactions(reactions: quick, theme: theme,
                                                identifier: identifierPrefix + ".reactionPicker",
                                                onPick: toggle, onMore: more, onEscape: close)
                parent?.addChild(made.host)
                container.addSubview(made.view)
                made.host.didMove(toParent: parent)
                picker = made
            }
        } else {
            removePicker()
        }
    }

    private func removePicker() {
        guard let picker else { return }
        picker.host.willMove(toParent: nil)
        picker.view.removeFromSuperview()
        picker.host.removeFromParent()
        self.picker = nil
    }

    func removeAll() {
        addButton.removeFromSuperview()
        chips.forEach { $0.removeFromSuperview() }
        chips = []
        removePicker()
    }

    /// Lays the reactions out for a message whose text starts at `textTop` and whose entry ends
    /// at `entryBottom`, in a column from `x`, `width` wide, with the smiley's line-end spot at
    /// `lineEndX`. Returns the bottom of what it placed (`entryBottom` when nothing is under the
    /// text).
    func layout(x: CGFloat, width: CGFloat, textTop: CGFloat, entryBottom: CGFloat, lineEndX: CGFloat,
                lineEndFits: Bool = true, showsButton: Bool) -> CGFloat {
        addButton.isHidden = !showsButton
        let button = addButton.intrinsicContentSize
        var bottom = entryBottom
        if placement == .lineEnd && (lineEndFits || !showsButton) {
            addButton.frame = CGRect(x: lineEndX, y: textTop, width: button.width, height: button.height)
        } else {
            let sizes = chips.map { chip -> CGSize in
                let size = chip.intrinsicContentSize
                return CGSize(width: ceil(size.width), height: max(ceil(size.height), button.height))
            } + (showsButton ? [button] : [])
            let flow = PinsFlow.frames(sizes, maxWidth: width, spacing: 6)
            let top = entryBottom + 6
            for (index, chip) in chips.enumerated() where index < flow.origins.count {
                chip.frame = CGRect(origin: CGPoint(x: x + flow.origins[index].x, y: top + flow.origins[index].y),
                                    size: sizes[index])
            }
            if showsButton, let origin = flow.origins.last {
                addButton.frame = CGRect(origin: CGPoint(x: x + origin.x, y: top + origin.y), size: button)
            }
            bottom = top + flow.size.height
        }
        if let picker {
            let size = picker.place(at: CGPoint(x: x, y: bottom + 6), maxWidth: width)
            bottom += 6 + size.height + ReviewQuickReactions.shadowRoom
        }
        return bottom
    }
}

/// The 30-point send button, with a 44-point tap area.
final class ReviewPinSendButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -7, dy: -7).contains(point)
    }
}

/// A label with the Team label's padding (8 by 3).
final class PaddedLabel: UILabel {
    static let insets = UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + Self.insets.left + Self.insets.right,
                      height: size.height + Self.insets.top + Self.insets.bottom)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: Self.insets))
    }
}

/// The review pin's thread card, as the design draws it: "Feedback" with ⋯ and × over a hairline;
/// the team's comment (the author's initials avatar, name, the Team label and its age, then the
/// text); each reply the same way (the team's with its member's initials, name and the Team
/// label); each message's reactions as pin mode's other threads show them (none given: the
/// smiley at the end of the text's first line; else the chips, then the smiley, under the text;
/// the smiley's bar under them: pin mode's quick reactions, whose + opens the full emoji picker);
/// the Reply field with its send button. No upvote. UIKit, laid out by hand: the card is small,
/// and SwiftUI's generic views would cost the host app several times its size (the bar and the
/// picker are pin mode's own SwiftUI views, shared, in one `AnyView` host).
final class ReviewPinThreadViewController: UIViewController, UITextFieldDelegate {
    let model: ReviewPinThreadModel
    private(set) var theme: PintivTheme
    /// The card's natural height changed (pin mode lays the popover out again).
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onClose: () -> Void = {}

    private let scroll = UIScrollView()
    private let titleLabel = UILabel()
    private let moreButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let divider = UIView()
    private var entries: [ReviewPinEntryView] = []
    /// Each entry's reactions, in the same order.
    private(set) var entryReactions: [ReviewMessageReactions] = []
    private var shownReplyIds: [String] = []
    private let field = UIView()
    let textField = UITextField()
    let sendButton = ReviewPinSendButton(type: .custom)
    private let spinner = UIActivityIndicatorView(style: .medium)
    let retryButton = UIButton(type: .custom)
    private var lastHeight: CGFloat = 0
    /// The full emoji picker, while it's shown (the bar's +).
    private(set) weak var fullPicker: ReviewHostingController?

    static let cornerRadius: CGFloat = 16
    private static let entryInsets = UIEdgeInsets(top: 12, left: 14, bottom: 4, right: 46)
    /// The add-reaction button at a line's end: 11 from the card's right edge.
    private static let lineEndInset: CGFloat = 11

    init(model: ReviewPinThreadModel, theme: PintivTheme) {
        self.model = model
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        PintivFailSafe.run(.pins) { build() }
    }

    private func build() {
        view.layer.cornerRadius = Self.cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1
        view.clipsToBounds = true
        view.accessibilityIdentifier = "pintiv.reviewThread"
        view.accessibilityLabel = ReviewPinsStrings.threadLabel
        view.accessibilityContainerType = .semanticGroup
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        view.addSubview(scroll)

        titleLabel.text = PinsStrings.feedbackTitle
        titleLabel.font = ReviewPinsFont.make(13, .semibold, .footnote)
        titleLabel.accessibilityTraits = .header
        scroll.addSubview(titleLabel)
        let symbol = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        for (button, name, label, identifier) in [
            (moreButton, "ellipsis", PinsStrings.moreActions, "pintiv.reviewThread.more"),
            (closeButton, "xmark", PinsStrings.close, "pintiv.reviewThread.close"),
        ] {
            button.setImage(UIImage(systemName: name, withConfiguration: symbol), for: .normal)
            button.accessibilityLabel = label
            button.accessibilityIdentifier = identifier
            scroll.addSubview(button)
        }
        // ⋯ holds Close, as pin mode's other threads that aren't the person's own.
        moreButton.menu = UIMenu(children: [UIAction(title: PinsStrings.close) { [weak self] _ in
            PintivFailSafe.run(.pins) { self?.onClose() }
        }])
        moreButton.showsMenuAsPrimaryAction = true
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        divider.isAccessibilityElement = false
        scroll.addSubview(divider)


        field.layer.cornerRadius = 20
        field.layer.cornerCurve = .continuous
        scroll.addSubview(field)
        textField.font = ReviewPinsFont.make(15, .regular, .subheadline)
        textField.adjustsFontForContentSizeCategory = true
        textField.attributedPlaceholder = NSAttributedString(string: PinsStrings.reply, attributes: [
            .foregroundColor: ReviewPinsColors.placeholder,
        ])
        textField.accessibilityLabel = PinsStrings.reply
        textField.accessibilityIdentifier = "pintiv.reviewThread.replyField"
        textField.returnKeyType = .send
        textField.delegate = self
        textField.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        field.addSubview(textField)
        sendButton.layer.cornerRadius = 15
        sendButton.setImage(UIImage(systemName: "arrow.up",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)), for: .normal)
        sendButton.accessibilityIdentifier = "pintiv.reviewThread.send"
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        field.addSubview(sendButton)
        spinner.hidesWhenStopped = true
        sendButton.addSubview(spinner)

        retryButton.setTitle(PinsStrings.replyFailed, for: .normal)
        retryButton.setImage(UIImage(systemName: "exclamationmark.circle")?.withRenderingMode(.alwaysTemplate), for: .normal)
        retryButton.titleLabel?.font = ReviewPinsFont.make(13, .medium, .footnote)
        retryButton.contentHorizontalAlignment = .leading
        retryButton.accessibilityHint = PinsStrings.replyFailedHint
        retryButton.accessibilityIdentifier = "pintiv.reviewThread.replyRetry"
        retryButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        scroll.addSubview(retryButton)

        applyColors()
        model.onChange = { [weak self] in PintivFailSafe.run(.pins) { self?.refresh() } }
        refresh()
    }

    /// The card's own colors, from `theme` (the entries, reactions and send button take it in
    /// `refresh`).
    private func applyColors() {
        view.backgroundColor = theme.surface
        view.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
        titleLabel.textColor = theme.onSurface
        moreButton.tintColor = theme.onSurfaceVariant
        closeButton.tintColor = theme.onSurfaceVariant
        divider.backgroundColor = theme.outlineVariant
        field.backgroundColor = theme.surfaceContainer
        textField.textColor = theme.onSurface
        // The cursor in the field's own text color, not the window's accent (see `pintivCaret`).
        textField.tintColor = theme.onSurface
        spinner.color = theme.onPrimary
        retryButton.tintColor = theme.onErrorContainer
        retryButton.setTitleColor(theme.onErrorContainer, for: .normal)
    }

    /// A fresh config's Branding while the thread is open: the card, its messages, their
    /// reactions and the send button take the new colors. What's typed, the focus and the scroll
    /// position stay.
    func apply(theme: PintivTheme) {
        self.theme = theme
        guard isViewLoaded else { return }
        PintivFailSafe.run(.pins) {
            applyColors()
            let offset = scroll.contentOffset
            refresh(rebuild: true)
            scroll.contentOffset = offset
        }
    }

    @objc private func closeTapped() { PintivFailSafe.run(.pins) { onClose() } }
    @objc private func sendTapped() { PintivFailSafe.run(.pins) { model.sendReply() } }
    @objc private func textChanged() {
        PintivFailSafe.run(.pins) { model.replyText = textField.text ?? "" }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        PintivFailSafe.run(.pins) { model.sendReply() }
        return false
    }

    /// The replies, the field and the send button as the model has them.
    private func refresh(rebuild: Bool = false) {
        let ids = model.replies.map(\.id)
        if rebuild || entries.isEmpty || ids != shownReplyIds {
            entries.forEach { $0.removeFromSuperview() }
            entryReactions.forEach { $0.removeAll() }
            let comment = ReviewPinEntryView(initials: model.pin.byline.shortInitials, name: model.pin.byline.name,
                                             isTeam: true, age: model.age(model.pin.createdAt), text: model.pin.comment,
                                             avatarFontSize: 8.5, theme: theme)
            comment.accessibilityIdentifier = "pintiv.reviewThread.comment"
            scroll.addSubview(comment)
            entries = [comment] + model.replies.map { reply in
                let initials = Self.initial(reply)
                let entry = ReviewPinEntryView(initials: initials, name: Self.name(reply),
                                               isTeam: reply.author == .team, age: model.age(reply.createdAt),
                                               text: reply.text, avatarFontSize: initials.count > 1 ? 8.5 : 11,
                                               theme: theme)
                entry.accessibilityIdentifier = "pintiv.reviewThread.reply"
                scroll.addSubview(entry)
                return entry
            }
            // Each message's reactions follow its entry (VoiceOver reads them after its text).
            let targets = [ReactionTarget.feedback] + model.replies.map { ReactionTarget.reply($0.id) }
            entryReactions = zip(entries, targets).map { entry, target in
                let reactions = ReviewMessageReactions(target: target, theme: theme)
                reactions.addButton.addAction(UIAction { [weak self] _ in
                    PintivFailSafe.run(.pins) { self?.model.togglePicker(target) }
                }, for: .touchUpInside)
                scroll.insertSubview(reactions.addButton, aboveSubview: entry)
                return reactions
            }
            shownReplyIds = ids
        }
        for reactions in entryReactions {
            let target = reactions.target
            let open = model.pickerFor == target
            reactions.update(shown: model.canReact ? model.shownReactions(target) : [],
                             quick: open ? model.quickReactions(target) : [], pickerOpen: open, in: scroll,
                             parent: self, theme: theme,
                             toggle: { [weak self] key in self?.model.toggleReaction(target, key: key) },
                             more: { [weak self] in self?.openFullPicker(target) },
                             close: { [weak self] in
                                 guard let self, self.model.pickerFor == target else { return }
                                 self.model.pickerFor = nil
                             })
        }
        if textField.text != model.replyText { textField.text = model.replyText }
        let sending = model.replyState == .sending
        let enabled = model.canSendReply
        textField.isEnabled = !sending
        // Never `isEnabled = false`: UIKit would dim the arrow; the design draws it white on grey.
        // A tap with nothing to send does nothing (the model checks), and VoiceOver hears it's off.
        sendButton.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
        sendButton.backgroundColor = enabled || sending ? theme.primary : ReviewPinsColors.sendDisabled
        sendButton.tintColor = enabled ? theme.onPrimary : .white
        // The accent on the field: the ink edge where it has under 3:1 there.
        AccentButtonEdge.attach(to: sendButton, fill: theme.primary, surface: theme.surfaceContainer,
                                shown: enabled || sending)
        sendButton.imageView?.alpha = sending ? 0 : 1
        if sending { spinner.startAnimating() } else { spinner.stopAnimating() }
        sendButton.accessibilityLabel = sending ? PinsStrings.sendingReply : PinsStrings.sendReply
        sendButton.accessibilityHint = enabled || sending ? nil : PinsStrings.sendReplyDisabledHint
        retryButton.isHidden = model.replyState != .failed
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    // MARK: The full emoji picker

    /// The bar's +: the full emoji picker for `target`'s message (pin mode's own: search,
    /// Frequently used, every emoji by group, the skin tone, light and dark), in a sheet that
    /// swipes down to close. A pick reacts with it (or takes it back) and closes the sheet.
    func openFullPicker(_ target: ReactionTarget) {
        guard model.canReact, fullPicker == nil else { return }
        // Over pin mode's overlay, as its other sheets; never over another sheet.
        let presenter = parent ?? self
        guard presenter.presentedViewController == nil else {
            model.pickerFor = nil
            return
        }
        let sheet = ReviewHostingController(rootView: AnyView(EmojiPickerSheet(
            reacted: model.reacted(target), theme: theme,
            onPick: { [weak self] key, from in PintivFailSafe.run(.pins) { self?.fullPickerPicked(target, key: key, from: from) } },
            onClose: { [weak self] in PintivFailSafe.run(.pins) { self?.dismissFullPicker() } })))
        sheet.onEscape = { [weak self] in self?.dismissFullPicker() }
        sheet.view.backgroundColor = theme.surface
        sheet.view.accessibilityIdentifier = "pintiv.reviewThread.emojiPicker"
        sheet.modalPresentationStyle = .pageSheet
        if let controller = sheet.sheetPresentationController {
            controller.detents = [.medium(), .large()]
            // iOS 15: the sheet draws the design's grabber itself.
            if #available(iOS 16.0, *) { controller.prefersGrabberVisible = true }
        }
        fullPicker = sheet
        model.fullPickerOpened(for: target)
        presenter.present(sheet, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// A pick in the full picker: the sheet closes and the reaction flips (`from`: the picker's
    /// grid, Frequently used or search).
    func fullPickerPicked(_ target: ReactionTarget, key: PinReactionKey, from: ReactionFrom) {
        dismissFullPicker()
        model.toggleReaction(target, key: key, from: from)
    }

    /// Closes the full picker, if it's shown. One still coming up closes once it's up (UIKit drops
    /// a dismissal asked for during the presentation).
    func dismissFullPicker(animated: Bool = true) {
        guard let sheet = fullPicker else { return }
        fullPicker = nil
        Self.dismiss(sheet, animated: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    private static func dismiss(_ sheet: UIViewController, animated: Bool) {
        if sheet.isBeingPresented, let coordinator = sheet.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak sheet] _ in
                PintivFailSafe.run(.pins) {
                    guard let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed else { return }
                    sheet.dismiss(animated: animated)
                }
            }
        } else if sheet.presentingViewController != nil, !sheet.isBeingDismissed {
            sheet.dismiss(animated: animated)
        }
    }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        // The thread closed (or pin mode ended): its picker goes with it.
        if parent == nil { PintivFailSafe.run(.pins) { dismissFullPicker(animated: false) } }
    }

    /// A reply's avatar letters: the team member's initials on the team's reply ("AK", or "T"),
    /// else the server's initial, else "Y" for the caller's own, "T" for the team and "A" for
    /// another app user.
    static func initial(_ reply: PinReply) -> String {
        if let team = reply.teamByline { return team.shortInitials }
        if let byline = reply.byline { return String(byline.initial.prefix(ReviewPinByline.shownInitials)) }
        switch reply.author {
        case .you: return String(PinsStrings.authorYou.prefix(1))
        case .team: return String(PinsStrings.authorTeam.prefix(1))
        case .tester: return String(PinsStrings.authorAnotherAppUser.prefix(1))
        }
    }

    /// A reply's author: the team member's name on the team's reply ("Alex K.", or "The team"),
    /// else as the server shows it.
    static func name(_ reply: PinReply) -> String {
        reply.teamByline?.name ?? PinsStrings.replyAuthor(reply.author, byline: reply.byline)
    }

    /// The card's height for `width`, laying it out at that width.
    func naturalHeight(width: CGFloat) -> CGFloat {
        let height = layout(width: width)
        // The Reply field may sit docked at the card's bottom: placed again in the next pass.
        if isViewLoaded { view.setNeedsLayout() }
        return height
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        PintivFailSafe.run(.pins) {
            scroll.frame = view.bounds
            let height = layout(width: view.bounds.width)
            scroll.contentSize = CGSize(width: view.bounds.width, height: height)
            if abs(height - lastHeight) > 0.5 {
                lastHeight = height
                // Pin mode resizes this view from inside this pass: the scroll view (which clips)
                // takes the new size now, or a reply's failure line would stay cut off.
                onHeightChange(height)
                scroll.frame = view.bounds
            }
            dockReplyField(natural: height)
        }
    }

    /// A card shorter than its thread: the Reply field (and its retry line) sit whole at its
    /// bottom, with their padding, and the messages scroll above them. Otherwise they stay at the
    /// end of the messages, in the scroll view.
    @_optimize(size)
    private func dockReplyField(natural: CGFloat) {
        let bounds = view.bounds
        let dockTop = field.frame.minY - 10
        let dockHeight = natural - dockTop
        let docked = bounds.height + 0.5 < natural && dockHeight > 0 && dockTop > 0
        for part in [field, retryButton] as [UIView] {
            let parent: UIView = docked ? view : scroll
            if part.superview !== parent { parent.addSubview(part) }
            if docked { part.frame.origin.y += bounds.height - natural }
        }
        guard docked else { return }
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - dockHeight))
        scroll.contentSize = CGSize(width: bounds.width, height: dockTop)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        PintivFailSafe.run(.pins) {
            view.layer.borderColor = theme.outlineVariant.resolvedColor(with: traitCollection).cgColor
            // The text size changed while the thread is open: the fonts and the avatars follow; a
            // switch to dark mode (or back) draws the chips' outlines again.
            let sizeChanged = previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
            guard sizeChanged || traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
                  !entries.isEmpty else { return }
            titleLabel.font = ReviewPinsFont.make(13, .semibold, .footnote)
            retryButton.titleLabel?.font = ReviewPinsFont.make(13, .medium, .footnote)
            refresh(rebuild: true)
        }
    }

    /// Lays the card out at `width`; returns its height.
    @discardableResult
    private func layout(width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return 0 }
        // The header: 14 in, 10 from the top, ⋯ and × (18 pt, 12 apart) 10 from the right, each
        // in a 44-point tap area.
        let titleHeight = ceil(titleLabel.font.lineHeight)
        let headHeight = max(18, titleHeight) + 20
        let icon: CGFloat = 18, touch: CGFloat = 44
        let closeMidX = width - 10 - icon / 2
        let moreMidX = closeMidX - icon - 12
        closeButton.frame = CGRect(x: closeMidX - touch / 2, y: headHeight / 2 - touch / 2, width: touch, height: touch)
        moreButton.frame = CGRect(x: moreMidX - touch / 2, y: headHeight / 2 - touch / 2, width: touch, height: touch)
        titleLabel.frame = CGRect(x: 14, y: (headHeight - titleHeight) / 2, width: max(0, moreButton.frame.minX - 14),
                                  height: titleHeight)
        divider.frame = CGRect(x: 0, y: headHeight, width: width, height: 1)
        var y = divider.frame.maxY
        let inner = max(0, width - Self.entryInsets.left - Self.entryInsets.right)
        for (index, entry) in entries.enumerated() {
            y += Self.entryInsets.top
            let height = entry.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height
            entry.frame = CGRect(x: Self.entryInsets.left, y: y, width: inner, height: height)
            var bottom = entry.frame.maxY
            if index < entryReactions.count {
                let reactions = entryReactions[index]
                let button = reactions.addButton.intrinsicContentSize
                let fits = ReviewMessageReactions.fitsLineEnd(buttonWidth: button.width, room: Self.entryInsets.right,
                                                              inset: Self.lineEndInset)
                bottom = reactions.layout(x: Self.entryInsets.left, width: inner, textTop: entry.frame.minY + entry.textTop,
                                          entryBottom: bottom, lineEndX: width - Self.lineEndInset - button.width,
                                          lineEndFits: fits, showsButton: model.canReact)
            }
            y = bottom + Self.entryInsets.bottom
        }
        // The Reply field: 10 around it, 40 high at least, 14 in, the send button 5 from its edge.
        y += 10
        let fieldWidth = max(0, width - 20)
        let lineHeight = ceil(textField.font?.lineHeight ?? 18)
        let fieldHeight = max(40, lineHeight + 10)
        field.frame = CGRect(x: 10, y: y, width: fieldWidth, height: fieldHeight)
        sendButton.frame = CGRect(x: fieldWidth - 5 - 30, y: (fieldHeight - 30) / 2, width: 30, height: 30)
        spinner.center = CGPoint(x: 15, y: 15)
        textField.frame = CGRect(x: 14, y: 0, width: max(0, sendButton.frame.minX - 8 - 14), height: fieldHeight)
        y = field.frame.maxY
        if !retryButton.isHidden {
            retryButton.frame = CGRect(x: 10, y: y + 6, width: fieldWidth, height: 44)
            y = retryButton.frame.maxY
        }
        return ceil(y + 10)
    }
}

/// The design's colors App Review adds, light and dark.
enum ReviewPinsColors {
    /// The send button with nothing to send (#C9CCD8).
    static let sendDisabled = PintivTheme.dynamic(light: 0xC9CCD8, dark: 0x4A4E62)
    /// The Reply field's placeholder (#9A9FB5).
    static let placeholder = PintivTheme.dynamic(light: 0x9A9FB5, dark: 0x8A8FA8)
}

// MARK: The tip

/// "Your team asked you to open <screen>", its line, and "Got it": a white card with a 16 pt
/// corner, 20 pt inside, the design's soft shadow, at the bottom of pin mode.
final class ReviewAskCardView: UIView {
    let titleLabel = UILabel()
    let bodyLabel = UILabel()
    let gotItButton = UIButton(type: .custom)
    var onGotIt: (() -> Void)?

    static let padding: CGFloat = 20
    static let maxWidth: CGFloat = 560
    private static let buttonHeight: CGFloat = 36

    init(screen: String, theme: PintivTheme) {
        super.init(frame: .zero)
        backgroundColor = theme.surface
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor(red: 0x05 / 255.0, green: 0x08 / 255.0, blue: 0x38 / 255.0, alpha: 1).cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 8)
        titleLabel.text = ReviewPinsStrings.askTitle(screen)
        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = theme.onSurface
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityIdentifier = "pintiv.reviewAsk.title"
        addSubview(titleLabel)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 19
        let bodyFont = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .regular))
        bodyLabel.attributedText = NSAttributedString(string: ReviewPinsStrings.askBody, attributes: [
            .font: bodyFont, .foregroundColor: theme.onSurfaceVariant, .paragraphStyle: paragraph,
        ])
        bodyLabel.numberOfLines = 0
        bodyLabel.accessibilityIdentifier = "pintiv.reviewAsk.body"
        addSubview(bodyLabel)
        gotItButton.setTitle(ReviewPinsStrings.gotIt, for: .normal)
        gotItButton.setTitleColor(theme.pinNumberOnWhite, for: .normal)
        gotItButton.titleLabel?.font = UIFontMetrics(forTextStyle: .callout)
            .scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
        gotItButton.titleLabel?.adjustsFontForContentSizeCategory = true
        // The accent at 6 % on the card (#F4EFFF on pintiv blue).
        gotItButton.backgroundColor = theme.primary.withAlphaComponent(0.06)
        gotItButton.layer.cornerRadius = 10
        gotItButton.layer.cornerCurve = .continuous
        gotItButton.accessibilityHint = ReviewPinsStrings.gotItHint
        gotItButton.accessibilityIdentifier = "pintiv.reviewAsk.gotIt"
        gotItButton.addTarget(self, action: #selector(gotItTapped), for: .touchUpInside)
        addSubview(gotItButton)
        accessibilityIdentifier = "pintiv.reviewAsk"
        accessibilityElements = [titleLabel, bodyLabel, gotItButton]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func gotItTapped() {
        PintivFailSafe.run(.pins) { onGotIt?() }
    }

    private var buttonSize: CGSize {
        let title = gotItButton.titleLabel?.intrinsicContentSize ?? .zero
        return CGSize(width: ceil(title.width) + 32, height: max(Self.buttonHeight, ceil(title.height) + 18))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let width = min(size.width, Self.maxWidth)
        let inner = max(0, width - 2 * Self.padding)
        let title = titleLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height
        let body = bodyLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height
        // 8 between the lines, 8 + 6 above the button (the design's gap and the actions' top).
        let height = Self.padding + ceil(title) + 8 + ceil(body) + 8 + 6 + buttonSize.height + Self.padding
        return CGSize(width: width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inner = max(0, bounds.width - 2 * Self.padding)
        let title = ceil(titleLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
        let body = ceil(bodyLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
        titleLabel.frame = CGRect(x: Self.padding, y: Self.padding, width: inner, height: title)
        bodyLabel.frame = CGRect(x: Self.padding, y: titleLabel.frame.maxY + 8, width: inner, height: body)
        let button = buttonSize
        gotItButton.frame = CGRect(x: Self.padding, y: bodyLabel.frame.maxY + 14, width: min(button.width, inner),
                                   height: button.height)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 16).cgPath
    }
}
