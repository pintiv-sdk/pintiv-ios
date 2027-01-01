import FeedbackNetwork
import SwiftUI
import UIKit

// The pin's thread: the comment with its author, date and status chip, its upvote box at the
// right, its images (the caller's own), the reactions under the text (👍 among them, an ordinary
// reaction apart from the upvote box), the replies with their own reactions and the reply field with its images. Never
// anyone else's screenshot: the thread has none.

/// What an upvote, reaction or reply result changed on a pin, for the pin list to merge.
enum PinThreadChange: Equatable {
    /// The server's upvote state for the pin.
    case upvote(id: String, upvotes: Int, upvoted: Bool)
    /// One more reply; `threadCount`: the loaded thread's replies, when it was loaded.
    case replied(id: String, threadCount: Int?)
    /// The server's reaction state for the pin (the five, then any other emoji; 👍 is an ordinary
    /// reaction, apart from the upvotes).
    case reactions(id: String, reactions: [PinReaction], upvotes: Int, upvoted: Bool)
    /// One reply fewer (the person deleted their own).
    case replyRemoved(id: String)
    /// The person edited their own comment: the list's preview follows.
    case edited(id: String, comment: String, editedAt: Date?)

    var id: String {
        switch self {
        case .upvote(let id, _, _), .replied(let id, _), .reactions(let id, _, _, _), .replyRemoved(let id),
             .edited(let id, _, _): return id
        }
    }

    /// `pin` with this change merged in: the upvote fields for an upvote, the reply count (one
    /// more, at least the thread's) for a reply; everything else as `pin` has it.
    func merged(into pin: PinSummary) -> PinSummary {
        var pin = pin
        switch self {
        case let .upvote(_, upvotes, upvoted):
            pin.upvotes = max(0, upvotes)
            pin.upvoted = upvoted
            // The upvote never touches the reactions: 👍 is an ordinary one.
        case let .replied(_, threadCount):
            pin.replies = max(max(0, pin.replies) + 1, threadCount ?? 0)
        case let .reactions(_, reactions, upvotes, upvoted):
            pin.reactions = reactions
            pin.upvotes = max(0, upvotes)
            pin.upvoted = upvoted
        case .replyRemoved:
            pin.replies = max(0, pin.replies - 1)
        case let .edited(_, comment, editedAt):
            pin.preview = DeviceInfo.prefix(comment, scalars: PinSummary.maxPreviewLength)
            pin.editedAt = editedAt ?? pin.editedAt
        }
        return pin
    }
}

@MainActor
final class PinThreadModel: ObservableObject {
    enum LoadState: Equatable {
        /// The pin's preview shows meanwhile.
        case loading
        case loaded
        case failed
    }

    enum ReplyState: Equatable {
        case idle
        case sending
        case failed
    }

    /// Where an upvote came from, for `pinUpvoted`'s `from`: the upvote box, the only way to it
    /// (👍 in the reactions is an ordinary reaction).
    enum UpvoteSource: String, Equatable {
        case box
    }

    /// A reaction on one of the thread's replies, for its request in flight.
    struct ReplyReactionKey: Hashable {
        let replyId: String
        let key: PinReactionKey
    }

    /// The ⋯ menu's actions on the person's own feedback.
    enum OwnAction: Equatable {
        case delete
    }

    /// Delete: nothing, the request in flight, or the last one failed (its line shows
    /// under the comment; the thread stays).
    enum OwnActionState: Equatable {
        case idle
        case working(OwnAction)
        case failed(OwnAction)
    }

    /// ⋯ › Edit: reading (no editor), the field on show, Save in flight, the last Save failed
    /// (the editor stays with "Couldn't save. Try again."), or the server said the team has acted
    /// (`409 edit_closed`: the text stays in the field, Save goes).
    enum EditState: Equatable {
        case idle
        case editing
        case saving
        case failed
        case closed
    }

    let pin: PinSummary
    /// The config's statuses (a fresh config's replace them while the thread shows).
    @Published var statuses: [PinStatus]
    /// Called when the upvote or the reply count changed (the pin list merges it into its copy:
    /// only what the result changed, never this model's snapshot of the rest).
    var onPinChanged: ((PinThreadChange) -> Void)?
    /// Called once a reply was sent (for `pinReplySent`), and on an upvote toggle (`true` on,
    /// with where it came from).
    var onReplySent: (() -> Void)?
    var onUpvoteToggled: ((Bool, UpvoteSource) -> Void)?
    /// Called once the thread's load ended (`true`: it loaded), not when it was dropped.
    var onLoadEnded: ((Bool) -> Void)?
    /// Called once the server took a reaction, 👍 included (`true` on); the upvote box reports
    /// through `onUpvoteToggled`.
    var onReactionToggled: ((PinReactionKey, Bool) -> Void)?
    /// The owner's image picker: called with how many more images fit and a completion that takes
    /// the picked images (already shrunk JPEGs). Nil: no attach button.
    var onPickImages: ((Int, @escaping ([Data]) -> Void) -> Void)?
    /// The host's handling of the person's own feedback once the server deleted it (for
    /// everyone). The ⋯ menu offers Edit and Delete, and the person's own replies Delete, only
    /// when the host sets it (pin mode does). Called even after the popover closed (the pin still
    /// goes); never after `cancel()`.
    var onDeleted: ((PinSummary) -> Void)?
    /// The server has the report and hide routes (the host asked it): only then does ⋯ on
    /// someone else's feedback offer Report and Hide. Without them it offers Close, as before.
    var moderationAllowed = false
    /// The host's sheets for someone else's feedback: Report's reasons, and Hide's confirmation
    /// (with the name the menu showed). Both set: ⋯ can offer them.
    var onRequestReport: ((PinSummary) -> Void)?
    var onRequestHide: ((PinSummary, String?) -> Void)?
    /// A load is on its way.
    var isLoading: Bool { loadTask != nil }
    /// A just-sent pin's thread: its own words until it lands, every call waiting for its ID.
    var sent: SentPin?
    /// Delete on a just-sent pin not on the server yet (Undo during the hold, else withdrawn): the host's.
    var onDeleteSent: ((SentPin) -> Result<Void, APIFailure>)?
    /// How many loads failed in a row: the first shows nothing (the person's next action tries again,
    /// quietly); from the second, "Couldn't load this thread." with Try again.
    @Published private(set) var loadFailures = 0

    /// An image attached to the reply, with its small preview once decoded (off the main thread).
    struct AttachedImage: Identifiable, Equatable {
        let id: Int
        let data: Data
        var preview: UIImage?
    }

    /// The largest attached image kept (the server's per-image limit).
    nonisolated static let maxImageBytes = 2_097_152

    @Published private(set) var loadState: LoadState = .loading
    @Published private(set) var thread: PinThread?
    @Published private(set) var upvotes: Int
    @Published private(set) var upvoted: Bool
    @Published private(set) var isTogglingUpvote = false
    @Published private(set) var replyState: ReplyState = .idle
    /// The feedback's reactions, by emoji, 👍 among them (the upvotes are `upvotes`, apart).
    @Published private var reactionStates: ReactionTally
    /// The reactions whose request is in flight (one at a time each).
    @Published private(set) var togglingReactions: Set<PinReactionKey> = []
    /// Each reply's reactions, by reply ID and emoji (👍 is an ordinary reaction there). At most
    /// `PinThread.maxReplies` replies' worth.
    @Published private var replyReactionStates: [String: ReactionTally] = [:]
    /// The reply reactions whose request is in flight (one at a time each).
    @Published private(set) var togglingReplyReactions: Set<ReplyReactionKey> = []
    /// The images going with the next reply (at most `PinThread.maxImages`).
    @Published private(set) var replyImages: [AttachedImage] = []
    /// The last reply went in without its images (the organization's storage is full).
    @Published private(set) var imagesRefused = false
    /// Delete on the comment.
    @Published private(set) var ownActionState: OwnActionState = .idle
    /// The person's own reply whose delete is in flight (one at a time).
    @Published private(set) var deletingReplyId: String?
    /// The person's own reply whose last delete failed ("Couldn't delete. Try again." under it).
    @Published private(set) var failedReplyId: String?
    /// Delete's confirmation on show (the system alert): the comment's, or a reply's.
    @Published private(set) var pendingDelete: DeleteTarget?
    /// ⋯ › Edit on the comment.
    @Published private(set) var editState: EditState = .idle
    /// The server refused an edit (`409 edit_closed`): Edit leaves the menu for good.
    @Published private(set) var editClosed = false
    /// The person's own replies whose delete the server refused (`409 edit_closed`): "The team has
    /// replied, so this can't be changed now." under each, and no ⋯.
    @Published private(set) var closedReplyIds: Set<String> = []
    /// The editor's text: at most `PinThread.maxCommentLength` Unicode scalars, as the request
    /// allows (longer text is cut at a character boundary).
    @Published var editText = "" {
        didSet {
            if editText.unicodeScalars.count > PinThread.maxCommentLength {
                editText = Self.capped(editText, max: PinThread.maxCommentLength)
            }
            if editState != .idle { saveUnsentEdit() }
        }
    }

    /// What Delete's confirmation is for.
    enum DeleteTarget: Equatable {
        case feedback
        case reply(String)
    }
    /// "Add to this…": at most `PinThread.maxReplyLength` Unicode scalars, as the request allows
    /// (longer text is cut at a character boundary).
    @Published var replyText = "" {
        didSet {
            if replyText.unicodeScalars.count > PinThread.maxReplyLength {
                replyText = Self.capped(replyText)
            }
            if replyText != oldValue { saveUnsentReply() }
        }
    }

    // MARK: Unsent words

    /// This item's key in `ThreadUnsent`: what is typed here is kept there as it changes, so a
    /// thread that closes (a tap outside, another pin, a swipe, leaving the app) shows it again
    /// when it reopens (`restoreUnsent`). A thread loaded ahead and never shown writes nothing.
    var unsentKey: String { ThreadUnsent.feedbackKey(pin.id) }
    private var isRestoring = false
    /// iOS's background time for a reply, a save or a delete in flight, so leaving the app doesn't
    /// cut it short (tests give a fake).
    static var backgroundTasks: OutboxBackgroundTasks = UIKitBackgroundTasks()

    /// The host shows this thread: the words kept for its item come back (the reply's text and
    /// images, the editor's text, and the last failure's line, so "Try again" sends the same
    /// reply under the same key).
    @_optimize(size)
    func restoreUnsent() {
        guard !isCancelled, let entry = ThreadUnsent.shared.entry(unsentKey) else { return }
        isRestoring = true
        defer { isRestoring = false }
        if replyText.isEmpty { replyText = entry.replyText }
        if replyImages.isEmpty { appendImages(entry.replyImages) }
        if entry.replyFailed, replyState == .idle { replyState = .failed }
        if entry.replySending, replyState == .idle {
            // Sent from an earlier card and still on its way: shown sending (never as unsent, so
            // it can't go twice), and this card hears how it ends.
            replyState = .sending
            let sentText = entry.replyKeyText
            ThreadUnsent.shared.watchReply(unsentKey, owner: self) { [weak self] reply in
                self?.earlierReplyEnded(reply, sentText: sentText)
            }
        }
        if let text = entry.editText, editState == .idle {
            editText = text
            editState = entry.editFailed ? .failed : .editing
        }
        if let id = entry.failedReplyDelete, failedReplyId == nil { failedReplyId = id }
        if entry.feedbackDeleteFailed, ownActionState == .idle { ownActionState = .failed(.delete) }
    }

    /// A reply sent from an earlier card of this item ended while this one shows: in, it joins the
    /// thread and the field empties (unless other words were typed since); else "Try again" shows.
    @_optimize(size)
    private func earlierReplyEnded(_ reply: PinReply?, sentText: String) {
        guard !isCancelled, !isClosed, replyState == .sending, replyTask == nil else { return }
        guard var reply else {
            replyState = .failed
            return
        }
        reply.isNew = false
        reply.images = Array(reply.images.prefix(PinThread.maxImages))
        if var loaded = thread, !loaded.replies.contains(where: { $0.id == reply.id }) {
            loaded.replies.append(reply)
            if loaded.replies.count > PinThread.maxReplies {
                loaded.replies.removeFirst(loaded.replies.count - PinThread.maxReplies)
            }
            thread = loaded
        }
        if Self.capped(replyText.trimmingCharacters(in: .whitespacesAndNewlines)) == sentText {
            replyText = ""
            replyImages = []
        }
        replyState = .idle
    }

    @_optimize(size)
    private func saveUnsentReply() {
        // A closed card never writes: the item's words are the open card's now.
        guard !isRestoring, !isCancelled, !isClosed else { return }
        let text = replyText
        let images = replyImages.map(\.data)
        ThreadUnsent.shared.update(unsentKey) {
            $0.replyText = text
            $0.replyImages = images
        }
    }

    @_optimize(size)
    private func saveUnsentEdit() {
        guard !isRestoring, !isCancelled, !isClosed else { return }
        let text: String? = editState == .idle ? nil : editText
        ThreadUnsent.shared.update(unsentKey) {
            $0.editText = text
            if text == nil { $0.editFailed = false }
        }
    }

    /// A send of this item's starts: its answer is awaited (kept past feedback's close), under
    /// iOS's background time. Returns the generation it started in.
    @_optimize(size)
    private func unsentSendStarted(_ change: (inout ThreadUnsent.Entry) -> Void = { _ in }) -> Int {
        ThreadUnsent.shared.update(unsentKey) {
            $0.inFlight += 1
            change(&$0)
        }
        return ThreadUnsent.shared.generation
    }

    /// A send's answer came: `change` applies (unless a reset came since), and a failure the person
    /// can no longer see in this thread (it closed, or feedback did) is said in the notice.
    @_optimize(size)
    private func unsentSendEnded(_ started: Int, failure: APIFailure?, notice: ThreadUnsent.Failure,
                                 _ change: (inout ThreadUnsent.Entry) -> Void) {
        let store = ThreadUnsent.shared
        guard started == store.generation else { return PinsViewLog.debug("thread: a send ended after a reset") }
        store.update(unsentKey) {
            $0.inFlight = max(0, $0.inFlight - 1)
            change(&$0)
        }
        // A reset or a switch cut it short, or the feature went off: nothing to say.
        guard let failure, ThreadUnsent.isTold(failure), isClosed || isCancelled else { return }
        if notice == .reply { store.replyFailedUnseen(unsentKey, own: pin.mine) }
        store.notice(notice)
    }

    /// The longest run of whole characters from the start of `text` with at most `max` Unicode
    /// scalars (the request builder's limit: `PinThread.maxReplyLength` for a reply).
    nonisolated static func capped(_ text: String, max: Int = PinThread.maxReplyLength) -> String {
        guard text.unicodeScalars.count > max else { return text }
        var scalars = 0
        var end = text.startIndex
        for index in text.indices {
            let next = text[index].unicodeScalars.count
            guard scalars + next <= max else { break }
            scalars += next
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    /// The clock for "2 days ago" (tests set it).
    var now: () -> Date = Date.init

    private let client: PinsClient?
    private var loadTask: Task<Void, Never>?
    private var upvoteTask: Task<Void, Never>?
    private var replyTask: Task<Void, Never>?
    private var reactionTasks: [PinReactionKey: Task<Void, Never>] = [:]
    private var replyReactionTasks: [ReplyReactionKey: Task<Void, Never>] = [:]
    private var ownActionTask: Task<Void, Never>?
    private var replyDeleteTask: Task<Void, Never>?
    private var editTask: Task<Void, Never>?
    private var nextImageId = 0
    /// The reactions and the upvote changed while the thread was loading (they work from the first
    /// frame): the server took them after the thread's answer may have been read, so that answer
    /// leaves them as they are.
    private var reactionsChangedDuringLoad: Set<PinReactionKey> = []
    private var upvoteChangedDuringLoad = false
    private var isCancelled = false
    /// The popover closed: nothing new starts, but an upvote or reply already sent still lands.
    private(set) var isClosed = false

    init(pin: PinSummary, statuses: [PinStatus], client: PinsClient?) {
        self.pin = pin
        self.statuses = statuses
        self.client = client
        upvotes = max(0, pin.upvotes)
        upvoted = pin.upvoted
        reactionStates = ReactionTally(pin.reactions)
    }

    /// The running app's version, for the fix's update line (tests set it).
    var runningVersion: String? = AppVersion.running
    /// `updateNudgeShown` was counted for this open.
    private(set) var updateNudgeCounted = false
    /// The most different emoji on one comment (the server's limit; 👍 counts like any other, on
    /// the feedback too, and the upvotes never do).
    static let maxDifferentEmoji = 20

    // MARK: What the view shows

    /// "App user · 2 days ago · 6.0.3" (the author as the server shows it: "Sam R. · …").
    var header: String {
        PinsStrings.threadHeader(author: authorName, relativeDate: relativeDate, version: thread?.version ?? pin.version)
    }

    /// A long press opens a message's quick reactions: the thread is in, no editor open, and it
    /// can still send.
    var canReactByLongPress: Bool {
        loadState == .loaded && !isEditing && client != nil && !isCancelled && !isClosed
    }

    /// The comment's author role: the thread's, else the pin's (until the thread is in).
    var author: PinAuthor { thread?.author ?? byline?.author ?? (pin.mine ? .you : .tester) }

    /// Who wrote the comment, as the server shows it: the thread's byline, else the pin's; nil
    /// from a server without bylines.
    var byline: PinByline? { thread?.byline ?? pin.byline }

    /// The author's name in the header: `byline.name`, else "You" or "App user".
    var authorName: String { PinsStrings.commentAuthor(author, byline: byline) }

    /// The header after the name: "2 days ago · 6.0.3"; nil when there is neither.
    var headerDetails: String? {
        PinsStrings.threadHeaderDetails(relativeDate: relativeDate, version: thread?.version ?? pin.version)
    }

    /// The thread's date, else the pin list's (so "20 minutes ago" shows from the first frame).
    private var relativeDate: String? {
        guard let date = thread?.createdAt ?? pin.createdAt else { return nil }
        return Self.relativeFormatter.localizedString(for: date, relativeTo: now())
    }

    /// The chip's status, from the config's statuses; nil (no chip) when unknown.
    var status: PinStatus? {
        guard let id = thread?.statusId ?? pin.statusId else { return nil }
        return statuses.first { $0.id == id }
    }

    /// The comment, or the pin's preview until the thread is in: a preview that may have been cut
    /// ends at a whole word with "…", never mid-word.
    var comment: String { thread?.comment ?? PinPreviewText.shown(pin.preview, mayBeCut: pin.previewMayBeCut) }

    var replies: [PinReply] { thread?.replies ?? [] }

    var replyCount: Int { thread.map { $0.replies.count } ?? max(0, pin.replies) }

    var canSendReply: Bool {
        client != nil && replyState != .sending && !isCancelled && !isClosed
            && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// All five reactions in the spec's order, zero counts included, then any other emoji given;
    /// 👍 is an ordinary reaction, apart from the upvotes.
    var reactions: [PinReaction] { reactionStates.list }

    /// The chips under the comment: the reactions given, 👍 among them (the upvote box beside
    /// them shows the upvotes).
    var shownReactions: [PinReaction] { ThreadReactions.chips(reactions) }

    /// A reply's five reactions in the spec's order, zero counts included, then any other emoji
    /// given (👍 is an ordinary reaction there).
    func reactions(forReply replyId: String) -> [PinReaction] {
        (replyReactionStates[replyId] ?? ReactionTally()).list
    }

    /// What `target` is for the reaction events: the feedback, or a reply by who wrote it.
    func eventTarget(_ target: ReactionTarget) -> ReactionEventTarget {
        switch target {
        case .feedback: return .feedback
        case .reply(let id): return ReactionEventTarget(replyBy: replies.first { $0.id == id }?.author ?? .tester)
        }
    }

    /// The quick reactions' + opened the full picker for `target`: `emojiPickerOpened`.
    func fullPickerOpened(for target: ReactionTarget) {
        CommentEvents.emojiPickerOpened(target: eventTarget(target))
    }

    /// The reactions `target`'s message has, as `reactions` and `reactions(forReply:)` list them.
    func reactions(on target: ReactionTarget) -> [PinReaction] {
        switch target {
        case .feedback: return reactions
        case .reply(let id): return reactions(forReply: id)
        }
    }

    /// `keys` with `target`'s state for each (0 and not given for one it hasn't).
    func reactions(_ keys: [PinReactionKey], on target: ReactionTarget) -> [PinReaction] {
        let current = reactions(on: target)
        return keys.map { key in current.first { $0.key == key } ?? PinReaction(key: key) }
    }

    /// The long-press bar's six (👍 ❤️ 😂 🎉 🔥 👏) with `target`'s state.
    func quickReactions(on target: ReactionTarget) -> [PinReaction] {
        reactions(QuickReactions.keys, on: target)
    }

    /// The smiley's picker: the five, 🔥 and 👏, then any other emoji the message has.
    func pickerReactions(on target: ReactionTarget) -> [PinReaction] {
        let others = reactions(on: target).map(\.key).filter { !QuickReactions.pickerKeys.contains($0) }
        return reactions(QuickReactions.pickerKeys + others, on: target)
    }

    /// Toggles `key` on `target`'s message, as its chip does (`from`: where it was picked).
    func toggle(_ key: PinReactionKey, on target: ReactionTarget, from: ReactionFrom? = nil) {
        switch target {
        case .feedback: toggleReaction(key, from: from)
        case .reply(let id): toggleReplyReaction(replyId: id, key: key, from: from)
        }
    }

    // MARK: A fixed item

    /// The item is fixed (the status people see is the project's fixed one): the thread's, else
    /// the pin's until the thread is in.
    var isFixed: Bool { thread?.fixed ?? pin.fixed }

    /// The version the fix shipped in, while fixed.
    var fixedIn: String? {
        guard isFixed else { return nil }
        return thread.map(\.fixedIn) ?? pin.fixedIn
    }

    /// The status chip's words for a fixed item: "Fixed in 6.0.4", or "Fixed" without a version;
    /// nil when it isn't fixed (the config's status shows).
    var fixedChipText: String? {
        guard isFixed else { return nil }
        return fixedIn.map(PinsStrings.fixedIn) ?? PinsStrings.fixed
    }

    /// "You’re on 6.0.3. Update the app to get the fix.": only while fixed in a version the
    /// running app is older than (`FixVersion`); nil otherwise, or when either version can't be
    /// read.
    var updateLine: String? {
        guard let fixedIn, let running = runningVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              FixVersion.isOlder(running, than: fixedIn) else { return nil }
        return PinsStrings.updateForFix(current: String(running.prefix(FixVersion.maxLength)))
    }

    /// The update line came on screen: `updateNudgeShown`, once for this open.
    func updateLineShown() {
        guard !updateNudgeCounted, !isCancelled, updateLine != nil else { return }
        updateNudgeCounted = true
        AnswersEvents.updateNudgeShown()
    }

    /// The chips under a reply: the reactions given.
    func shownReactions(forReply replyId: String) -> [PinReaction] {
        ThreadReactions.chips(reactions(forReply: replyId))
    }

    /// A reply's header after its author: "1 hour ago"; nil without a date.
    func replyDetails(_ reply: PinReply) -> String? {
        reply.createdAt.map { Self.relativeFormatter.localizedString(for: $0, relativeTo: now()) }
    }

    /// The comment's images (the caller's own), at most `PinThread.maxImages`.
    var commentImages: [PinImage] { Array((thread?.images ?? []).prefix(PinThread.maxImages)) }

    /// The attach button can be tapped (an owner's picker, the thread open, nothing sending), even
    /// with no room left: the tap then says so.
    var isAttachButtonEnabled: Bool {
        onPickImages != nil && client != nil && replyState != .sending && !isCancelled && !isClosed
    }

    /// The attach button shows (an owner's picker) and another image fits.
    var canAttachImages: Bool {
        isAttachButtonEnabled && replyImages.count < PinThread.maxImages
    }

    // MARK: The person's own feedback

    /// The comment is the person's own (the thread says so once in; until then, the pin).
    var isMine: Bool { author == .you }

    /// The upvote box's state as drawn: never upvoted on the person's own feedback, even when an
    /// older version recorded an upvote there (its count stays the server's).
    var shownUpvoted: Bool { isMine ? false : upvoted }

    /// The host handles Delete (pin mode).
    var hostManagesOwnFeedback: Bool { onDeleted != nil }

    /// The ⋯ menu offers the person's own actions (Edit, Delete): their own feedback, in
    /// a host that handles them. Never on anyone else's.
    var showsOwnActions: Bool { isMine && hostManagesOwnFeedback && client != nil }

    /// ⋯ on someone else's feedback offers Report and Hide: never on the person's own or the
    /// team's, never on a pin not on the server yet, and only when the server has those routes
    /// and the host shows their sheets.
    var showsModeration: Bool {
        !isMine && author != .team && moderationAllowed && client != nil && !isCancelled && !isClosed
            && onRequestReport != nil && onRequestHide != nil && sent == nil && !InstantPins.isLocal(pin.id)
    }

    /// The author's name for "Hide Sam": a name only when the server gives one (a signed-in or
    /// identified person); nil otherwise ("this person").
    var hideName: String? {
        guard let byline, byline.kind == .identified else { return nil }
        return byline.name
    }

    /// Someone else's ⋯ opened: counted when it offers Report and Hide.
    func othersMenuOpened() {
        guard showsModeration else { return }
        ModerationEvents.emit(.menuShown)
    }

    /// ⋯ › Report: the host's reasons sheet.
    func requestReport() {
        guard showsModeration else { return }
        onRequestReport?(pin)
    }

    /// ⋯ › Hide: the host's confirmation.
    func requestHide() {
        guard showsModeration else { return }
        onRequestHide?(pin, hideName)
    }

    /// ⋯ offers Edit: the thread is in, no editor open, and the team hasn't acted (no team reply,
    /// and no `409 edit_closed` yet: a status the team set shows only through that refusal).
    var canEdit: Bool {
        showsOwnActions && loadState == .loaded && editState == .idle && !editClosed
            && !replies.contains { $0.author == .team }
    }

    /// The editor shows in place of the comment (the reactions, replies and reply field hide).
    var isEditing: Bool { editState != .idle }

    /// The ⋯ card's rows for `menu`: on the feedback Edit (while it can be edited), then Delete; on
    /// a reply, Delete alone; on someone else's feedback Report and Hide, or Close on a server
    /// without them.
    func menuItems(for menu: OwnMenu) -> [OwnMenuCard.Item] {
        switch menu {
        case .feedback:
            return (canEdit ? [.edit] : []) + [.delete]
        case .reply:
            return [.delete]
        case .others:
            return showsModeration ? [.report, .hidePerson(hideName)] : [.close]
        }
    }

    /// Whether `menu`'s card can be used now: someone else's (Close) always; the person's own
    /// while its action can start.
    func isMenuEnabled(_ menu: OwnMenu) -> Bool {
        menu == .others || canStart(menu.target)
    }

    /// Save can be tapped: the editor open with some text, nothing in flight.
    var canSaveEdit: Bool {
        (editState == .editing || editState == .failed) && client != nil && !isCancelled && !isClosed
            && !editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The line under the editor: "Couldn't save. Try again." or the team-has-replied line.
    var editFailure: String? {
        switch editState {
        case .failed: return OwnFeedbackStrings.saveFailed
        case .closed: return OwnFeedbackStrings.editClosed
        default: return nil
        }
    }

    /// Delete can start now (nothing else of the kind in flight, the thread open).
    var canStartOwnAction: Bool {
        showsOwnActions && !isCancelled && !isClosed && !isOwnActionWorking
    }

    var isOwnActionWorking: Bool {
        if case .working = ownActionState { return true }
        return false
    }

    /// The failure line under the comment, if the last Delete failed.
    var ownActionFailure: String? {
        switch ownActionState {
        case .failed(.delete): return OwnFeedbackStrings.deleteFailed
        default: return nil
        }
    }

    /// Whether `reply` gets ⋯ › Delete: the person's own, in a host that handles deletes, while
    /// nothing from the team follows it (the server refuses it then) and no refusal came back.
    func canDelete(_ reply: PinReply) -> Bool {
        reply.author == .you && hostManagesOwnFeedback && client != nil
            && !closedReplyIds.contains(reply.id) && !teamFollows(reply.id)
    }

    /// A team reply comes after the reply `id` in the thread.
    func teamFollows(_ id: String) -> Bool {
        guard let index = replies.firstIndex(where: { $0.id == id }) else { return false }
        return replies[(index + 1)...].contains { $0.author == .team }
    }

    /// ⋯ › Delete (or a reply's): asks first. Nothing is sent until `confirmDelete()`.
    func requestDelete(_ target: DeleteTarget) {
        guard canStart(target) else { return }
        pendingDelete = target
    }

    /// Whether `target`'s Delete can start now. A reply's goes by
    /// the reply alone: the person's own reply on anyone's feedback.
    func canStart(_ target: DeleteTarget) -> Bool {
        switch target {
        case .feedback:
            return canStartOwnAction
        case .reply(let id):
            guard !isCancelled, !isClosed, deletingReplyId == nil,
                  let reply = replies.first(where: { $0.id == id }) else { return false }
            return canDelete(reply)
        }
    }

    /// The alert's Cancel (or its dismissal): nothing is sent.
    func cancelDelete() {
        pendingDelete = nil
    }

    /// The alert's Delete: the request, once.
    func confirmDelete() {
        guard let target = pendingDelete else { return }
        pendingDelete = nil
        switch target {
        case .feedback: deleteFeedback()
        case .reply(let id): deleteReply(id: id)
        }
    }

    /// ⋯ › Edit: the comment becomes the field, holding its text (the view puts the cursor at the
    /// end and the keyboard up).
    func startEdit() {
        guard canEdit, !isCancelled, !isClosed else { return }
        editText = comment
        editState = .editing
        saveUnsentEdit()
    }

    /// The editor's Cancel: back to the comment as it was. Nothing is sent.
    func cancelEdit() {
        guard editState != .saving else { return }
        editState = .idle
        editText = ""
        saveUnsentEdit()
    }

    /// The editor's Save (`PATCH /v1/sdk/feedback/{id}`, as the web SDK sends it): the text
    /// trimmed and cut to 5,000 code points; the same text as before sends nothing and closes
    /// the editor. On success the comment and the pin's preview update and `commentEdited` is
    /// counted; a `409 edit_closed` keeps the text and says the team has replied; any other
    /// failure keeps the editor with "Couldn't save. Try again."
    @_optimize(size)
    func saveEdit() {
        guard canSaveEdit, let client else { return }
        if waitsForLanding({ [weak self] in self?.saveEdit() }) { return }
        let text = Self.capped(editText.trimmingCharacters(in: .whitespacesAndNewlines), max: PinThread.maxCommentLength)
        guard text != comment else { return cancelEdit() }
        editState = .saving
        let id = callId
        let started = unsentSendStarted { $0.editFailed = false }
        let hold = BackgroundHold(Self.backgroundTasks, name: "pintiv.edit")
        // Holds the model until the request ends (see `toggleUpvote`): a result that comes after
        // the popover closed, or after feedback closed, still lands (and a failure is said).
        editTask = Task {
            let result = await client.editFeedback(feedbackId: id, text: text)
            self.applyEdit(result, started: started)
            hold.end()
        }
    }

    /// ⋯ › Delete, once confirmed: for everyone (`DELETE /v1/sdk/feedback/{id}`). On success the
    /// host closes the thread and takes the pin off; on failure the thread stays with "Couldn't
    /// delete. Try again."
    func deleteFeedback() {
        startOwnAction(.delete)
    }

    @_optimize(size)
    private func startOwnAction(_ action: OwnAction) {
        guard canStartOwnAction, let client else { return }
        ownActionState = .working(action)
        // A just-sent pin not on the server yet: Undo during the hold, else withdrawn (the host's).
        if action == .delete, let sent, let deleteSent = onDeleteSent {
            if case .onServer = InstantPins.delete(sent.state, landedId: sent.landedId) {} else {
                return applyOwnAction(deleteSent(sent), .delete)
            }
        }
        let id = callId
        let started = action == .delete ? unsentSendStarted { $0.feedbackDeleteFailed = false } : nil
        let hold = action == .delete ? BackgroundHold(Self.backgroundTasks, name: "pintiv.delete") : nil
        // Holds the model until the request ends (see `toggleUpvote`): a result that comes after
        // the popover closed still takes the pin off (a delete's failure after feedback closed is said).
        ownActionTask = Task {
            let result = await client.deleteFeedback(feedbackId: id)
            if let started {
                self.unsentSendEnded(started, failure: result.failureValue, notice: .delete) {
                    $0.feedbackDeleteFailed = result.failureValue.map { ThreadUnsent.isTold($0) && $0 != .editClosed } ?? false
                }
            }
            hold?.end()
            guard !Task.isCancelled else { return }
            self.applyOwnAction(result, action)
        }
    }

    /// A reply's ⋯ › Delete, once confirmed (`DELETE /v1/sdk/feedback/{id}/replies/{replyId}`):
    /// the reply leaves the thread on success; on failure it stays with "Couldn't delete. Try
    /// again." under it. One at a time.
    @_optimize(size)
    func deleteReply(id replyId: String) {
        guard let client, !isCancelled, !isClosed, deletingReplyId == nil,
              let reply = replies.first(where: { $0.id == replyId }), canDelete(reply) else { return }
        deletingReplyId = replyId
        failedReplyId = nil
        let id = callId
        let started = unsentSendStarted { $0.failedReplyDelete = nil }
        let hold = BackgroundHold(Self.backgroundTasks, name: "pintiv.delete")
        // Holds the model until the request ends: one that fails after the thread or feedback
        // closed is said (the person thinks the reply is gone).
        replyDeleteTask = Task {
            let result = await client.deleteReply(feedbackId: id, replyId: replyId)
            let failure = result.failureValue
            self.unsentSendEnded(started, failure: failure, notice: failure == .editClosed ? .deleteClosed : .delete) {
                $0.failedReplyDelete = failure.map { !ThreadUnsent.isTold($0) || $0 == .editClosed ? nil : replyId } ?? nil
            }
            hold.end()
            guard !Task.isCancelled else { return }
            self.applyReplyDelete(result, replyId: replyId)
        }
    }

    // MARK: Actions

    /// Loads the thread (off the main thread; the result comes back to it). Nothing shows while it
    /// loads. A just-sent pin's is its own words at once, until it lands (then the server's, or its own
    /// words if that fails).
    func load() {
        guard !isCancelled, !isClosed else { return }
        loadTask?.cancel()
        loadState = .loading
        guard let client else {
            loadFailures = max(loadFailures + 1, 2)
            loadState = .failed
            return
        }
        let own = sent?.thread
        let landed = sent?.landedId
        if let own, landed == nil { return applyThread(.success(own)) }
        let id = landed ?? pin.id
        loadTask = Task { [weak self] in
            var result = await client.thread(feedbackId: id)
            if let own, case .failure = result { result = .success(own) }
            guard !Task.isCancelled else { return }
            self?.applyThread(result)
        }
    }

    /// The ID calls go to: the pin's; a just-sent pin's once it landed (until then its local ID, which
    /// the request builder refuses: such a call fails and never leaves the device).
    private var callId: String { sent?.landedId ?? pin.id }

    /// A just-sent pin still on its way: `action` runs once its send ends, even after the card closed
    /// (true: it waits). One that didn't land then fails as with no connection, and says so.
    @inline(never) @_semantics("optimize.sil.specialize.generic.never")
    private func waitsForLanding(_ action: @escaping () -> Void) -> Bool {
        guard let sent, sent.landedId == nil, sent.state == .holding || sent.state == .sending else { return false }
        sent.whenLanded { [weak self] _ in
            guard let self, !self.isCancelled else { return }
            let closed = isClosed
            isClosed = false
            action()
            isClosed = closed
        }
        return true
    }

    /// The person acted on the thread (a reaction, the upvote, the reply field or Send): after a first
    /// failed load, it's tried again once, quietly.
    func personActed() {
        guard loadState == .failed, !InstantPins.showsLoadFailure(failures: loadFailures), loadTask == nil else { return }
        load()
    }

    /// "Couldn't load this thread." shows (from the second failure in a row).
    var showsLoadFailure: Bool { loadState == .failed && InstantPins.showsLoadFailure(failures: loadFailures) }

    /// VoiceOver still hears that the thread is loading, when it takes longer than a moment (the
    /// host calls it as the thread shows).
    func announceLoadingIfSlow() {
        guard loadState == .loading, UIAccessibility.isVoiceOverRunning || Self.announcesLoadingForTests else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + InstantPins.spokenLoadingAfter) { [weak self] in
            if self?.loadState == .loading, self?.isClosed == false { PintivAccessibility.announce(PinsStrings.loading) }
        }
    }

    /// Tests: the slow load's announcement without VoiceOver running.
    static var announcesLoadingForTests = false

    /// The popover closed: the thread's load is dropped, but an upvote or reply already sent
    /// finishes and still reports (`onPinChanged`, `onReplySent`, `onUpvoteToggled`), so the pin
    /// list keeps its counts. Nothing new starts.
    func close() {
        isClosed = true
        loadTask?.cancel()
        loadTask = nil
    }

    /// The session ended: the load, the upvote and the reactions still running are dropped, and
    /// nothing reports to the host any more. A reply, a save or a delete already sent finishes
    /// (in iOS's background time): its words are kept until the server has them, and a failure is
    /// said in the notice (`ThreadUnsent`). A reset or a switch cancels those in the network.
    @_optimize(size)
    func cancel() {
        isCancelled = true
        loadTask?.cancel()
        upvoteTask?.cancel()
        reactionTasks.values.forEach { $0.cancel() }
        replyReactionTasks.values.forEach { $0.cancel() }
        loadTask = nil
        upvoteTask = nil
        reactionTasks = [:]
        replyReactionTasks = [:]
    }

    /// The upvote box, the only way to the upvote: flips at once, and goes back if the server
    /// says no. One at a time: a tap while one is in flight is ignored.
    func toggleUpvote(from source: UpvoteSource = .box) {
        // The person's own feedback: the box only shows the count, so nothing happens.
        guard !isMine else { return }
        personActed()
        guard !isCancelled, !isClosed, !isTogglingUpvote, let client else { return }
        if waitsForLanding({ [weak self] in self?.toggleUpvote(from: source) }) { return }
        let before = (upvotes, upvoted)
        let on = !upvoted
        upvoted = on
        upvotes = max(0, upvotes + (on ? 1 : -1))
        isTogglingUpvote = true
        if loadState != .loaded { upvoteChangedDuringLoad = true }
        let id = callId
        // Holds the model until the request ends (bounded by its timeout), so a result that
        // comes after the popover closed still reaches the pin list.
        upvoteTask = Task {
            let result = await client.setUpvote(feedbackId: id, on: on)
            guard !Task.isCancelled else { return }
            self.applyUpvote(result, on: on, before: before, source: source)
        }
    }

    /// A reaction chip or the picker: flips at once and goes back if the server says no; one
    /// request at a time per reaction. 👍 is an ordinary reaction, sent to the reactions route like
    /// any other: it never upvotes.
    func toggleReaction(_ key: PinReactionKey, from: ReactionFrom? = nil) {
        personActed()
        guard !isCancelled, !isClosed, !togglingReactions.contains(key), let client else { return }
        if waitsForLanding({ [weak self] in self?.toggleReaction(key, from: from) }) { return }
        let before = reactionStates[key] ?? PinReaction(key: key)
        let on = !before.reacted
        // A 21st different emoji: the server would refuse it.
        if on, before.count == 0, reactionStates.givenCount() >= Self.maxDifferentEmoji { return }
        reactionStates[key] = PinReaction(key: key, count: max(0, before.count + (on ? 1 : -1)), reacted: on)
        togglingReactions.insert(key)
        if loadState != .loaded { reactionsChangedDuringLoad.insert(key) }
        let id = callId
        // Holds the model until the request ends (see `toggleUpvote`).
        reactionTasks[key] = Task {
            let result = await client.setReaction(feedbackId: id, reaction: key, on: on, from: from?.rawValue)
            guard !Task.isCancelled else { return }
            self.applyReaction(result, key: key, on: on, before: before, from: from)
        }
    }

    /// A reply's chip or its picker: flips at once and goes back if the server says no; one
    /// request at a time per reply and reaction. 👍 is an ordinary reaction on a reply.
    func toggleReplyReaction(replyId: String, key: PinReactionKey, from: ReactionFrom? = nil) {
        personActed()
        let toggle = ReplyReactionKey(replyId: replyId, key: key)
        guard !isCancelled, !isClosed, !togglingReplyReactions.contains(toggle), let client,
              let reply = replies.first(where: { $0.id == replyId }) else { return }
        // The event's `target`, taken now: the reply may be gone when the answer comes.
        let target = ReactionEventTarget(replyBy: reply.author)
        let before = replyReactionStates[replyId]?[key] ?? PinReaction(key: key)
        let on = !before.reacted
        if on, before.count == 0,
           (replyReactionStates[replyId]?.givenCount() ?? 0) >= Self.maxDifferentEmoji { return }
        replyReactionStates[replyId, default: ReactionTally()][key] = PinReaction(key: key, count: max(0, before.count + (on ? 1 : -1)),
                                                                                  reacted: on)
        togglingReplyReactions.insert(toggle)
        let id = callId
        // Holds the model until the request ends (see `toggleUpvote`).
        replyReactionTasks[toggle] = Task {
            let result = await client.setReplyReaction(feedbackId: id, replyId: replyId, reaction: key, on: on,
                                                       from: from?.rawValue)
            guard !Task.isCancelled else { return }
            self.applyReplyReaction(result, toggle: toggle, on: on, before: before, target: target, from: from)
        }
    }

    /// The attach button: asks the owner's picker for as many images as still fit. With no room
    /// left the picker isn't asked: the limit is counted and announced.
    func pickImages() {
        guard isAttachButtonEnabled, let pick = onPickImages else { return }
        guard replyImages.count < PinThread.maxImages else {
            CommentEvents.imageLimitReached()
            PintivAccessibility.announce(PinsStrings.imageLimit)
            return
        }
        pick(PinThread.maxImages - replyImages.count) { [weak self] picked in
            Task { @MainActor in self?.attach(picked) }
        }
    }

    /// Adds picked images to the reply: empty and over-limit ones are left out, and only as many
    /// as fit. Their previews are decoded off the main thread.
    func attach(_ picked: [Data]) {
        guard !isCancelled, !isClosed, replyState != .sending else { return }
        let room = max(0, PinThread.maxImages - replyImages.count)
        let usable = picked.filter { !$0.isEmpty && $0.count <= Self.maxImageBytes }
        let fitting = usable.prefix(room)
        if usable.count > room { CommentEvents.imageLimitReached() }
        CommentEvents.imagesAttached(count: fitting.count)
        appendImages(Array(fitting))
        if fitting.count < picked.count { PinsViewLog.debug("picked images left out") }
    }

    /// Adds images to the reply (at most `PinThread.maxImages` in all), their previews decoded off
    /// the main thread.
    @_optimize(size)
    private func appendImages(_ images: [Data]) {
        for data in images.prefix(max(0, PinThread.maxImages - replyImages.count)) {
            nextImageId += 1
            let id = nextImageId
            replyImages.append(AttachedImage(id: id, data: data))
            Task { [weak self] in
                let preview = await Task.detached(priority: .utility) {
                    MyFeedbackThumbnails.decode(data, maxPixelSize: MyFeedbackThumbnails.pinImagePixels,
                                                maxBytes: PinThreadModel.maxImageBytes)
                }.value
                guard let self, let index = self.replyImages.firstIndex(where: { $0.id == id }) else { return }
                self.replyImages[index].preview = preview
            }
        }
        if !images.isEmpty { saveUnsentReply() }
    }

    /// The remove badge on an attached image.
    func removeImage(id: Int) {
        guard replyState != .sending, replyImages.contains(where: { $0.id == id }) else { return }
        replyImages.removeAll { $0.id == id }
        saveUnsentReply()
        CommentEvents.imageRemoved()
    }

    /// The reply field's Send: the field shows from the first frame, but Send waits for the thread
    /// (its answer would otherwise race the new reply).
    var canSendReplyFromField: Bool { loadState == .loaded && canSendReply }

    /// The field's Send and its keyboard's Send key: nothing until the thread is in.
    func sendReplyFromField() {
        // The keyboard's Send counts as a touch: after a quiet first failure the load tries again.
        personActed()
        guard canSendReplyFromField else { return }
        sendReply()
    }

    /// Sends the reply with its images (also the retry after a failure).
    @_optimize(size)
    func sendReply() {
        personActed()
        guard canSendReply, let client else { return }
        if waitsForLanding({ [weak self] in self?.sendReply() }) { return }
        // Trimmed, then cut to the request's limit in Unicode scalars, so it never fails for length.
        let text = Self.capped(replyText.trimmingCharacters(in: .whitespacesAndNewlines))
        let images = replyImages.map(\.data)
        // The key made at the first Send of these words; a retry of the same words sends it again,
        // so a reply whose answer was lost is posted once.
        let idempotencyKey = ThreadUnsent.shared.replyKey(unsentKey, text: text, images: images)
        replyState = .sending
        imagesRefused = false
        let id = callId
        let started = unsentSendStarted {
            $0.replyFailed = false
            $0.replySending = true
        }
        let hold = BackgroundHold(Self.backgroundTasks, name: "pintiv.reply")
        // Holds the model until the request ends (see `toggleUpvote`), also after the thread or
        // feedback closed: the words stay until the server has them, and a failure is said.
        replyTask = Task {
            let result = await client.reply(feedbackId: id, text: text, images: images, idempotencyKey: idempotencyKey)
            self.applyReply(result, sentImages: !images.isEmpty, started: started, key: idempotencyKey, text: text)
            hold.end()
        }
    }

    // MARK: Results (main thread)

    /// Its card opens again a moment after it closed (a step back to it): it shows its thread as
    /// loaded then, whole at once. False: it can't (dropped, or never loaded).
    func reopen() -> Bool {
        guard !isCancelled, isClosed, loadState == .loaded else { return false }
        isClosed = false
        return true
    }

    private func applyThread(_ result: Result<PinThread, APIFailure>) {
        guard !isCancelled else { return }
        loadTask = nil
        switch result {
        case .success(var loaded):
            if loaded.replies.count > PinThread.maxReplies {
                loaded.replies = Array(loaded.replies.suffix(PinThread.maxReplies))
            }
            loaded.images = Array(loaded.images.prefix(PinThread.maxImages))
            // An upvote or reaction given while the thread loaded keeps its own answer's state (the
            // thread's may predate it).
            if !isTogglingUpvote && !upvoteChangedDuringLoad {
                upvotes = max(0, loaded.upvotes)
                upvoted = loaded.upvoted
            } else {
                loaded.upvotes = upvotes
                loaded.upvoted = upvoted
            }
            thread = loaded
            // Without a list (an older server) the pin's reactions stay.
            mergeReactions(loaded.reactions, complete: !loaded.reactions.isEmpty, keeping: reactionsChangedDuringLoad)
            reactionsChangedDuringLoad = []
            upvoteChangedDuringLoad = false
            mergeReplyReactions(loaded.replies)
            loadFailures = 0
            loadState = .loaded
            onLoadEnded?(true)
        case .failure:
            loadFailures += 1
            loadState = .failed
            PinsViewLog.debug("thread load failed")
            onLoadEnded?(false)
        }
    }

    private func applyUpvote(_ result: Result<UpvoteState, APIFailure>, on: Bool, before: (Int, Bool),
                             source: UpvoteSource) {
        guard !isCancelled else { return }
        upvoteTask = nil
        isTogglingUpvote = false
        switch result {
        case .success(let state):
            upvotes = max(0, state.upvotes)
            upvoted = state.upvoted
            thread?.upvotes = upvotes
            thread?.upvoted = upvoted
            onPinChanged?(.upvote(id: pin.id, upvotes: upvotes, upvoted: upvoted))
            // The upvote's event is the owner's `pinUpvoted`/`pinUnupvoted` (with `from`), never
            // a reaction event.
            onUpvoteToggled?(on, source)
        case .failure:
            upvotes = before.0
            upvoted = before.1
            thread?.upvotes = upvotes
            thread?.upvoted = upvoted
            // A reaction that finished meanwhile gave the pin list this upvote's optimistic
            // values: the list goes back too.
            onPinChanged?(.upvote(id: pin.id, upvotes: upvotes, upvoted: upvoted))
            PinsViewLog.debug("upvote failed")
        }
    }

    /// The server's reactions, except those still in flight (their optimistic state stays).
    /// `complete`: the answer lists every emoji given (the thread's, or an emoji call's), so one
    /// it leaves out has none now; the older answer to an old key lists the five only, and the other
    /// emoji stay as they were.
    /// `keeping`: more keys whose state stays (changed while the thread loaded).
    private func mergeReactions(_ answer: [PinReaction], complete: Bool, keeping: Set<PinReactionKey> = []) {
        let kept = togglingReactions.union(keeping)
        if complete {
            let listed = Set(answer.map(\.key))
            for key in reactionStates.keys where !listed.contains(key) && !kept.contains(key) {
                reactionStates[key] = key.isLegacy ? PinReaction(key: key) : nil
            }
        }
        for reaction in answer where !kept.contains(reaction.key) {
            reactionStates[reaction.key] = PinReaction(key: reaction.key, count: max(0, reaction.count),
                                                       reacted: reaction.reacted)
        }
    }

    /// A reply's reactions from an answer (`reactions`, every emoji given), except those still in
    /// flight on it (their optimistic state stays).
    private func replyTally(_ replyId: String, _ reactions: [PinReaction]) -> ReactionTally {
        var tally = ReactionTally(reactions)
        for toggle in togglingReplyReactions where toggle.replyId == replyId {
            tally[toggle.key] = replyReactionStates[replyId]?[toggle.key]
        }
        return tally
    }

    /// The thread's replies' reactions: only those replies' (others are dropped), except the
    /// reactions still in flight (their optimistic state stays).
    private func mergeReplyReactions(_ loaded: [PinReply]) {
        var states: [String: ReactionTally] = [:]
        for reply in loaded {
            let tally = replyTally(reply.id, reply.reactions)
            if !tally.isEmpty { states[reply.id] = tally }
        }
        replyReactionStates = states
    }

    private func applyReplyReaction(_ result: Result<ReplyReactionState, APIFailure>, toggle: ReplyReactionKey,
                                    on: Bool, before: PinReaction, target: ReactionEventTarget, from: ReactionFrom?) {
        guard !isCancelled else { return }
        replyReactionTasks[toggle] = nil
        togglingReplyReactions.remove(toggle)
        switch result {
        case .success(let state):
            // The reply's reactions now; those still in flight keep their optimistic state.
            let tally = replyTally(toggle.replyId, state.reactions)
            // A reply deleted meanwhile keeps nothing.
            if replies.contains(where: { $0.id == toggle.replyId }) { replyReactionStates[toggle.replyId] = tally }
            CommentEvents.reaction(toggle.key, on: on, target: target, from: from)
        case .failure:
            if replies.contains(where: { $0.id == toggle.replyId }) {
                replyReactionStates[toggle.replyId, default: ReactionTally()][toggle.key] = before
            }
            PinsViewLog.debug("reply reaction failed")
        }
    }

    private func applyReaction(_ result: Result<ReactionState, APIFailure>, key: PinReactionKey, on: Bool,
                               before: PinReaction, from: ReactionFrom?) {
        guard !isCancelled else { return }
        reactionTasks[key] = nil
        togglingReactions.remove(key)
        switch result {
        case .success(let state):
            // An emoji call's answer lists every emoji given; an old key's, the five only.
            mergeReactions(state.reactions, complete: !key.isLegacy)
            if !isTogglingUpvote {
                upvotes = max(0, state.upvotes)
                upvoted = state.upvoted
            }
            thread?.upvotes = upvotes
            thread?.upvoted = upvoted
            thread?.reactions = reactions
            onPinChanged?(.reactions(id: pin.id, reactions: reactions, upvotes: upvotes, upvoted: upvoted))
            CommentEvents.reaction(key, on: on, target: .feedback, from: from)
            onReactionToggled?(key, on)
        case .failure:
            reactionStates[key] = before
            // The list may hold this reaction's optimistic state (another reaction's answer
            // carried it): it rolls back too.
            thread?.reactions = reactions
            onPinChanged?(.reactions(id: pin.id, reactions: reactions, upvotes: upvotes, upvoted: upvoted))
            PinsViewLog.debug("reaction failed")
        }
    }

    @_optimize(size)
    private func applyReply(_ result: Result<PinReply, APIFailure>, sentImages: Bool = false, started: Int,
                            key: String, text: String) {
        let failure = result.failureValue
        unsentSendEnded(started, failure: failure, notice: .reply) {
            $0.replySending = false
            // Words typed since in a reopened card, under another key, are theirs: kept.
            guard $0.replyKey == key else { return }
            if failure == nil {
                // The server has it: the words it took, the images and the key go.
                if Self.capped($0.replyText.trimmingCharacters(in: .whitespacesAndNewlines)) == text {
                    $0.replyText = ""
                    $0.replyImages = []
                }
                $0.replyKey = nil
                $0.replyKeyText = ""
                $0.replyKeyImages = []
                $0.replyFailed = false
            } else if ThreadUnsent.isTold(failure ?? .cancelled) {
                $0.replyFailed = true
            }
        }
        if started == ThreadUnsent.shared.generation, failure.map(ThreadUnsent.isTold) ?? true {
            ThreadUnsent.shared.replyEnded(unsentKey, from: self, reply: result.successValue)
        }
        guard !isCancelled else { return }
        replyTask = nil
        switch result {
        case .success(var reply):
            reply.images = Array(reply.images.prefix(PinThread.maxImages))
            // The person's own reply is never New (New comes from the thread's answer alone).
            reply.isNew = false
            imagesRefused = sentImages && reply.imagesRefused != nil
            replyImages = []
            // A retry the server answered with the reply it made already (the same key): once.
            if var loaded = thread, !loaded.replies.contains(where: { $0.id == reply.id }) {
                loaded.replies.append(reply)
                if loaded.replies.count > PinThread.maxReplies {
                    loaded.replies.removeFirst(loaded.replies.count - PinThread.maxReplies)
                }
                thread = loaded
            }
            replyText = ""
            replyState = .idle
            onReplySent?()
            onPinChanged?(.replied(id: pin.id, threadCount: thread?.replies.count))
        case .failure:
            replyState = .failed
            PinsViewLog.debug("reply failed")
        }
    }

    private func applyOwnAction(_ result: Result<Void, APIFailure>, _ action: OwnAction) {
        guard !isCancelled else { return }
        ownActionTask = nil
        switch result {
        case .success:
            ownActionState = .idle
            // A just-sent pin's Delete during Undo's seconds is Undo (`commentUndone`, counted by the host).
            if sent?.deleteCountsAsDeleted ?? true { CommentEvents.deleted() }
            if sent?.state != .deleted { sent?.markDeleted() }
            PintivAccessibility.announce(OwnFeedbackStrings.deletedAnnouncement)
            onDeleted?(pin)
        case .failure:
            ownActionState = .failed(action)
            PintivAccessibility.announce(OwnFeedbackStrings.deleteFailed)
            PinsViewLog.debug("own feedback action failed")
        }
    }

    private func applyReplyDelete(_ result: Result<Void, APIFailure>, replyId: String) {
        guard !isCancelled else { return }
        replyDeleteTask = nil
        deletingReplyId = nil
        switch result {
        case .success:
            failedReplyId = nil
            let before = thread?.replies.count
            thread?.replies.removeAll { $0.id == replyId }
            replyReactionStates[replyId] = nil
            CommentEvents.deleted()
            PintivAccessibility.announce(OwnFeedbackStrings.deletedAnnouncement)
            if before != thread?.replies.count { onPinChanged?(.replyRemoved(id: pin.id)) }
        case .failure(.editClosed):
            // The team has acted since: that reply keeps its line and loses its ⋯.
            if failedReplyId == replyId { failedReplyId = nil }
            closedReplyIds.insert(replyId)
            PintivAccessibility.announce(OwnFeedbackStrings.replyEditClosed)
            PinsViewLog.debug("reply delete refused: edit closed")
        case .failure:
            failedReplyId = replyId
            PintivAccessibility.announce(OwnFeedbackStrings.deleteFailed)
            PinsViewLog.debug("reply delete failed")
        }
    }

    @_optimize(size)
    private func applyEdit(_ result: Result<FeedbackEdited, APIFailure>, started: Int) {
        let failure = result.failureValue
        unsentSendEnded(started, failure: failure, notice: failure == .editClosed ? .editClosed : .edit) {
            if failure == nil || failure == .editClosed {
                // In, or refused for good (the team has acted): nothing left to send.
                $0.editText = nil
                $0.editFailed = false
            } else if ThreadUnsent.isTold(failure ?? .cancelled) {
                $0.editFailed = true
            }
        }
        guard !isCancelled else { return }
        editTask = nil
        switch result {
        case .success(let edited):
            let editedAt = edited.editedAt ?? now()
            thread?.comment = edited.comment
            thread?.editedAt = editedAt
            sent?.comment = edited.comment
            editState = .idle
            editText = ""
            CommentEvents.edited()
            onPinChanged?(.edited(id: pin.id, comment: edited.comment, editedAt: editedAt))
            PintivAccessibility.announce(OwnFeedbackStrings.savedAnnouncement)
        case .failure(.editClosed):
            // The text stays in the field; Edit leaves the menu.
            editClosed = true
            editState = .closed
            PintivAccessibility.announce(OwnFeedbackStrings.editClosed)
            PinsViewLog.debug("edit refused: edit closed")
        case .failure:
            editState = .failed
            PintivAccessibility.announce(OwnFeedbackStrings.saveFailed)
            PinsViewLog.debug("edit failed")
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        return formatter
    }()
}

/// Debug-only logging for the pins views: fixed messages only, never user content.
enum PinsViewLog {
    static func debug(_ message: StaticString) {
        #if DEBUG
        print("[pintiv] \(message)")
        #endif
    }
}

// MARK: The view

/// The thread's card. Usable anywhere SwiftUI is: pin mode's popover and My
/// feedback.
struct PinThreadView: View {
    @ObservedObject var model: PinThreadModel
    /// Set again when a fresh config changes the Branding while the thread shows.
    var theme: PintivTheme
    /// The popover's natural height changed.
    var onHeightChange: (CGFloat) -> Void = { _ in }
    /// The × button and the ⋯ menu's "Close". Nil: neither shows.
    var onClose: (() -> Void)?
    /// A swipe left (1) or right (-1) on the card, or VoiceOver's "Next pin" and "Previous pin".
    /// Nil: no swipe and no such actions.
    var onStep: ((Int) -> Void)?

    /// The frame's popover width; the host gives less on a narrow screen.
    static let preferredWidth: CGFloat = 356
    static let cornerRadius: CGFloat = 18
    /// The shortest horizontal swipe that steps, in points.
    static let swipeDistance: CGFloat = 60

    /// The message whose reaction picker is open, if any (one at a time).
    @State private var pickerFor: ReactionTarget?
    /// The message whose long-press bar is open, if any.
    @State private var quickFor: ReactionTarget?
    /// The bar's size as laid out; zero until measured.
    @State private var quickBarSize: CGSize = .zero
    /// The message whose full emoji picker (the bar's +) is open, if any.
    @State private var fullPickerFor: ReactionTarget?
    /// The card's padding.
    static let contentPadding: CGFloat = 14
    /// Between the messages and the reply field (the messages' own spacing).
    static let replyFieldGap: CGFloat = 10

    /// The reply field shows (under the messages): while the thread loads, once it's in and after a
    /// failed load (with what was typed kept), never while the feedback is being edited.
    private var showsReplyField: Bool {
        switch model.loadState {
        case .loading, .loaded: return !model.isEditing
        case .failed: return true
        }
    }
    /// The ⋯ menu card that is open, if any.
    @State private var openMenu: OwnMenu?
    /// The open card's size as laid out (it grows with the text size); zero until measured.
    @State private var menuSize: CGSize = .zero
    /// The reply field has the keyboard.
    @FocusState private var replyFocused: Bool
    /// Until when focus handed to the reply field is taken back: a ⋯ menu just opened or closed
    /// (the system may give the only text field the focus as a menu comes or goes). Only a tap on
    /// the field puts the keyboard up.
    @State private var replyFocusHeldUntil = Date.distantPast
    typealias DeleteTarget = PinThreadModel.DeleteTarget

    /// The step a drag asks for: 1 (to the left), -1 (to the right), or nil when it is short or
    /// mostly vertical (the card's own scroll).
    static func swipeStep(_ translation: CGSize) -> Int? {
        let horizontal = abs(translation.width)
        guard horizontal >= swipeDistance, horizontal > 2 * abs(translation.height) else { return nil }
        return translation.width < 0 ? 1 : -1
    }

    /// Whether a sideways swipe steps to another pin: not while the reply field has the keyboard,
    /// nor while the comment is being edited.
    static func takesSwipe(replyFocused: Bool, editing: Bool) -> Bool { !replyFocused && !editing }

    var body: some View {
        // The messages scroll; the reply field stays whole under them, with its padding, however
        // short the card is.
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                content
                    .padding(EdgeInsets(top: Self.contentPadding, leading: Self.contentPadding,
                                        bottom: showsReplyField ? 0 : Self.contentPadding, trailing: Self.contentPadding))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: PinThreadHeightKey.self, value: CGSize(width: geometry.size.height, height: 0))
                    })
            }
            if showsReplyField {
                ThreadReplyDock(field: AnyView(PinReplyField(model: model, theme: theme, focus: $replyFocused)))
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
            // Never while a field has the keyboard: a drag in the text moves the cursor, it doesn't
            // step to another pin (and take the words away with this card).
            guard let onStep, Self.takesSwipe(replyFocused: replyFocused, editing: model.isEditing),
                  let step = Self.swipeStep(value.translation) else { return }
            onStep(step)
        }, including: onStep == nil ? .subviews : .all)
        // One report of both parts (the messages' height as `width`, the reply field's as `height`),
        // so the card is never told a part alone.
        .onPreferenceChange(PinThreadHeightKey.self) { parts in onHeightChange(parts.width + parts.height) }
        .background(Color(theme.surface))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlayPreferenceValue(OwnMenuAnchorKey.self) { anchors in ownMenuLayer(anchors) }
        .onPreferenceChange(OwnMenuSizeKey.self) { size in
            if size != menuSize { menuSize = size }
        }
        .overlayPreferenceValue(QuickReactionAnchorKey.self) { anchors in quickBarLayer(anchors) }
        .onPreferenceChange(QuickReactionBarSizeKey.self) { size in
            if size != quickBarSize { quickBarSize = size }
        }
        // The bar closes when its message can't take reactions any more (editing, a reload).
        .onChange(of: model.canReactByLongPress) { can in
            if !can { quickFor = nil }
        }
        .sheet(item: $fullPickerFor) { target in
            EmojiPickerSheet(reacted: Set(model.reactions(on: target).filter(\.reacted).map(\.key)), theme: theme,
                             onPick: { key, from in
                                 fullPickerFor = nil
                                 PintivFailSafe.run(.pins) { model.toggle(key, on: target, from: from) }
                             },
                             onClose: { fullPickerFor = nil })
        }
        // Another card (the feedback's or a reply's) is measured afresh. Opening or closing it
        // never puts the keyboard up.
        .onChange(of: openMenu) { _ in
            menuSize = .zero
            holdReplyFocus()
        }
        .onChange(of: replyFocused) { focused in
            // The reply field taken: after a first failed load, it's tried again, quietly.
            if focused { model.personActed() }
            guard focused, Self.takesReplyFocusBack(menuOpen: openMenu != nil, editing: model.isEditing,
                                                    heldUntil: replyFocusHeldUntil, now: Date()) else { return }
            replyFocused = false
        }
        // Edit's own field is the only one that takes the keyboard then.
        .onChange(of: model.isEditing) { editing in
            if editing { replyFocused = false }
        }
        .shadow(color: Color(red: 8 / 255, green: 10 / 255, blue: 43 / 255).opacity(0.22), radius: 10, x: 0, y: 6)
        .foregroundColor(Color(theme.onSurface))
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PinsStrings.threadLabel)
        .accessibilityIdentifier("pintiv.thread")
        .alert(Text(model.pendingDelete.map(Self.deleteTitle) ?? ""),
               isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.cancelDelete() } }),
               presenting: model.pendingDelete) { _ in
            Button(OwnFeedbackStrings.cancel, role: .cancel) { PintivFailSafe.run(.pins) { model.cancelDelete() } }
            Button(OwnFeedbackStrings.delete, role: .destructive) { PintivFailSafe.run(.pins) { model.confirmDelete() } }
        } message: { target in
            Text(Self.deleteMessage(target))
        }
    }

    /// The open ⋯ menu's card under its ⋯ (above it when there's no room below), over a
    /// clear layer that closes it on a tap outside.
    @ViewBuilder
    private func ownMenuLayer(_ anchors: [OwnMenu: Anchor<CGRect>]) -> some View {
        if let menu = openMenu, let anchor = anchors[menu] {
            GeometryReader { proxy in
                let button = proxy[anchor]
                let items = model.menuItems(for: menu)
                let size = menuSize.height > 0 ? menuSize
                    : OwnMenuCard.size(rows: items.count, plain: items.contains { $0.isPlain })
                let below = button.maxY - 6
                let top = below + size.height <= proxy.size.height - 4 ? below : max(4, button.minY + 6 - size.height)
                let left = min(max(4, button.maxX - 6 - size.width), max(4, proxy.size.width - 4 - size.width))
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { openMenu = nil }
                        .accessibilityHidden(true)
                    OwnMenuCard(items: items, theme: theme,
                                isEnabled: model.isMenuEnabled(menu),
                                isReply: menu.isReply) { item in
                        openMenu = nil
                        PintivFailSafe.run(.pins) { pick(item, in: menu) }
                    }
                    .fixedSize()
                    .background(GeometryReader { card in
                        Color.clear.preference(key: OwnMenuSizeKey.self, value: card.size)
                    })
                    .offset(x: left, y: top)
                    .accessibilityAction(.escape) { openMenu = nil }
                }
            }
        }
    }

    /// The open long-press bar above its message, over a clear layer that closes it on a tap
    /// anywhere else.
    @ViewBuilder
    private func quickBarLayer(_ anchors: [ReactionTarget: Anchor<CGRect>]) -> some View {
        if let target = quickFor, let anchor = anchors[target] {
            GeometryReader { proxy in
                let origin = Self.quickBarOrigin(message: proxy[anchor], bar: quickBarSize, in: proxy.size)
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { quickFor = nil }
                        .accessibilityHidden(true)
                    QuickReactionBar(reactions: model.quickReactions(on: target), theme: theme, onPick: { key in
                        quickFor = nil
                        PintivFailSafe.run(.pins) { model.toggle(key, on: target, from: .longPress) }
                    }, onMore: {
                        quickFor = nil
                        fullPickerFor = target
                        PintivFailSafe.run(.pins) { model.fullPickerOpened(for: target) }
                    })
                    .fixedSize()
                    .background(GeometryReader { bar in
                        Color.clear.preference(key: QuickReactionBarSizeKey.self, value: bar.size)
                    })
                    .offset(x: origin.x, y: origin.y)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { quickFor = nil }
                }
            }
        }
    }

    /// Where the long-press bar's top-left goes: its bottom 8 points over `message`'s top (the
    /// outline's edge), its left 1 point before the message's, kept 4 points inside the card;
    /// under the message when there's no room above. `bar` zero (not measured yet): the
    /// design's 240 × 42.
    static func quickBarOrigin(message: CGRect, bar: CGSize, in card: CGSize) -> CGPoint {
        let size = bar.width > 0 && bar.height > 0 ? bar : CGSize(width: 240, height: 42)
        let above = message.minY - 8 - size.height
        let y = above >= 4 ? above : min(message.maxY + 4, max(4, card.height - 4 - size.height))
        let x = min(max(4, message.minX - 1), max(4, card.width - 4 - size.width))
        return CGPoint(x: x, y: y)
    }

    /// Opens `target`'s long-press bar (the smiley's picker closes).
    private func openQuickReactions(_ target: ReactionTarget) {
        guard model.canReactByLongPress else { return }
        pickerFor = nil
        openMenu = nil
        quickFor = target
        if UIAccessibility.isVoiceOverRunning { PintivAccessibility.announce(PinsStrings.quickReactions) }
    }

    private func pick(_ item: OwnMenuCard.Item, in menu: OwnMenu) {
        switch (item, menu) {
        case (.edit, .feedback): model.startEdit()
        case (.delete, .feedback): model.requestDelete(.feedback)
        case (.delete, .reply(let id)): model.requestDelete(.reply(id))
        case (.close, _): onClose?()
        case (.report, .others): model.requestReport()
        case (.hidePerson, .others): model.requestHide()
        case (.edit, _), (.delete, .others), (.report, _), (.hidePerson, _): break
        }
    }

    /// Whether focus the reply field just got is taken back: a ⋯ menu is open or just opened or
    /// closed, or the editor is open (its own field has the keyboard).
    static func takesReplyFocusBack(menuOpen: Bool, editing: Bool, heldUntil: Date, now: Date) -> Bool {
        menuOpen || editing || now < heldUntil
    }

    /// The keyboard stays down while a ⋯ menu opens or closes: the reply field loses focus, and
    /// focus handed to it in the next moment is taken back.
    private func holdReplyFocus() {
        replyFocusHeldUntil = Date().addingTimeInterval(Self.replyFocusHold)
        if replyFocused { replyFocused = false }
    }

    /// How long after a ⋯ menu opens or closes the reply field can't take focus, in seconds.
    static let replyFocusHold: TimeInterval = 0.6

    /// The system alert's title: "Delete this comment?" or "Delete this reply?".
    static func deleteTitle(_ target: DeleteTarget) -> String {
        target == .feedback ? OwnFeedbackStrings.deleteFeedbackTitle : OwnFeedbackStrings.deleteReplyTitle
    }

    static func deleteMessage(_ target: DeleteTarget) -> String {
        target == .feedback ? OwnFeedbackStrings.deleteFeedbackMessage : OwnFeedbackStrings.deleteReplyMessage
    }


    /// The author's name (as the server shows it), then "2 days ago · 6.0.3".
    private var threadHeader: some View {
        ThreadHeaderText(name: model.authorName, details: model.headerDetails, theme: theme)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.header)
            .accessibilityIdentifier("pintiv.thread.header")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            head
            if let line = model.updateLine {
                FixUpdateLine(text: line, inset: Self.contentPadding) { model.updateLineShown() }
            }
            // The comment, with the upvote box at its right.
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        PinAvatar(author: model.author, byline: model.byline, theme: theme, diameter: 24)
                        threadHeader
                    }
                    if model.isEditing {
                        // Editing: the text becomes the field; its images, reactions
                        // and the upvote box hide until Cancel or Save.
                        ThreadEditField(model: model, theme: theme)
                    } else {
                        HStack(alignment: .messageFirstLine, spacing: 8) {
                            Text(model.comment)
                                .pinsFont(15, .regular, .subheadline)
                                .foregroundColor(Color(theme.onSurface))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .alignmentGuide(.messageFirstLine) { $0[.top] }
                                .modifier(PinStepActions(onStep: onStep))
                                .modifier(QuickReactionPressable(target: .feedback, isEnabled: model.canReactByLongPress,
                                                                 isPressed: quickFor == .feedback, theme: theme,
                                                                 outset: EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 6)) {
                                    openQuickReactions(.feedback)
                                })
                                .accessibilityIdentifier("pintiv.thread.comment")
                                .threadLayoutProbe("pintiv.thread.comment")
                            // The smiley's slot is there from the first frame, held empty while the
                            // chips' row has it, so the text never re-wraps when the thread loads
                            // or a reaction comes or goes.
                            lineEndSlot(.feedback, chips: model.shownReactions)
                        }
                        if !model.commentImages.isEmpty {
                            PinImageRow(images: model.commentImages)
                                .transition(.opacity)
                        }
                        // The reactions the pin list gave, from the first frame (they work before
                        // the thread is in: its answer keeps a reaction still in flight).
                        reactions(.feedback, chips: model.shownReactions,
                                  picker: model.pickerReactions(on: .feedback)) { key in
                            model.toggleReaction(key)
                        }
                    }
                    if let failure = model.ownActionFailure {
                        FailureLine(text: failure, theme: theme, identifier: "pintiv.thread.ownActionFailed")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !model.isEditing {
                    ThreadUpvoteBox(count: model.upvotes, upvoted: model.shownUpvoted, isBusy: model.isTogglingUpvote,
                                    isInteractive: !model.isMine, theme: theme) { model.toggleUpvote(from: .box) }
                }
            }
            switch model.loadState {
            case .loading where model.isEditing:
                EmptyView()
            case .failed where model.showsLoadFailure:
                loadFailed
                // The field stays (with what was typed in it); Send waits for Try again.
            case .loading, .failed:
                // The replies' place while they load (only when the pin has some), then the reply
                // field, there from the first frame: nothing above it moves when the thread is in.
                // Nothing shows there (no spinner, no "Loading", nor a first failure); VoiceOver reads it.
                if model.replyCount > 0 {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityElement()
                        // "Loading" only while a load runs (not after a quiet first failure).
                        .accessibilityLabel(model.loadState == .loading ? PinsStrings.loading : "")
                        .accessibilityIdentifier("pintiv.thread.loading")
                }
                // The reply field (`replyField`, under the scrolling messages) is there from the first frame.
            case .loaded where model.isEditing:
                // Editing: the reactions, the replies and the reply field hide.
                EmptyView()
            case .loaded:
                if !model.replies.isEmpty {
                    Rectangle()
                        .fill(Color(theme.outlineVariant))
                        .frame(height: 1)
                        .accessibilityHidden(true)
                    ForEach(model.replies) { reply in
                        ReplyRow(reply: reply, theme: theme,
                                 onDelete: model.canDelete(reply) ? { model.requestDelete(.reply(reply.id)) } : nil,
                                 onMore: { openMenu = .reply(reply.id) },
                                 isDeleting: model.deletingReplyId == reply.id,
                                 failed: model.failedReplyId == reply.id,
                                 closed: model.closedReplyIds.contains(reply.id),
                                 details: model.replyDetails(reply),
                                 chips: model.shownReactions(forReply: reply.id),
                                 quickPress: QuickReactionPressable(target: .reply(reply.id),
                                                                    isEnabled: model.canReactByLongPress,
                                                                    isPressed: quickFor == .reply(reply.id), theme: theme) {
                                     openQuickReactions(.reply(reply.id))
                                 },
                                 lineEnd: { lineEndSlot(.reply(reply.id), chips: model.shownReactions(forReply: reply.id)) },
                                 below: {
                                     reactions(.reply(reply.id), chips: model.shownReactions(forReply: reply.id),
                                               picker: model.pickerReactions(on: .reply(reply.id))) { key in
                                         model.toggleReplyReaction(replyId: reply.id, key: key)
                                     }
                                 })
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.commentImages.isEmpty)
    }

    /// The end of a message's first line: the smiley while the message has no reactions; with
    /// some (the smiley follows the chips), an empty slot of the smiley's size, so the text keeps
    /// the same width either way.
    @ViewBuilder
    private func lineEndSlot(_ target: ReactionTarget, chips: [PinReaction]) -> some View {
        if ThreadReactions.placement(chips: chips) == .lineEnd {
            addReactionButton(target)
        } else {
            AddReactionButton.placeholder(theme: theme)
                .alignmentGuide(.messageFirstLine) { $0[.top] }
        }
    }

    /// "Feedback", the status chip, ⋯ and ×.
    private var head: some View {
        HStack(spacing: 8) {
            Text(PinsStrings.feedbackTitle)
                .pinsFont(15, .semibold, .subheadline)
                .accessibilityAddTraits(.isHeader)
                .modifier(PinStepActions(onStep: onStep))
            if let fixed = model.fixedChipText {
                FixedStatusChip(text: fixed)
            } else if let status = model.status {
                StatusChip(status: status, theme: theme)
            }
            Spacer(minLength: 0)
            if let onClose {
                if model.showsOwnActions {
                    // Edit (until the team acts), then Delete (red),
                    // in pintiv's own card. Opening it never puts the keyboard up.
                    Button {
                        holdReplyFocus()
                        openMenu = openMenu == .feedback ? nil : .feedback
                    } label: {
                        PinIcon(systemName: "ellipsis", theme: theme)
                    }
                    .buttonStyle(PressableStyle())
                    .anchorPreference(key: OwnMenuAnchorKey.self, value: .bounds) { [.feedback: $0] }
                    .accessibilityLabel(PinsStrings.moreActions)
                    .accessibilityIdentifier("pintiv.thread.more")
                } else {
                    // Someone else's feedback: Report and Hide (Close on a server without them), in
                    // the same card (the system menu handed the keyboard to the reply field as it closed).
                    Button {
                        holdReplyFocus()
                        openMenu = openMenu == .others ? nil : .others
                        if openMenu == .others { PintivFailSafe.run(.pins) { model.othersMenuOpened() } }
                    } label: {
                        PinIcon(systemName: "ellipsis", theme: theme)
                    }
                    .buttonStyle(PressableStyle())
                    .anchorPreference(key: OwnMenuAnchorKey.self, value: .bounds) { [.others: $0] }
                    .accessibilityLabel(PinsStrings.moreActions)
                    .accessibilityIdentifier("pintiv.thread.more")
                }
                Button(action: onClose) { PinIcon(systemName: "xmark", theme: theme) }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(PinsStrings.close)
                    .accessibilityIdentifier("pintiv.thread.close")
            }
        }
    }

    /// The smiley that opens `target`'s picker of the five reactions.
    private func addReactionButton(_ target: ReactionTarget) -> some View {
        AddReactionButton(theme: theme, isOpen: pickerFor == target,
                          identifier: target.identifierPrefix + ".addReaction") {
            pickerFor = pickerFor == target ? nil : target
        }
        .alignmentGuide(.messageFirstLine) { $0[.top] }
    }

    /// Under a message's text: the reactions given (`chips`), then the smiley, packed in rows
    /// that wrap; and the picker when open. Nothing with no chips and the picker closed (the
    /// smiley is then at the end of the text's first line).
    @ViewBuilder
    private func reactions(_ target: ReactionTarget, chips: [PinReaction], picker: [PinReaction],
                           toggle: @escaping (PinReactionKey) -> Void) -> some View {
        let prefix = target.identifierPrefix
        if ThreadReactions.placement(chips: chips) == .belowText {
            PinsFlowRow(count: chips.count + 1, spacing: 6) { index in
                if index < chips.count {
                    ReactionButton(reaction: chips[index], showsCount: true, theme: theme, identifierPrefix: prefix) {
                        toggle(chips[index].key)
                    }
                } else {
                    addReactionButton(target)
                }
            }
        }
        if pickerFor == target {
            // The five, 🔥 and 👏, then any other emoji the message has: in rows that wrap.
            PinsFlowRow(count: picker.count, spacing: 0) { index in
                ReactionButton(reaction: picker[index], showsCount: false, theme: theme, identifierPrefix: prefix) {
                    toggle(picker[index].key)
                    pickerFor = nil
                }
            }
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(theme.surfaceContainer)))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(prefix + ".reactionPicker")
        }
    }

    private var loadFailed: some View {
        HStack(spacing: 8) {
            Text(PinsStrings.loadFailed)
                .pinsFont(13, .regular, .footnote)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: model.load) {
                Text(PinsStrings.tryAgain)
                    .pinsFont(13, .medium, .footnote)
                    .foregroundColor(Color(theme.onPrimaryContainer))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier("pintiv.thread.retryLoad")
        }
    }
}

/// The thread's natural height in two parts: the messages' (`width`) and the reply field's with
/// its padding (`height`, 0 without it).
private struct PinThreadHeightKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value = CGSize(width: max(value.width, next.width), height: max(value.height, next.height))
    }
}

/// The reply field under the thread's scrolling messages, with its padding, reporting its height.
private struct ThreadReplyDock: View {
    let field: AnyView

    var body: some View {
        field
            .padding(EdgeInsets(top: PinThreadView.replyFieldGap, leading: PinThreadView.contentPadding,
                                bottom: PinThreadView.contentPadding, trailing: PinThreadView.contentPadding))
            .background(GeometryReader { geometry in
                Color.clear.preference(key: PinThreadHeightKey.self, value: CGSize(width: 0, height: geometry.size.height))
            })
    }
}

/// VoiceOver's "Next pin" and "Previous pin" on an element, when the owner can step.
private struct PinStepActions: ViewModifier {
    let onStep: ((Int) -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onStep {
            content
                .accessibilityAction(named: Text(PinsStrings.nextPin)) { PintivFailSafe.run(.pins) { onStep(1) } }
                .accessibilityAction(named: Text(PinsStrings.previousPin)) { PintivFailSafe.run(.pins) { onStep(-1) } }
        } else {
            content
        }
    }
}

/// A symbol in a 44-point tap area.
private struct PinIcon: View {
    let systemName: String
    let theme: PintivTheme

    var body: some View {
        Image(systemName: systemName)
            .pinsFont(15, .medium, .subheadline)
            .foregroundColor(Color(theme.onSurfaceVariant))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Lays its few small children out left to right at their own sizes, wrapping to another row when
/// one is full: a `Layout` from iOS 16, and before it (iOS 15 has no `Layout`) children measured
/// once and placed by alignment guides. Both place them with `PinsFlow.frames`.
private struct PinsFlowRow<Item: View>: View {
    let count: Int
    let spacing: CGFloat
    @ViewBuilder let item: (Int) -> Item

    var body: some View {
        if #available(iOS 16.0, *) {
            PinsFlowLayout(spacing: spacing) {
                ForEach(0..<count, id: \.self) { index in item(index) }
            }
        } else {
            PinsFlowFallback(count: count, spacing: spacing, item: item)
        }
    }
}

/// Where the flow row puts its children (pure, for the tests).
enum PinsFlow {
    /// Each child's origin for `sizes` in rows at most `maxWidth` wide (a child wider than that
    /// gets a row of its own), `spacing` apart both ways, and the whole size.
    static func frames(_ sizes: [CGSize], maxWidth: CGFloat, spacing: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        let limit = maxWidth.isFinite ? max(0, maxWidth) : .greatestFiniteMagnitude
        for size in sizes {
            if x > 0, x + size.width > limit {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            width = max(width, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return (origins, CGSize(width: width, height: sizes.isEmpty ? 0 : y + rowHeight))
    }
}

@available(iOS 16.0, *)
private struct PinsFlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        PinsFlow.frames(subviews.map { $0.sizeThatFits(.unspecified) }, maxWidth: proposal.width ?? .infinity,
                        spacing: spacing).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let origins = PinsFlow.frames(sizes, maxWidth: bounds.width, spacing: spacing).origins
        for (index, subview) in subviews.enumerated() where index < origins.count {
            subview.place(at: CGPoint(x: bounds.minX + origins[index].x, y: bounds.minY + origins[index].y),
                          anchor: .topLeading, proposal: ProposedViewSize(sizes[index]))
        }
    }
}

/// iOS 15's flow row: the children measured at their own sizes and the width it has, then
/// placed by `PinsFlow.frames`.
private struct PinsFlowFallback<Item: View>: View {
    let count: Int
    let spacing: CGFloat
    let item: (Int) -> Item
    @State private var sizes: [Int: CGSize] = [:]
    @State private var width: CGFloat = 0

    var body: some View {
        let frames = PinsFlow.frames((0..<count).map { sizes[$0] ?? .zero },
                                     maxWidth: width > 0 ? width : .infinity, spacing: spacing)
        ZStack(alignment: .topLeading) {
            ForEach(0..<count, id: \.self) { index in
                let origin = index < frames.origins.count ? frames.origins[index] : .zero
                item(index)
                    .fixedSize()
                    .background(GeometryReader { child in
                        Color.clear.preference(key: PinsFlowSizesKey.self, value: [index: child.size])
                    })
                    .alignmentGuide(.leading) { _ in -origin.x }
                    .alignmentGuide(.top) { _ in -origin.y }
            }
        }
        .frame(maxWidth: .infinity, minHeight: frames.size.height, alignment: .topLeading)
        .background(GeometryReader { row in
            Color.clear.preference(key: PinsFlowWidthKey.self, value: row.size.width)
        })
        .onPreferenceChange(PinsFlowSizesKey.self) { measured in
            if measured != sizes { sizes = measured }
        }
        .onPreferenceChange(PinsFlowWidthKey.self) { measured in
            if abs(measured - width) > 0.5 { width = measured }
        }
    }
}

private struct PinsFlowSizesKey: PreferenceKey {
    static var defaultValue: [Int: CGSize] = [:]
    static func reduce(value: inout [Int: CGSize], nextValue: () -> [Int: CGSize]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct PinsFlowWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Where a message's reactions go (pure, for the tests).
enum ThreadReactions {
    enum Placement: Equatable {
        /// No reactions: the smiley sits at the end of the text's first line.
        case lineEnd
        /// The chips, then the smiley, in a row that wraps under the text.
        case belowText
    }

    /// The chips a message shows: the reactions given (count above 0), 👍 among them on the
    /// feedback too (the upvote box shows the upvotes separately).
    static func chips(_ reactions: [PinReaction]) -> [PinReaction] {
        reactions.filter { $0.count > 0 }
    }

    static func placement(chips: [PinReaction]) -> Placement {
        chips.isEmpty ? .lineEnd : .belowText
    }
}

/// The comment's text before the thread is in (pure, for the tests): the pin list's preview is
/// the comment's start, cut by the server at a fixed length wherever that falls. A preview that
/// may have been cut ends at its last whole word, then "…", so no word ever shows cut short. One
/// whose last space is far from its end (one long word or link, or a language written without
/// spaces, even with a space early on) keeps all of it, then "…", rather than lose most of it.
enum PinPreviewText {
    static let ellipsis = "\u{2026}"
    /// The most characters dropped to end at a whole word.
    static let maxDropped = 24

    static func shown(_ preview: String, mayBeCut: Bool) -> String {
        guard mayBeCut, !preview.isEmpty else { return preview }
        var text = Substring(preview)
        // The last word may be cut: drop it, back to the space before it.
        if let space = text.lastIndex(where: \.isWhitespace),
           text.distance(from: space, to: text.endIndex) <= maxDropped + 1 {
            let kept = text[..<space]
            if kept.contains(where: { !$0.isWhitespace }) { text = kept }
        }
        // No space, comma or dash right before the "…".
        while let last = text.last, last.isWhitespace || ",;:-\u{2013}\u{2014}".contains(last) {
            text = text.dropLast()
        }
        if text.isEmpty { text = Substring(preview) }
        return text.hasSuffix(ellipsis) ? String(text) : text + ellipsis
    }
}

/// For the tests: the window frames of the thread's text, reactions, upvote box and reply field, by
/// identifier, one per view shown (SwiftUI's accessibility tree isn't built in unit tests). Only
/// with one in the environment: without (the SDK never sets one) nothing is measured.
@MainActor
final class ThreadLayoutProbe {
    private(set) var frames: [String: [UUID: CGRect]] = [:]

    func set(_ id: String, _ token: UUID, _ frame: CGRect) { frames[id, default: [:]][token] = frame }

    func remove(_ id: String, _ token: UUID) { frames[id]?[token] = nil }
}

private struct ThreadLayoutProbeKey: EnvironmentKey {
    static let defaultValue: ThreadLayoutProbe? = nil
}

extension EnvironmentValues {
    var threadLayoutProbe: ThreadLayoutProbe? {
        get { self[ThreadLayoutProbeKey.self] }
        set { self[ThreadLayoutProbeKey.self] = newValue }
    }
}

/// Reports the view's window frame to the environment's `ThreadLayoutProbe`; nothing without one.
private struct ThreadLayoutProbed: ViewModifier {
    let id: String
    @Environment(\.threadLayoutProbe) private var probe
    @State private var token = UUID()

    func body(content: Content) -> some View {
        if let probe {
            content
                .background(GeometryReader { geometry in
                    let frame = geometry.frame(in: .global)
                    Color.clear
                        .onAppear { PintivFailSafe.run(.pins) { probe.set(id, token, frame) } }
                        .onChange(of: frame) { frame in PintivFailSafe.run(.pins) { probe.set(id, token, frame) } }
                })
                .onDisappear { PintivFailSafe.run(.pins) { probe.remove(id, token) } }
        } else {
            content
        }
    }
}

extension View {
    /// See `ThreadLayoutProbe`.
    func threadLayoutProbe(_ id: String) -> some View {
        modifier(ThreadLayoutProbed(id: id))
    }
}

/// Which message a reaction picker belongs to: the feedback, or one of its replies.
enum ReactionTarget: Hashable {
    case feedback
    case reply(String)

    /// The start of its reactions' accessibility identifiers.
    var identifierPrefix: String {
        self == .feedback ? "pintiv.thread" : "pintiv.thread.reply"
    }
}

extension VerticalAlignment {
    /// The top of a message's text, for the smiley at the end of its first line.
    private enum MessageFirstLine: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.top] }
    }

    static let messageFirstLine = VerticalAlignment(MessageFirstLine.self)
}

/// The upvote box's colors (pure, for the tests): the chevron and the count read at 4.5:1 or
/// better on the box's fill, upvoted or not, light or dark, with any accent and on the popover's
/// surface at either of the system's levels.
/// - Not upvoted: the surface, with the gray chevron and the count in `onSurface`, each moved
///   toward white or black only as far as 4.5:1 needs (a host theme's own colors included).
/// - Upvoted, light: the accent's tint (`primaryContainer`) outlined in the accent, with the
///   accent as text, made readable on the tint.
/// - Upvoted, dark: the accent itself as the fill, with a white chevron and count; an accent too
///   light for white is darkened, as little as needed, until white reads at 4.5:1. Its outline is
///   the accent made readable on the dark surface, so even a near-black accent keeps its edge.
/// - The upvoted outline, light or dark, is `accentOutline`, which your own reaction chips share;
///   in light mode a light accent with under 3:1 on the surface is outlined in the dark ink.
enum UpvoteBoxColors {
    typealias RGB = StatusChipContrast.RGB

    struct Colors: Equatable {
        let fill: UIColor
        let chevron: UIColor
        let count: UIColor
        let border: UIColor
    }

    static func colors(theme: PintivTheme, upvoted: Bool, style: UIUserInterfaceStyle) -> Colors {
        let dark = style == .dark
        let traits = dark ? PintivBranding.darkTraits : PintivBranding.lightTraits
        let elevated = dark ? PintivBranding.darkElevatedTraits : PintivBranding.lightElevatedTraits
        let surfaces = [RGB(theme.surface, traits: traits), RGB(theme.surface, traits: elevated)]
        func readable(_ color: UIColor, on backgrounds: [RGB]) -> UIColor {
            StatusChipContrast.readable(RGB(color, traits: traits), on: backgrounds).uiColor
        }
        guard upvoted else {
            // The fill stays the surface itself, so it matches the card at whichever level it shows.
            return Colors(fill: theme.surface,
                          chevron: readable(theme.onSurfaceVariant, on: surfaces),
                          count: readable(theme.onSurface, on: surfaces),
                          border: theme.outlineVariant)
        }
        let accent = RGB(theme.primary, traits: traits)
        let border = accentOutline(theme: theme, style: style)
        if dark {
            // White on the accent; the accent darkened (toward black) only when white can't read on it.
            let fill = StatusChipContrast.readable(accent, on: [.white])
            return Colors(fill: fill.uiColor, chevron: .white, count: .white, border: border)
        }
        let container = RGB(theme.primaryContainer, traits: traits)
        let text = readable(theme.accentText, on: [container])
        return Colors(fill: container.uiColor, chevron: text, count: text, border: border)
    }

    /// The least contrast the accent's outline keeps with the card in light mode (WCAG's 3:1 for
    /// what isn't text).
    static let outlineContrast: CGFloat = 3

    /// The outline of what's on in the accent (the upvoted box, your own reaction), resolved for
    /// `style`, on the card's surface at either of the system's levels. Dark: the accent made
    /// readable on the surface (moved toward white only as far as 4.5:1 needs), so a near-black or
    /// deep accent keeps its edge. Light: the accent itself, or the dark ink #040838 when a light
    /// accent has under 3:1 with the surface. Always opaque. Pure.
    static func accentOutline(theme: PintivTheme, style: UIUserInterfaceStyle) -> UIColor {
        let dark = style == .dark
        let traits = dark ? PintivBranding.darkTraits : PintivBranding.lightTraits
        let elevated = dark ? PintivBranding.darkElevatedTraits : PintivBranding.lightElevatedTraits
        let surfaces = [RGB(theme.surface, traits: traits), RGB(theme.surface, traits: elevated)]
        let accent = RGB(theme.primary, traits: traits)
        if dark { return StatusChipContrast.readable(accent, on: surfaces).uiColor }
        let lowest = surfaces.map { StatusChipContrast.contrast(accent, $0) }.min() ?? 0
        return lowest < outlineContrast ? PinEdge.inkColor : accent.uiColor
    }
}

/// The upvote: an up chevron over the count in a 44 × 48 box at the right of the feedback.
/// Not upvoted it is gray on the surface; yours takes the accent (`UpvoteBoxColors`), readable
/// in every state and theme. A tap while one is in flight shows it dimmed and does nothing (the
/// model ignores it). On the person's own feedback (`isInteractive` false) it is the same box,
/// never upvoted, and not a button: no press effect, and VoiceOver reads "4 upvotes" as text.
private struct ThreadUpvoteBox: View {
    let count: Int
    let upvoted: Bool
    let isBusy: Bool
    var isInteractive = true
    let theme: PintivTheme
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if isInteractive {
            Button(action: action) { face(upvoted: upvoted, dimmed: isBusy) }
                .buttonStyle(PressableStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(PinsStrings.upvoteBoxLabel(count: count, upvoted: upvoted))
                .accessibilityAddTraits(upvoted ? [.isButton, .isSelected] : [.isButton])
                .accessibilityIdentifier("pintiv.thread.upvote")
                .threadLayoutProbe("pintiv.thread.upvote")
        } else {
            face(upvoted: false, dimmed: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(MyFeedbackStrings.upvotes(max(0, count)))
                .accessibilityAddTraits(.isStaticText)
                .accessibilityIdentifier("pintiv.thread.upvote")
                .threadLayoutProbe("pintiv.thread.upvote")
        }
    }

    private func face(upvoted: Bool, dimmed: Bool) -> some View {
        let colors = UpvoteBoxColors.colors(theme: theme, upvoted: upvoted, style: colorScheme == .dark ? .dark : .light)
        return VStack(spacing: 2) {
            UpChevron()
                .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 10, height: 5)
                .padding(.horizontal, 1)
                .padding(.vertical, 1)
                .foregroundColor(Color(colors.chevron))
            Text("\(max(0, count))")
                .monospacedDigit()
                .pinsFont(13, .semibold, .footnote)
                .foregroundColor(Color(colors.count))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minWidth: 44, minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(colors.fill)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color(colors.border), lineWidth: 1.5))
        .opacity(dimmed ? 0.8 : 1)
        .contentShape(Rectangle())
    }
}

/// The upvote box's chevron: a 10 × 5 caret pointing up.
private struct UpChevron: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

/// The smiley that opens a message's reaction picker: a small gray pill, tappable over 44 points.
private struct AddReactionButton: View {
    let theme: PintivTheme
    let isOpen: Bool
    let identifier: String
    let action: () -> Void

    /// The smiley's size, empty: holds its place at the end of a message's first line while the
    /// smiley follows the chips (nothing to tap, see or read).
    static func placeholder(theme: PintivTheme) -> some View {
        pill(theme: theme)
            .hidden()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    /// The pill alone, as laid out in the button.
    fileprivate static func pill(theme: PintivTheme) -> some View {
        Image(systemName: "face.smiling")
            .pinsFont(12, .medium, .caption1)
            .foregroundColor(Color(theme.onSurfaceVariant))
            .frame(minWidth: 14, minHeight: 14)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(theme.surfaceContainer)))
    }

    var body: some View {
        Button(action: action) {
            Self.pill(theme: theme)
                .padding(.horizontal, 9)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
                .padding(.horizontal, -9)
                .padding(.vertical, -12)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(PinsStrings.addReaction)
        .accessibilityAddTraits(isOpen ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
        .threadLayoutProbe(identifier)
    }
}

/// The status chip: the config's name on a light wash of its color. The name is drawn in that
/// color; in dark mode it is moved toward white or black only as far as 4.5:1 contrast needs
/// (`StatusChipContrast`).
struct StatusChip: View {
    let status: PinStatus
    let theme: PintivTheme
    @Environment(\.colorScheme) private var colorScheme

    /// The chip's color (its wash is this at `StatusChipContrast.washAlpha`) and its text: the
    /// config's status color, never the brand's accent.
    static func colors(_ status: PinStatus, theme: PintivTheme,
                       style: UIUserInterfaceStyle) -> (wash: UIColor, text: UIColor) {
        let color = PinsColor.from(hex: status.color) ?? theme.onSurfaceVariant
        return (color, StatusChipContrast.textColor(status: color, surface: theme.surface, style: style))
    }

    var body: some View {
        let colors = Self.colors(status, theme: theme, style: colorScheme == .dark ? .dark : .light)
        let color = Color(colors.wash)
        let text = colors.text
        Text(status.name)
            .pinsFont(12, .medium, .caption1)
            .foregroundColor(Color(text))
            .lineLimit(2)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.14)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(PinsStrings.statusLabel): \(status.name)")
            .accessibilityIdentifier("pintiv.thread.status")
    }
}

/// Your own reaction chip's outline: the upvoted box's (`UpvoteBoxColors.accentOutline`), so it
/// shows on the card in every accent, light and dark (3:1 or better). Pure.
enum ReactionChipColors {
    /// The outline's width, in points.
    static let edgeWidth: CGFloat = 1

    static func edge(theme: PintivTheme, style: UIUserInterfaceStyle) -> UIColor {
        UpvoteBoxColors.accentOutline(theme: theme, style: style)
    }
}

/// A reaction: the chip "🔥 2" under a message (outlined and tinted when the caller gave it,
/// tappable over 44 points), or the emoji alone in the picker.
private struct ReactionButton: View {
    let reaction: PinReaction
    let showsCount: Bool
    let theme: PintivTheme
    /// The start of its identifier: `pintiv.thread` (the feedback's) or `pintiv.thread.reply`.
    var identifierPrefix = "pintiv.thread"
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            if showsCount {
                Text("\(reaction.emoji) \(max(0, reaction.count))")
                    .pinsFont(12, .medium, .caption1)
                    .foregroundColor(Color(reaction.reacted ? theme.onPrimaryContainer : theme.onSurface))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 10)
                        .fill(Color(reaction.reacted ? theme.primaryContainer : theme.surfaceContainer)))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color(ReactionChipColors.edge(theme: theme, style: colorScheme == .dark ? .dark : .light)),
                                      lineWidth: reaction.reacted ? ReactionChipColors.edgeWidth : 0))
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .padding(.vertical, -10)
            } else {
                Text(reaction.emoji)
                    .pinsFont(18, .medium, .body)
                    .foregroundColor(Color(theme.onSurface))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(reaction.reacted ? theme.primaryContainer : .clear)))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PinsStrings.reactionLabel(reaction, showsCount: showsCount))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("\(identifierPrefix).reaction.\(reaction.key.rawValue)")
        .threadLayoutProbe("\(identifierPrefix).reaction.\(reaction.key.rawValue)")
    }
}

/// A round avatar: a person for testers, the caller's own pin's letter ("Y", as their pins show it),
/// the badge's first letter for the team, and the initial the server gives for someone the app
/// identified (`byline.kind` `identified`).
struct PinAvatar: View {
    let author: PinAuthor
    var byline: PinByline? = nil
    let theme: PintivTheme
    /// The diameter at the default text size (it scales with the text).
    var diameter: CGFloat = 28
    /// The card the avatar sits on (the theme's surface by default): an accent circle that can't be
    /// told from it takes the neutral surface color (`AvatarCircle`).
    var card: UIColor? = nil
    @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 1

    private var side: CGFloat { diameter * scale }

    /// What the avatar shows.
    enum Face: Equatable {
        /// The person icon: testers, and any byline from an older server.
        case person
        /// The caller: their pins' letter on the accent, in the pins' edge color.
        case you
        /// The team badge's first letter, on the accent.
        case team
        /// The server's initial, on the identified person's own color.
        case initial(String)
    }

    static func face(author: PinAuthor, byline: PinByline?) -> Face {
        if let byline, byline.kind == .identified { return .initial(byline.initial) }
        if author == .you { return .you }
        return author == .team ? .team : .person
    }

    var body: some View {
        let face = Self.face(author: author, byline: byline)
        ZStack {
            switch face {
            case .initial(let initial):
                Circle().fill(Color(theme.identifiedAvatar))
                Text(initial)
                    .pinsFont(13, .semibold, .footnote)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundColor(Color(theme.onIdentifiedAvatar))
                    .padding(2)
            case .team, .you:
                Circle().fill(Color(Self.circle(face, theme: theme, card: card)))
                Text(face == .you ? PintivStrings.yourPinMark : String(PinsStrings.teamBadge.prefix(1)))
                    .pinsFont(13, .semibold, .footnote)
                    .foregroundColor(Color(face == .you ? PinEdge.color(on: theme.primary) : theme.onPrimary))
            case .person:
                Circle().fill(Color(Self.circle(face, theme: theme, card: card)))
                Image(systemName: "person.fill")
                    .pinsFont(13, .medium, .footnote)
                    .foregroundColor(Color(theme.onPrimaryContainer))
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    /// The circle's fill for `face` on `card` (the theme's surface when nil): the identified
    /// person's own color; the accent (you, the team) or its tint (a tester), each replaced by the
    /// neutral surface color in an appearance where it can't be told from the card.
    static func circle(_ face: Face, theme: PintivTheme, card: UIColor? = nil) -> UIColor {
        let card = card ?? theme.surface
        switch face {
        case .initial: return theme.identifiedAvatar
        case .team, .you: return AvatarCircle.fill(theme.primary, on: card, theme: theme)
        case .person: return AvatarCircle.fill(theme.primaryContainer, on: card, theme: theme)
        }
    }
}

/// The caller's own images on a comment or reply, small; each shows once loaded (a failure shows
/// nothing).
private struct PinImageRow: View {
    let images: [PinImage]
    @ObservedObject private var cache = MyFeedbackThumbnails.pinImages
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 56

    var body: some View {
        let shown = images.prefix(PinThread.maxImages).compactMap { image in
            cache.image(for: image.url).map { (id: image.id, image: $0) }
        }
        HStack(spacing: 6) {
            ForEach(shown, id: \.id) { item in
                Image(uiImage: item.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PinsStrings.images(shown.count))
        .accessibilityHidden(shown.isEmpty)
        .accessibilityIdentifier("pintiv.thread.images")
        .onAppear { images.prefix(PinThread.maxImages).forEach { cache.load($0.url) } }
    }
}

/// A reply: its avatar and author ("The team" with a "Team" badge) and when, its text (with the
/// smiley at the end of its first line while it has no reactions), its images, then its reactions.
private struct ReplyRow<LineEnd: View, Below: View>: View {
    let reply: PinReply
    let theme: PintivTheme
    /// The person's own reply: ⋯ › Delete (asks first). Nil: no ⋯.
    var onDelete: (() -> Void)?
    /// Opens the ⋯ menu card (Delete alone) under this reply's ⋯.
    var onMore: () -> Void = {}
    var isDeleting = false
    var failed = false
    /// The server refused its delete (`409 edit_closed`): the line says the team has replied.
    var closed = false
    /// "1 hour ago" after the author; nil: nothing.
    var details: String?
    /// The reactions given: none puts the smiley at the end of the first line (`lineEnd` is the
    /// smiley then, its empty slot otherwise).
    let chips: [PinReaction]
    /// The long press on the author and text that opens the quick reactions.
    let quickPress: QuickReactionPressable
    @ViewBuilder let lineEnd: () -> LineEnd
    /// The chips and the smiley under the text, and the picker.
    @ViewBuilder let below: () -> Below

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .messageFirstLine, spacing: 8) {
                    // The author and the text read as one element; the reactions stay buttons.
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            PinAvatar(author: reply.author, byline: reply.byline, theme: theme, diameter: 24)
                            Text(PinsStrings.replyAuthor(reply.author, byline: reply.byline))
                                .pinsFont(13, .semibold, .footnote)
                                .foregroundColor(Color(theme.onSurface))
                            if reply.author == .team {
                                Text(PinsStrings.teamBadge)
                                    .pinsFont(12, .medium, .caption1)
                                    .foregroundColor(Color(theme.onPrimaryContainer))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(theme.primaryContainer)))
                            }
                            if let details {
                                Text(details)
                                    .pinsFont(12, .regular, .caption1)
                                    .foregroundColor(Color(theme.onSurfaceVariant))
                            }
                            // Only the thread's answer marks a reply New (`isNew`).
                            if reply.isNew {
                                NewReplyBadge(theme: theme)
                            }
                        }
                        Text(reply.text)
                            .pinsFont(15, .regular, .subheadline)
                            .foregroundColor(Color(theme.onSurface))
                            .fixedSize(horizontal: false, vertical: true)
                            .alignmentGuide(.messageFirstLine) { $0[.top] }
                            .threadLayoutProbe("pintiv.thread.reply.text")
                        if !reply.images.isEmpty {
                            PinImageRow(images: reply.images)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(isDeleting ? 0.5 : 1)
                    .accessibilityElement(children: .combine)
                    .modifier(quickPress)
                    .modifier(ReplyDeleteAction(onDelete: isDeleting ? nil : onDelete))
                    .accessibilityIdentifier("pintiv.thread.reply")
                    // The smiley, or its empty slot while the chips' row has it: the text's width
                    // never changes with the reactions.
                    lineEnd()
                }
                below()
                if failed {
                    FailureLine(text: OwnFeedbackStrings.deleteFailed, theme: theme,
                                identifier: "pintiv.thread.replyDeleteFailed")
                }
                if closed {
                    FailureLine(text: OwnFeedbackStrings.replyEditClosed, theme: theme,
                                identifier: "pintiv.thread.replyClosed")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if onDelete != nil {
                Button(action: onMore) {
                    PinIcon(systemName: "ellipsis", theme: theme)
                        .frame(minHeight: 24)
                }
                .buttonStyle(PressableStyle())
                .anchorPreference(key: OwnMenuAnchorKey.self, value: .bounds) { [.reply(reply.id): $0] }
                .disabled(isDeleting)
                .accessibilityHidden(true)
                .accessibilityIdentifier("pintiv.thread.reply.more")
                .padding(.vertical, -10)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// VoiceOver's "Delete reply" on the person's own reply (the row reads as one element, so its ⋯
/// is offered as an action instead).
private struct ReplyDeleteAction: ViewModifier {
    let onDelete: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onDelete {
            content.accessibilityAction(named: Text(OwnFeedbackStrings.deleteReply)) {
                PintivFailSafe.run(.pins) { onDelete() }
            }
        } else {
            content
        }
    }
}

/// Which ⋯ menu is open: the person's own feedback's (Edit, Delete: its rows are
/// `PinThreadModel.menuItems(for:)`) or one of their replies' (Delete).
enum OwnMenu: Hashable {
    case feedback
    case reply(String)
    /// Someone else's feedback: Report and Hide (Close alone on a server without them).
    case others

    /// What its Delete deletes (`others` has none: its card never offers Delete).
    var target: PinThreadModel.DeleteTarget {
        switch self {
        case .feedback, .others: return .feedback
        case .reply(let id): return .reply(id)
        }
    }

    var isReply: Bool {
        if case .reply = self { return true }
        return false
    }
}

/// The open ⋯ card's laid-out size.
struct OwnMenuSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Where each ⋯ that opens an own menu is, for the card to sit under it.
struct OwnMenuAnchorKey: PreferenceKey {
    static var defaultValue: [OwnMenu: Anchor<CGRect>] = [:]
    static func reduce(value: inout [OwnMenu: Anchor<CGRect>], nextValue: () -> [OwnMenu: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The ⋯ menu: a white card with each action's label on the left and its icon on the
/// right, Edit then Delete in red, a hairline between them. On someone else's feedback, Report and
/// Hide: the labels alone, a little larger (`isPlain`).
struct OwnMenuCard: View {
    enum Item: Equatable {
        case edit
        case delete
        /// Someone else's feedback's ⋯ on a server without reports: closes the thread, as × does.
        case close
        /// Someone else's feedback: Report, then Hide (with the author's name when known).
        case report
        case hidePerson(String?)

        var title: String {
            switch self {
            case .edit: return OwnFeedbackStrings.edit
            case .delete: return OwnFeedbackStrings.delete
            case .close: return PinsStrings.close
            case .report: return ModerationStrings.report
            case .hidePerson(let name): return ModerationStrings.hideMenu(name)
            }
        }

        var systemImage: String {
            switch self {
            case .edit: return "pencil"
            case .delete: return "trash"
            case .close: return "xmark"
            case .report: return "flag"
            case .hidePerson: return "eye.slash"
            }
        }

        /// Report and Hide: drawn without icons, as designed.
        var isPlain: Bool {
            switch self {
            case .report, .hidePerson: return true
            default: return false
            }
        }
    }

    let items: [Item]
    let theme: PintivTheme
    var isEnabled = true
    /// A reply's card (Delete alone): its row has the reply's identifier.
    var isReply = false
    let onPick: (Item) -> Void

    static let width: CGFloat = 220
    static let rowHeight: CGFloat = 44
    static let cornerRadius: CGFloat = 12
    /// Report and Hide's card: 190 wide, 52 pt rows, 14 pt corners.
    static let plainWidth: CGFloat = 190
    static let plainRowHeight: CGFloat = 52
    static let plainCornerRadius: CGFloat = 14

    private var isPlain: Bool { items.contains { $0.isPlain } }

    /// The card's size for `rows` rows (at the default text size).
    static func size(rows: Int, plain: Bool = false) -> CGSize {
        CGSize(width: plain ? plainWidth : width,
               height: CGFloat(max(1, rows)) * (plain ? plainRowHeight : rowHeight)
                + CGFloat(max(0, rows - 1)) * (1 / UIScreen.main.scale))
    }

    var body: some View {
        let plain = isPlain
        let corner = plain ? Self.plainCornerRadius : Self.cornerRadius
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(Color(theme.outlineVariant))
                        .frame(height: 1 / UIScreen.main.scale)
                        .accessibilityHidden(true)
                }
                Button { onPick(item) } label: {
                    HStack(spacing: 12) {
                        Text(item.title)
                            .pinsFont(16, plain ? .medium : .regular, .callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if !item.isPlain {
                            Image(systemName: item.systemImage)
                                .pinsFont(16, .regular, .callout)
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundColor(item == .delete ? Color(UIColor.systemRed) : Color(theme.onSurface))
                    .padding(.horizontal, plain ? 18 : 16)
                    .padding(.vertical, plain ? 8 : 0)
                    .frame(minWidth: plain ? Self.plainWidth : Self.width, maxWidth: .infinity,
                           minHeight: plain ? Self.plainRowHeight : Self.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .disabled(!isEnabled)
                .accessibilityIdentifier(identifier(item))
            }
        }
        .background(RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color(theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
            .stroke(Color(theme.outlineVariant), lineWidth: 1 / UIScreen.main.scale))
        .shadow(color: Color(red: 8 / 255, green: 10 / 255, blue: 43 / 255).opacity(0.18),
                radius: plain ? 14 : 16, x: 0, y: plain ? 10 : 6)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("pintiv.thread.menu")
    }

    func identifier(_ item: Item) -> String {
        switch item {
        case .edit: return "pintiv.thread.edit"
        case .delete: return isReply ? "pintiv.thread.reply.delete" : "pintiv.thread.delete"
        case .close: return "pintiv.thread.menuClose"
        case .report: return "pintiv.thread.report"
        case .hidePerson: return "pintiv.thread.hidePerson"
        }
    }
}

/// "Couldn't delete. Try again." under the comment or the reply.
private struct FailureLine: View {
    let text: String
    let theme: PintivTheme
    let identifier: String

    var body: some View {
        Text(text)
            .pinsFont(13, .regular, .footnote)
            .foregroundColor(Color(theme.onErrorContainer))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(identifier)
    }
}

/// "Reply" with the attach and send buttons inside, the attached images above it, and the
/// failure and refused-images lines under it.
private struct PinReplyField: View {
    @ObservedObject var model: PinThreadModel
    let theme: PintivTheme
    /// The thread's hold on the field's focus (a ⋯ menu never puts the keyboard up).
    var focus: FocusState<Bool>.Binding
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 48

    private var sending: Bool { model.replyState == .sending }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.replyImages.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(model.replyImages.enumerated()), id: \.element.id) { index, image in
                        attached(image, index: index)
                    }
                }
            }
            HStack(spacing: 0) {
                TextField(PinsStrings.reply, text: $model.replyText)
                    .focused(focus)
                    .onSubmit(model.sendReplyFromField)
                    .pinsFont(14, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .pintivCaret(theme)
                    .disabled(sending)
                    .submitLabel(.send)
                    .padding(.vertical, 10)
                    .accessibilityLabel(PinsStrings.reply)
                    .accessibilityIdentifier("pintiv.thread.replyField")
                    .threadLayoutProbe("pintiv.thread.replyField")
                if model.onPickImages != nil {
                    Button(action: model.pickImages) { PinIcon(systemName: "photo", theme: theme) }
                        .buttonStyle(PressableStyle())
                        // Tappable while full (dimmed): the tap says there's no room.
                        .disabled(!model.isAttachButtonEnabled)
                        .opacity(model.canAttachImages ? 1 : 0.38)
                        .accessibilityLabel(PinsStrings.attachImages)
                        .accessibilityValue(PinsStrings.attachedImages(model.replyImages.count,
                                                                       of: PinThread.maxImages))
                        .accessibilityIdentifier("pintiv.thread.attach")
                }
                sendButton
            }
            .padding(.leading, 14)
            .padding(.trailing, 2)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(theme.surfaceContainer)))
            if model.replyState == .failed {
                Button(action: model.sendReply) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .accessibilityHidden(true)
                        Text(PinsStrings.replyFailed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .pinsFont(13, .medium, .footnote)
                    .foregroundColor(Color(theme.onErrorContainer))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint(PinsStrings.replyFailedHint)
                .accessibilityIdentifier("pintiv.thread.replyRetry")
            }
            if model.imagesRefused {
                Text(PinsStrings.imagesRefused)
                    .pinsFont(13, .regular, .footnote)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pintiv.thread.imagesRefused")
            }
        }
    }

    private func attached(_ image: PinThreadModel.AttachedImage, index: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let preview = image.preview {
                    Image(uiImage: preview).resizable().scaledToFill()
                } else {
                    Color(theme.surfaceContainer)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
            Button { model.removeImage(id: image.id) } label: {
                Image(systemName: "xmark.circle.fill")
                    .pinsFont(15, .medium, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .background(Circle().fill(Color(theme.surface)))
                    .padding(2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .disabled(sending)
            .accessibilityLabel(PinsStrings.removeImage(index + 1, of: model.replyImages.count))
            .accessibilityIdentifier("pintiv.thread.removeImage")
        }
    }

    private var sendButton: some View {
        Button(action: model.sendReplyFromField) {
            ZStack {
                Circle()
                    .fill(Color(theme.primary))
                    .modifier(AccentEdge(shape: Circle(), fill: theme.primary, surface: theme.surfaceContainer))
                    .frame(width: 28, height: 28)
                if sending {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.onPrimary)))
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color(theme.onPrimary))
                }
            }
            .opacity(model.canSendReplyFromField || sending ? 1 : 0.38)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!model.canSendReplyFromField)
        .accessibilityLabel(sending ? PinsStrings.sendingReply : PinsStrings.sendReply)
        .accessibilityHint(model.canSendReplyFromField || sending || model.loadState != .loaded ? "" : PinsStrings.sendReplyDisabledHint)
        .accessibilityIdentifier("pintiv.thread.send")
    }
}

extension MyFeedbackThumbnails {
    /// The longest decoded side of a thread image, in pixels (56 points at 3x, a little more).
    nonisolated static let pinImagePixels = 192

    /// The thread's images (`PinImage.url`, the caller's own): the same ephemeral, cookieless,
    /// redirect-refusing loader as My feedback's thumbnails, reading at most 2 MB each, in their own
    /// bounded memory cache.
    static let pinImages = MyFeedbackThumbnails(
        fetcher: URLSessionThumbnailFetcher(byteLimit: PinThreadModel.maxImageBytes),
        pixelLimit: pinImagePixels, byteLimit: PinThreadModel.maxImageBytes)
}

// MARK: Shared by the pins views

/// A `#RRGGBB` color from the config (nil when malformed).
enum PinsColor {
    static func from(hex: String) -> UIColor? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return PintivTheme.rgb(value)
    }
}

/// The design's size and weight, scaled with Dynamic Type like `style` (the environment's text
/// size, so the overlay's cap applies).
private struct PinsFontModifier: ViewModifier {
    let size: CGFloat
    let weight: UIFont.Weight
    let style: UIFont.TextStyle
    @Environment(\.sizeCategory) private var sizeCategory

    func body(content: Content) -> some View {
        content.font(Self.font(size, weight, style, sizeCategory))
    }

    static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle,
                     _ sizeCategory: ContentSizeCategory) -> Font {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(sizeCategory))
        return Font(UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight),
                                                                  compatibleWith: traits))
    }
}

/// The comment's header: the author's name (13 pt semibold) and, a space after it, "2 days ago ·
/// 6.0.3" (12 pt, muted), as one text that wraps.
private struct ThreadHeaderText: View {
    let name: String
    let details: String?
    let theme: PintivTheme
    @Environment(\.sizeCategory) private var sizeCategory

    var body: some View {
        var text = Text(name)
            .font(PinsFontModifier.font(13, .semibold, .footnote, sizeCategory))
            .foregroundColor(Color(theme.onSurface))
        if let details {
            text = text + Text("  " + details)
                .font(PinsFontModifier.font(12, .regular, .caption1, sizeCategory))
                .foregroundColor(Color(theme.onSurfaceVariant))
        }
        return text
    }
}

extension View {
    func pinsFont(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> some View {
        modifier(PinsFontModifier(size: size, weight: weight, style: style))
    }
}
