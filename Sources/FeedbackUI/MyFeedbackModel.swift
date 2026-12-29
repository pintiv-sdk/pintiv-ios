import Combine
import FeedbackNetwork
import Foundation

/// My feedback for one chooser: the list from `GET /v1/sdk/me/feedback` (fetched when the
/// chooser opens, for the option's new-reply badge, and shown by the sheet), the open thread and
/// the read state. Main thread; the calls run off it and their answers come back to it. One fetch
/// at a time; once closed, nothing new starts and late answers are dropped.
@MainActor
final class MyFeedbackModel: ObservableObject {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    @Published private(set) var loadState: LoadState = .idle
    /// Newest first, at most `MyFeedbackItem.maxItems`.
    @Published private(set) var items: [MyFeedbackItem] = []
    /// A call answered `403 feature_off`: the chooser's option hides.
    @Published private(set) var isFeatureOff = false
    /// The thread open in the sheet, if any.
    @Published private(set) var thread: PinThreadModel?
    /// What the person archived (`GET /v1/sdk/me/feedback?archived=true`), newest archived first,
    /// at most `MyFeedbackItem.maxItems`: the list's "Archived (n) ›" row and its screen.
    @Published private(set) var archivedItems: [MyFeedbackItem] = []
    @Published private(set) var archivedLoadState: LoadState = .idle
    /// My feedback › Archived is on show.
    @Published private(set) var showsArchived = false
    /// The archived items whose Restore is in flight, and those whose last Restore failed.
    @Published private(set) var restoring: Set<String> = []
    @Published private(set) var restoreFailed: Set<String> = []

    let setup: FeaturesSetup
    /// The running app's version, for "Update the app to get it".
    let runningVersion: String?
    /// Called once when a call answers `403 feature_off` (the coordinator records it).
    var onFeatureOff: (() -> Void)?

    private let client: FeaturesClient?
    /// The thread's routes (`GET .../thread`, the upvote and "Add to this…"), as pin mode has them.
    private let pins: PinsClient?
    private var loadTask: Task<Void, Never>?
    private var archivedTask: Task<Void, Never>?
    private var restoreTasks: [String: Task<Void, Never>] = [:]
    /// The items marked seen already (at most `MyFeedbackItem.maxItems`: one per item).
    private var seenSent: Set<String> = []
    private(set) var isClosed = false
    /// The project and host the list belongs to (as configured when the chooser opened).
    private let projectKey: String?
    private let apiHost: PintivAPIHost

    /// My feedback's saved reports: the reports saved offline, shown above the server's list.
    let saved: SavedReportsModel
    private var savedChange: AnyCancellable?

    init(setup: FeaturesSetup, client: FeaturesClient?, pins: PinsClient?,
         runningVersion: String? = AppVersion.running, saved: SavedReportsModel? = nil) {
        let saved = saved ?? SavedReportsModel.live()
        self.saved = saved
        self.setup = setup
        self.client = client
        self.pins = pins
        self.runningVersion = runningVersion
        let store = PintivStore.shared
        projectKey = store.read(\.projectKey)
        apiHost = store.read(\.apiHost)
        // The sheet redraws when the saved reports change, as when the server's list does.
        savedChange = saved.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// Whether the app is still configured for the project and host the list belongs to.
    var isForConfiguredProject: Bool {
        let store = PintivStore.shared
        return store.read(\.projectKey) == projectKey && store.read(\.apiHost) == apiHost
    }

    /// The app switched to another project or host: the old project's items and thread are
    /// dropped and nothing new starts. True when that happened (now or before).
    @discardableResult
    func dropIfProjectChanged() -> Bool {
        guard !isForConfiguredProject else { return false }
        close()
        MyFeedbackThumbnails.shared.clear()
        items = []
        loadState = .idle
        archivedItems = []
        archivedLoadState = .idle
        showsArchived = false
        restoring = []
        restoreFailed = []
        return true
    }

    /// Whether any item has a reply not seen yet (the chooser's pill).
    var hasNewReply: Bool { items.contains { $0.hasNewReply } }

    /// The chooser's pill: "1 reply" / "N replies", the new replies summed over the
    /// items; "New" when an item with a new reply has no count; nil without new replies.
    var replyPill: String? {
        let fresh = items.filter(\.hasNewReply)
        guard !fresh.isEmpty else { return nil }
        var total = 0
        for item in fresh {
            guard let count = item.newReplyCount, count > 0 else { return MyFeedbackStrings.replyPill(nil) }
            total = min(1_000_000, total + count)
        }
        return MyFeedbackStrings.replyPill(total)
    }

    func rowInfo(_ item: MyFeedbackItem, now: Date = Date()) -> MyFeedbackRowInfo {
        MyFeedbackRowInfo(item, statuses: setup.statuses, runningVersion: runningVersion, now: now)
    }

    // MARK: The list

    /// Fetches the list, unless a fetch is running or the list is in already.
    func loadIfNeeded() {
        guard loadState == .idle || loadState == .failed else { return }
        load()
    }

    /// Fetches the list (also "Try again"). One fetch at a time.
    func load() {
        guard !dropIfProjectChanged(), !isClosed, !isFeatureOff, loadTask == nil else { return }
        guard let client else {
            loadState = .failed
            return
        }
        loadState = .loading
        loadTask = Task { [weak self] in
            let result = await client.myFeedback()
            guard !Task.isCancelled else { return }
            self?.applyList(result)
        }
        loadArchived()
    }

    /// Fetches the archived list (with the list, and again after a restore). One fetch at a time.
    func loadArchived() {
        guard !dropIfProjectChanged(), !isClosed, !isFeatureOff, archivedTask == nil, let client else { return }
        archivedLoadState = .loading
        archivedTask = Task { [weak self] in
            let result = await client.myArchivedFeedback()
            guard !Task.isCancelled else { return }
            self?.applyArchived(result)
        }
    }

    /// The chooser or the sheet went: the fetch and the thread are dropped and nothing new starts.
    func close() {
        saved.clear()
        isClosed = true
        loadTask?.cancel()
        loadTask = nil
        archivedTask?.cancel()
        archivedTask = nil
        restoreTasks.values.forEach { $0.cancel() }
        restoreTasks = [:]
        thread?.cancel()
        thread = nil
        // Feedback closed: only words the server hasn't confirmed stay (a send in flight or failed).
        if !FeedbackSession.shared.isOpen { ThreadUnsent.shared.feedbackClosed() }
    }

    // MARK: Archived

    /// "Archived (n) ›": shown last in the list when there are any.
    var archivedCount: Int { archivedItems.count }

    /// How many days archived feedback stays on the person's list (`listUntil` less `archivedAt`,
    /// the app's plan's period), from the newest item that has both; nil when none has.
    var archivedKeptDays: Int? {
        for item in archivedItems {
            guard let archivedAt = item.archivedAt, let until = item.listUntil else { continue }
            let days = PintivNumber.int(until.timeIntervalSince(archivedAt) / 86_400, rounding: .toNearestOrAwayFromZero)
            if days > 0 { return min(days, 3650) }
        }
        return nil
    }

    /// Opens My feedback › Archived (when there is anything archived).
    func openArchived() {
        guard !dropIfProjectChanged(), !isClosed, thread == nil, !archivedItems.isEmpty else { return }
        showsArchived = true
    }

    /// Back from Archived to My feedback.
    func closeArchived() {
        showsArchived = false
    }

    /// Restore: back in My feedback and the person's pins (`DELETE .../archive`, `from`
    /// `my_feedback`). The item leaves the archived list and the list is fetched again; on failure
    /// "Couldn't restore. Try again." shows under it.
    func restore(_ item: MyFeedbackItem) {
        guard !dropIfProjectChanged(), !isClosed, !restoring.contains(item.id), let pins,
              archivedItems.contains(where: { $0.id == item.id }) else { return }
        restoring.insert(item.id)
        restoreFailed.remove(item.id)
        let id = item.id
        restoreTasks[id] = Task { [weak self] in
            let result = await pins.setArchived(feedbackId: id, archived: false, from: .myFeedback)
            guard !Task.isCancelled else { return }
            self?.applyRestore(result, id: id)
        }
    }

    // MARK: Threads

    /// Opens `item`'s thread and marks it seen: its marker clears at once. The thread's own load
    /// marks it seen on the server (after answering with the team's new replies marked `isNew`);
    /// `POST /v1/sdk/me/feedback/{id}/seen` goes out only when that load fails or is dropped, so
    /// it can never reach the server first and take the "New" marks away.
    func open(_ item: MyFeedbackItem) {
        guard !dropIfProjectChanged(), !isClosed, thread == nil else { return }
        // Its date and upvotes from the list, so the thread's header and box are whole from the first frame.
        let summary = PinSummary(id: item.id, number: 0, x: 0, y: 0, statusId: item.statusId,
                                 upvotes: max(0, item.upvotes),
                                 replies: max(item.teamReplyCount, item.teamReplies.count), mine: true,
                                 preview: item.preview, createdAt: item.createdAt)
        let model = PinThreadModel(pin: summary, statuses: setup.statuses, client: pins)
        // The upvote box counts as in pin mode's thread (👍 in the reactions is an ordinary reaction).
        model.onUpvoteToggled = { on, from in PinsEventLog.emit(on ? .upvoted(from: from) : .unupvoted(from: from)) }
        thread = model
        // What was typed in this item's thread (here or in pin mode) before it closed comes back.
        model.restoreUnsent()
        let id = item.id
        let hadNewReply = markSeen(id)
        if hadNewReply {
            model.onLoadEnded = { [weak self] loaded in
                if !loaded { self?.sendSeen(id) }
            }
        }
        model.load()
        MyFeedbackEvents.emit(.itemOpened)
    }

    /// Back from the thread to the list. A thread closed before its load ended may not have
    /// marked the feedback seen: `POST .../seen` does.
    func closeThread() {
        if let thread, thread.loadState == .loading, thread.onLoadEnded != nil { sendSeen(thread.pin.id) }
        thread?.close()
        thread = nil
    }

    /// Clears the row's new-reply marker; true when it had one.
    @discardableResult
    private func markSeen(_ id: String) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].hasNewReply else { return false }
        // As pin mode's reply dot: the new reply is seen, so the row's marker and the pill go.
        AnswersEvents.newReplyOpened()
        items[index].hasNewReply = false
        items[index].newReplyCount = nil
        return true
    }

    /// `POST /v1/sdk/me/feedback/{id}/seen`, once per item.
    private func sendSeen(_ id: String) {
        // Never for a project the app has left (defense in depth: leaving closes the thread first).
        guard isForConfiguredProject, !isClosed else { return }
        guard let client, !seenSent.contains(id), seenSent.count < MyFeedbackItem.maxItems else { return }
        seenSent.insert(id)
        // Not held by the sheet: the read state lands even if the sheet closes first. A failure
        // stays quiet (the marker comes back with the next list, if the server didn't take it).
        Task { [weak self] in
            let result = await client.markSeen(feedbackId: id)
            if case .failure(let failure) = result {
                PintivUILog.debug("my feedback: seen failed")
                if failure == .featureOff { self?.featureWentOff() }
            }
        }
    }

    // MARK: Answers (main thread)

    private func applyList(_ result: Result<[MyFeedbackItem], APIFailure>) {
        loadTask = nil
        // An answer for a project the app has left is dropped.
        guard !dropIfProjectChanged(), !isClosed else { return }
        switch result {
        case .success(let list):
            items = Array(list.prefix(MyFeedbackItem.maxItems))
            loadState = .loaded
            if let id = opensThread {
                opensThread = nil
                // Its thread, when it's on the list (else the list shows).
                if let item = items.first(where: { $0.id == id }) { open(item) }
            }
        case .failure(let failure):
            loadState = .failed
            PintivUILog.debug("my feedback: list failed")
            if failure == .featureOff {
                opensThread = nil
                featureWentOff()
            } else if let id = opensThread {
                // Offline (or the list failed): the thread opens anyway, with the words kept in it.
                opensThread = nil
                openKept(id)
            }
        }
    }

    /// The thread to open once the list is in (Open on the notice that a reply wasn't sent):
    /// the item's, with the words kept for it.
    var opensThread: String?

    /// Opens the thread of the person's own feedback `id` without its row (the list didn't load):
    /// it loads by itself and shows the words kept for it.
    @_optimize(size) func openKept(_ id: String) {
        guard !dropIfProjectChanged(), !isClosed, thread == nil, !id.isEmpty else { return }
        let model = PinThreadModel(pin: PinSummary(id: id, number: 0, x: 0, y: 0, mine: true), statuses: setup.statuses,
                                   client: pins)
        model.onUpvoteToggled = { on, from in PinsEventLog.emit(on ? .upvoted(from: from) : .unupvoted(from: from)) }
        thread = model
        model.restoreUnsent()
        model.load()
        MyFeedbackEvents.emit(.itemOpened)
    }

    private func applyArchived(_ result: Result<[MyFeedbackItem], APIFailure>) {
        archivedTask = nil
        guard !dropIfProjectChanged(), !isClosed else { return }
        switch result {
        case .success(let list):
            archivedItems = Array(list.prefix(MyFeedbackItem.maxItems))
            archivedLoadState = .loaded
        case .failure(let failure):
            // Quiet: the list shows without its "Archived" row.
            archivedLoadState = .failed
            PintivUILog.debug("my feedback: archived list failed")
            if failure == .featureOff { featureWentOff() }
        }
        if archivedItems.isEmpty { showsArchived = false }
    }

    private func applyRestore(_ result: Result<Void, APIFailure>, id: String) {
        restoreTasks[id] = nil
        restoring.remove(id)
        guard !dropIfProjectChanged(), !isClosed else { return }
        switch result {
        case .success:
            archivedItems.removeAll { $0.id == id }
            if archivedItems.isEmpty { showsArchived = false }
            CommentEvents.restored(from: .myFeedback)
            PintivAccessibility.announce(OwnFeedbackStrings.restoredAnnouncement)
            // Back in My feedback: the list is fetched again.
            load()
        case .failure(let failure):
            restoreFailed.insert(id)
            PintivAccessibility.announce(OwnFeedbackStrings.restoreFailed)
            PintivUILog.debug("my feedback: restore failed")
            if failure == .featureOff { featureWentOff() }
        }
    }

    private func featureWentOff() {
        guard !isFeatureOff else { return }
        isFeatureOff = true
        onFeatureOff?()
        onFeatureOff = nil
    }
}

extension MyFeedbackModel: Equatable {
    /// The same model (the chooser's content compares its option by identity).
    nonisolated static func == (lhs: MyFeedbackModel, rhs: MyFeedbackModel) -> Bool { lhs === rhs }
}
