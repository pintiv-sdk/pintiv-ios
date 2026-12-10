import FeedbackNetwork
import SwiftUI
import UIKit

// The pin's thread: the comment with its author, date and status chip, its
// images (the caller's own), the reactions (thumbs up is the upvote), the replies and the reply
// field with its images. Never anyone else's screenshot: the thread has none.

/// What an upvote, reaction or reply result changed on a pin, for the pin list to merge.
enum PinThreadChange: Equatable {
    /// The server's upvote state for the pin.
    case upvote(id: String, upvotes: Int, upvoted: Bool)
    /// One more reply; `threadCount`: the loaded thread's replies, when it was loaded.
    case replied(id: String, threadCount: Int?)
    /// The server's reaction state for the pin (all five; thumbs up is the upvote).
    case reactions(id: String, reactions: [PinReaction], upvotes: Int, upvoted: Bool)

    var id: String {
        switch self {
        case .upvote(let id, _, _), .replied(let id, _), .reactions(let id, _, _, _): return id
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
            // Thumbs up is the upvote: the list's copy of it follows.
            if let index = pin.reactions.firstIndex(where: { $0.key == .thumbsUp }) {
                pin.reactions[index].count = pin.upvotes
                pin.reactions[index].reacted = upvoted
            }
        case let .replied(_, threadCount):
            pin.replies = max(max(0, pin.replies) + 1, threadCount ?? 0)
        case let .reactions(_, reactions, upvotes, upvoted):
            pin.reactions = reactions
            pin.upvotes = max(0, upvotes)
            pin.upvoted = upvoted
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

    let pin: PinSummary
    let statuses: [PinStatus]
    /// Called when the upvote or the reply count changed (the pin list merges it into its copy:
    /// only what the result changed, never this model's snapshot of the rest).
    var onPinChanged: ((PinThreadChange) -> Void)?
    /// Called once a reply was sent (for `pinReplySent`), and on an upvote toggle (`true` on).
    var onReplySent: (() -> Void)?
    var onUpvoteToggled: ((Bool) -> Void)?
    /// Called once the server took a reaction other than thumbs up (`true` on); thumbs up reports
    /// through `onUpvoteToggled`.
    var onReactionToggled: ((PinReactionKey, Bool) -> Void)?
    /// The owner's image picker: called with how many more images fit and a completion that takes
    /// the picked images (already shrunk JPEGs). Nil: no attach button.
    var onPickImages: ((Int, @escaping ([Data]) -> Void) -> Void)?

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
    /// The reactions other than thumbs up, by key (`reactions` adds thumbs up from the upvote).
    @Published private var reactionStates: [PinReactionKey: PinReaction]
    /// The reactions whose request is in flight (one at a time each).
    @Published private(set) var togglingReactions: Set<PinReactionKey> = []
    /// The images going with the next reply (at most `PinThread.maxImages`).
    @Published private(set) var replyImages: [AttachedImage] = []
    /// The last reply went in without its images (the organization's storage is full).
    @Published private(set) var imagesRefused = false
    /// "Add to this…": at most `PinThread.maxReplyLength` Unicode scalars, as the request allows
    /// (longer text is cut at a character boundary).
    @Published var replyText = "" {
        didSet {
            if replyText.unicodeScalars.count > PinThread.maxReplyLength {
                replyText = Self.capped(replyText)
            }
        }
    }

    /// The longest run of whole characters from the start of `text` with at most
    /// `PinThread.maxReplyLength` Unicode scalars (the request builder's limit).
    nonisolated static func capped(_ text: String) -> String {
        guard text.unicodeScalars.count > PinThread.maxReplyLength else { return text }
        var scalars = 0
        var end = text.startIndex
        for index in text.indices {
            let next = text[index].unicodeScalars.count
            guard scalars + next <= PinThread.maxReplyLength else { break }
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
    private var nextImageId = 0
    private var isCancelled = false
    /// The popover closed: nothing new starts, but an upvote or reply already sent still lands.
    private(set) var isClosed = false

    init(pin: PinSummary, statuses: [PinStatus], client: PinsClient?) {
        self.pin = pin
        self.statuses = statuses
        self.client = client
        upvotes = max(0, pin.upvotes)
        upvoted = pin.upvoted
        reactionStates = Self.byKey(pin.reactions)
    }

    /// The reactions other than thumbs up, by key, counts never negative.
    private static func byKey(_ reactions: [PinReaction]) -> [PinReactionKey: PinReaction] {
        var states: [PinReactionKey: PinReaction] = [:]
        for reaction in reactions where reaction.key != .thumbsUp {
            states[reaction.key] = PinReaction(key: reaction.key, count: max(0, reaction.count), reacted: reaction.reacted)
        }
        return states
    }

    // MARK: What the view shows

    /// "A tester · 2 days ago · 6.0.3" (the author as the server shows it: "Sam R. · …").
    var header: String {
        PinsStrings.threadHeader(author: authorName, relativeDate: relativeDate, version: thread?.version ?? pin.version)
    }

    /// The comment's author role: the thread's, else the pin's (until the thread is in).
    var author: PinAuthor { thread?.author ?? byline?.author ?? (pin.mine ? .you : .tester) }

    /// Who wrote the comment, as the server shows it: the thread's byline, else the pin's; nil
    /// from a server without bylines.
    var byline: PinByline? { thread?.byline ?? pin.byline }

    /// The author's name in the header: `byline.name`, else "You" or "A tester".
    var authorName: String { PinsStrings.commentAuthor(author, byline: byline) }

    /// The header after the name: "2 days ago · 6.0.3"; nil when there is neither.
    var headerDetails: String? {
        PinsStrings.threadHeaderDetails(relativeDate: relativeDate, version: thread?.version ?? pin.version)
    }

    private var relativeDate: String? {
        guard let date = thread?.createdAt else { return nil }
        return Self.relativeFormatter.localizedString(for: date, relativeTo: now())
    }

    /// The chip's status, from the config's statuses; nil (no chip) when unknown.
    var status: PinStatus? {
        guard let id = thread?.statusId ?? pin.statusId else { return nil }
        return statuses.first { $0.id == id }
    }

    /// The comment, or the pin's preview until the thread is in.
    var comment: String { thread?.comment ?? pin.preview }

    var replies: [PinReply] { thread?.replies ?? [] }

    var replyCount: Int { thread.map { $0.replies.count } ?? max(0, pin.replies) }

    var canSendReply: Bool {
        client != nil && replyState != .sending && !isCancelled && !isClosed
            && !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// All five reactions in the spec's order, zero counts included; thumbs up is the upvote.
    var reactions: [PinReaction] {
        PinReactionKey.allCases.map { key in
            key == .thumbsUp ? PinReaction(key: key, count: upvotes, reacted: upvoted)
                : reactionStates[key] ?? PinReaction(key: key)
        }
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

    // MARK: Actions

    /// Loads the thread (off the main thread; the result comes back to it).
    func load() {
        guard !isCancelled, !isClosed else { return }
        loadTask?.cancel()
        loadState = .loading
        guard let client else {
            loadState = .failed
            return
        }
        let id = pin.id
        loadTask = Task { [weak self] in
            let result = await client.thread(feedbackId: id)
            guard !Task.isCancelled else { return }
            self?.applyThread(result)
        }
    }

    /// The popover closed: the thread's load is dropped, but an upvote or reply already sent
    /// finishes and still reports (`onPinChanged`, `onReplySent`, `onUpvoteToggled`), so the pin
    /// list keeps its counts. Nothing new starts.
    func close() {
        isClosed = true
        loadTask?.cancel()
        loadTask = nil
    }

    /// Every piece of work still running is dropped (nothing reports).
    func cancel() {
        isCancelled = true
        loadTask?.cancel()
        upvoteTask?.cancel()
        replyTask?.cancel()
        reactionTasks.values.forEach { $0.cancel() }
        loadTask = nil
        upvoteTask = nil
        replyTask = nil
        reactionTasks = [:]
    }

    /// The upvote button: flips at once, and goes back if the server says no. One at a time.
    func toggleUpvote() {
        guard !isCancelled, !isClosed, !isTogglingUpvote, let client else { return }
        let before = (upvotes, upvoted)
        let on = !upvoted
        upvoted = on
        upvotes = max(0, upvotes + (on ? 1 : -1))
        isTogglingUpvote = true
        let id = pin.id
        // Holds the model until the request ends (bounded by its timeout), so a result that
        // comes after the popover closed still reaches the pin list.
        upvoteTask = Task {
            let result = await client.setUpvote(feedbackId: id, on: on)
            guard !Task.isCancelled else { return }
            self.applyUpvote(result, on: on, before: before)
        }
    }

    /// A reaction chip or the picker: flips at once and goes back if the server says no; one
    /// request at a time per reaction. Thumbs up is the upvote (`toggleUpvote`).
    func toggleReaction(_ key: PinReactionKey) {
        guard key != .thumbsUp else { return toggleUpvote() }
        guard !isCancelled, !isClosed, !togglingReactions.contains(key), let client else { return }
        let before = reactionStates[key] ?? PinReaction(key: key)
        let on = !before.reacted
        reactionStates[key] = PinReaction(key: key, count: max(0, before.count + (on ? 1 : -1)), reacted: on)
        togglingReactions.insert(key)
        let id = pin.id
        // Holds the model until the request ends (see `toggleUpvote`).
        reactionTasks[key] = Task {
            let result = await client.setReaction(feedbackId: id, reaction: key, on: on)
            guard !Task.isCancelled else { return }
            self.applyReaction(result, key: key, on: on, before: before)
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
        for data in fitting {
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
        if fitting.count < picked.count { PinsViewLog.debug("picked images left out") }
    }

    /// The remove badge on an attached image.
    func removeImage(id: Int) {
        guard replyState != .sending, replyImages.contains(where: { $0.id == id }) else { return }
        replyImages.removeAll { $0.id == id }
        CommentEvents.imageRemoved()
    }

    /// Sends the reply with its images (also the retry after a failure).
    func sendReply() {
        guard canSendReply, let client else { return }
        // Trimmed, then cut to the request's limit in Unicode scalars, so it never fails for length.
        let text = Self.capped(replyText.trimmingCharacters(in: .whitespacesAndNewlines))
        let images = replyImages.map(\.data)
        replyState = .sending
        imagesRefused = false
        let id = pin.id
        // Holds the model until the request ends (see `toggleUpvote`).
        replyTask = Task {
            let result = images.isEmpty
                ? await client.reply(feedbackId: id, text: text)
                : await client.reply(feedbackId: id, text: text, images: images)
            guard !Task.isCancelled else { return }
            self.applyReply(result, sentImages: !images.isEmpty)
        }
    }

    // MARK: Results (main thread)

    private func applyThread(_ result: Result<PinThread, APIFailure>) {
        guard !isCancelled else { return }
        loadTask = nil
        switch result {
        case .success(var loaded):
            if loaded.replies.count > PinThread.maxReplies {
                loaded.replies = Array(loaded.replies.suffix(PinThread.maxReplies))
            }
            loaded.images = Array(loaded.images.prefix(PinThread.maxImages))
            thread = loaded
            if !isTogglingUpvote {
                upvotes = max(0, loaded.upvotes)
                upvoted = loaded.upvoted
            }
            mergeReactions(loaded.reactions)
            loadState = .loaded
        case .failure:
            loadState = .failed
            PinsViewLog.debug("thread load failed")
        }
    }

    private func applyUpvote(_ result: Result<UpvoteState, APIFailure>, on: Bool, before: (Int, Bool)) {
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
            // 👍 is the upvote: `reactionAdded` (as the web sends) and the owner's `pinUpvoted`.
            CommentEvents.reaction(.thumbsUp, on: on)
            onUpvoteToggled?(on)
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
    private func mergeReactions(_ answer: [PinReaction]) {
        for reaction in answer where reaction.key != .thumbsUp && !togglingReactions.contains(reaction.key) {
            reactionStates[reaction.key] = PinReaction(key: reaction.key, count: max(0, reaction.count),
                                                       reacted: reaction.reacted)
        }
    }

    private func applyReaction(_ result: Result<ReactionState, APIFailure>, key: PinReactionKey, on: Bool,
                               before: PinReaction) {
        guard !isCancelled else { return }
        reactionTasks[key] = nil
        togglingReactions.remove(key)
        switch result {
        case .success(let state):
            mergeReactions(state.reactions)
            if !isTogglingUpvote {
                upvotes = max(0, state.upvotes)
                upvoted = state.upvoted
            }
            thread?.upvotes = upvotes
            thread?.upvoted = upvoted
            thread?.reactions = reactions
            onPinChanged?(.reactions(id: pin.id, reactions: reactions, upvotes: upvotes, upvoted: upvoted))
            CommentEvents.reaction(key, on: on)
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

    private func applyReply(_ result: Result<PinReply, APIFailure>, sentImages: Bool = false) {
        guard !isCancelled else { return }
        replyTask = nil
        switch result {
        case .success(var reply):
            reply.images = Array(reply.images.prefix(PinThread.maxImages))
            imagesRefused = sentImages && reply.imagesRefused != nil
            replyImages = []
            if var loaded = thread {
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
    let theme: PintivTheme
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

    @State private var showsReactionPicker = false

    /// The step a drag asks for: 1 (to the left), -1 (to the right), or nil when it is short or
    /// mostly vertical (the card's own scroll).
    static func swipeStep(_ translation: CGSize) -> Int? {
        let horizontal = abs(translation.width)
        guard horizontal >= swipeDistance, horizontal > 2 * abs(translation.height) else { return nil }
        return translation.width < 0 ? 1 : -1
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: PinThreadHeightKey.self, value: geometry.size.height)
                })
        }
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
            guard let onStep, let step = Self.swipeStep(value.translation) else { return }
            onStep(step)
        }, including: onStep == nil ? .subviews : .all)
        .onPreferenceChange(PinThreadHeightKey.self) { height in onHeightChange(height) }
        .background(Color(theme.surface))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .shadow(color: Color(red: 8 / 255, green: 10 / 255, blue: 43 / 255).opacity(0.22), radius: 10, x: 0, y: 6)
        .foregroundColor(Color(theme.onSurface))
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PinsStrings.threadLabel)
        .accessibilityIdentifier("pintiv.thread")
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
            HStack(alignment: .top, spacing: 10) {
                PinAvatar(author: model.author, byline: model.byline, theme: theme)
                VStack(alignment: .leading, spacing: 4) {
                    threadHeader
                    Text(model.comment)
                        .pinsFont(15, .regular, .subheadline)
                        .foregroundColor(Color(theme.onSurface))
                        .fixedSize(horizontal: false, vertical: true)
                        .modifier(PinStepActions(onStep: onStep))
                        .accessibilityIdentifier("pintiv.thread.comment")
                    if !model.commentImages.isEmpty {
                        PinImageRow(images: model.commentImages)
                    }
                }
            }
            switch model.loadState {
            case .loading:
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.primary)))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityLabel(PinsStrings.loading)
                    .accessibilityIdentifier("pintiv.thread.loading")
            case .failed:
                loadFailed
            case .loaded:
                reactionsRow
                if !model.replies.isEmpty {
                    Rectangle()
                        .fill(Color(theme.outlineVariant))
                        .frame(height: 1)
                        .accessibilityHidden(true)
                    ForEach(model.replies) { reply in
                        ReplyRow(reply: reply, theme: theme)
                    }
                }
                PinReplyField(model: model, theme: theme)
            }
        }
    }

    /// "Feedback", the status chip, ⋯ and ×.
    private var head: some View {
        HStack(spacing: 8) {
            Text(PinsStrings.feedbackTitle)
                .pinsFont(15, .semibold, .subheadline)
                .accessibilityAddTraits(.isHeader)
                .modifier(PinStepActions(onStep: onStep))
            if let status = model.status {
                StatusChip(status: status, theme: theme)
            }
            Spacer(minLength: 0)
            if let onClose {
                Menu {
                    Button(PinsStrings.close, action: onClose)
                } label: {
                    PinIcon(systemName: "ellipsis", theme: theme)
                }
                .accessibilityLabel(PinsStrings.moreActions)
                .accessibilityIdentifier("pintiv.thread.more")
                Button(action: onClose) { PinIcon(systemName: "xmark", theme: theme) }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(PinsStrings.close)
                    .accessibilityIdentifier("pintiv.thread.close")
            }
        }
    }

    /// The reactions given (count above 0), then the smiley that opens the five to pick from.
    private var reactionsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            PinsFlowRow(spacing: 6) {
                ForEach(model.reactions.filter { $0.count > 0 }, id: \.key) { reaction in
                    ReactionButton(reaction: reaction, showsCount: true, theme: theme) {
                        model.toggleReaction(reaction.key)
                    }
                }
                Button { showsReactionPicker.toggle() } label: {
                    PinIcon(systemName: "face.smiling", theme: theme)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(PinsStrings.addReaction)
                .accessibilityAddTraits(showsReactionPicker ? [.isSelected] : [])
                .accessibilityIdentifier("pintiv.thread.addReaction")
            }
            if showsReactionPicker {
                HStack(spacing: 4) {
                    ForEach(model.reactions, id: \.key) { reaction in
                        ReactionButton(reaction: reaction, showsCount: false, theme: theme) {
                            model.toggleReaction(reaction.key)
                            showsReactionPicker = false
                        }
                    }
                }
                .padding(.horizontal, 4)
                .background(Capsule().fill(Color(theme.surfaceContainer)))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("pintiv.thread.reactionPicker")
            }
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

private struct PinThreadHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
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

/// Lays its few small children out in rows, wrapping when a row is full (iOS 15 has no `Layout`).
private struct PinsFlowRow<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: spacing, alignment: .leading)],
                  alignment: .leading, spacing: 0) {
            content
        }
    }
}

/// The status chip: the config's name on a light wash of its color. The name is drawn in that
/// color; in dark mode it is moved toward white or black only as far as 4.5:1 contrast needs
/// (`StatusChipContrast`).
private struct StatusChip: View {
    let status: PinStatus
    let theme: PintivTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let uiColor = PinsColor.from(hex: status.color) ?? theme.onSurfaceVariant
        let color = Color(uiColor)
        let text = StatusChipContrast.textColor(status: uiColor, surface: theme.surface,
                                                style: colorScheme == .dark ? .dark : .light)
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

/// A reaction: "👍 5" (filled when the caller gave it), or the emoji alone in the picker.
private struct ReactionButton: View {
    let reaction: PinReaction
    let showsCount: Bool
    let theme: PintivTheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(showsCount ? "\(reaction.emoji) \(max(0, reaction.count))" : reaction.emoji)
                .pinsFont(showsCount ? 13 : 18, .medium, showsCount ? .footnote : .body)
                .foregroundColor(Color(reaction.reacted ? theme.onPrimaryContainer : theme.onSurface))
                .padding(.horizontal, showsCount ? 10 : 6)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color(reaction.reacted ? theme.primaryContainer
                                                 : showsCount ? theme.surfaceContainer : .clear)))
                .overlay(Capsule().stroke(Color(theme.primary), lineWidth: reaction.reacted && showsCount ? 1 : 0))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PinsStrings.reactionLabel(reaction, showsCount: showsCount))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("pintiv.thread.reaction.\(reaction.key.rawValue)")
    }
}

/// A round avatar: a person for testers and the caller, the badge's first letter for the team,
/// and the initial the server gives for someone the app identified (`byline.kind` `identified`).
struct PinAvatar: View {
    let author: PinAuthor
    var byline: PinByline? = nil
    let theme: PintivTheme
    @ScaledMetric(relativeTo: .footnote) private var side: CGFloat = 28

    /// What the avatar shows.
    enum Face: Equatable {
        /// The person icon: testers, the caller, and any byline from an older server.
        case person
        /// The team badge's first letter, on the accent.
        case team
        /// The server's initial, on the identified person's own color.
        case initial(String)
    }

    static func face(author: PinAuthor, byline: PinByline?) -> Face {
        if let byline, byline.kind == .identified { return .initial(byline.initial) }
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
            case .team:
                Circle().fill(Color(theme.primary))
                Text(String(PinsStrings.teamBadge.prefix(1)))
                    .pinsFont(13, .semibold, .footnote)
                    .foregroundColor(Color(theme.onPrimary))
            case .person:
                Circle().fill(Color(theme.primaryContainer))
                Image(systemName: "person.fill")
                    .pinsFont(13, .medium, .footnote)
                    .foregroundColor(Color(theme.onPrimaryContainer))
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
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

/// A reply: its avatar, its author ("The team" with a "Team" badge), its text and images.
private struct ReplyRow: View {
    let reply: PinReply
    let theme: PintivTheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PinAvatar(author: reply.author, byline: reply.byline, theme: theme)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(PinsStrings.replyAuthor(reply.author, byline: reply.byline))
                        .pinsFont(12, .medium, .caption1)
                        .foregroundColor(Color(theme.onSurface))
                    if reply.author == .team {
                        Text(PinsStrings.teamBadge)
                            .pinsFont(10, .medium, .caption2)
                            .foregroundColor(Color(theme.onPrimaryContainer))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(theme.primaryContainer)))
                    }
                }
                Text(reply.text)
                    .pinsFont(14, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .fixedSize(horizontal: false, vertical: true)
                if !reply.images.isEmpty {
                    PinImageRow(images: reply.images)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pintiv.thread.reply")
    }
}

/// "Reply" with the attach and send buttons inside, the attached images above it, and the
/// failure and refused-images lines under it.
private struct PinReplyField: View {
    @ObservedObject var model: PinThreadModel
    let theme: PintivTheme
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
                    .onSubmit(model.sendReply)
                    .pinsFont(14, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .disabled(sending)
                    .submitLabel(.send)
                    .padding(.vertical, 10)
                    .accessibilityLabel(PinsStrings.reply)
                    .accessibilityIdentifier("pintiv.thread.replyField")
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
        Button(action: model.sendReply) {
            ZStack {
                Circle()
                    .fill(Color(theme.primary))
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
            .opacity(model.canSendReply || sending ? 1 : 0.38)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!model.canSendReply)
        .accessibilityLabel(sending ? PinsStrings.sendingReply : PinsStrings.sendReply)
        .accessibilityHint(model.canSendReply || sending ? "" : PinsStrings.sendReplyDisabledHint)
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

/// The comment's header: the author's name (13 pt semibold) and, after it, "· 2 days ago ·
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
            text = text + Text(" · " + details)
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
