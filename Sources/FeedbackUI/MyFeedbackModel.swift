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
    /// The people the person hid (`GET /v1/sdk/hidden-people`), the most recent first: the list's
    /// "Hidden people" link (with any) and its screen. Empty on a server without them.
    @Published private(set) var hiddenPeople: [HiddenPerson] = []
    /// My feedback › Hidden people is on show.
    @Published private(set) var showsHiddenPeople = false
    /// The hidden people whose Show again is in flight, and those whose last one failed.
    @Published private(set) var showingAgain: Set<String> = []
    @Published private(set) var showAgainFailed: Set<String> = []
    /// The empty list's "Leave feedback": the flow notes it (feedback opens once My feedback is
    /// gone); `closeSheet` (the sheet's) then closes My feedback as × does.
    var onLeaveFeedback: (() -> Void)?
    var closeSheet: (() -> Void)?

    let setup: FeaturesSetup
    /// The running app's version, for "Update the app to get it".
    let runningVersion: String?
    /// Called once when a call answers `403 feature_off` (the coordinator records it).
    var onFeatureOff: (() -> Void)?

    private let client: FeaturesClient?
    /// The thread's routes (`GET .../thread`, the upvote and "Add to this…"), as pin mode has them.
    private let pins: PinsClient?
    private var loadTask: Task<Void, Never>?
    private var hiddenTask: Task<Void, Never>?
    private var showAgainTasks: [String: Task<Void, Never>] = [:]
    /// Counted once per sheet: the link and the empty state's button showed.
    private var linkShownCounted = false
    private var leaveShownCounted = false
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
        hiddenPeople = []
        showsHiddenPeople = false
        showingAgain = []
        showAgainFailed = []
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

    /// Fetches the list (also "Try again"). One fetch at a time. With the list in already (back
    /// from Hidden people after Show again, say), it stays on show and is refreshed behind: no
    /// spinner in its place.
    func load() {
        guard !dropIfProjectChanged(), !isClosed, !isFeatureOff, loadTask == nil else { return }
        guard let client else {
            loadState = .failed
            return
        }
        if loadState != .loaded { loadState = .loading }
        loadTask = Task { [weak self] in
            // What the person archived on an earlier version shows in the list again: the server
            // leaves it out of the plain list, so both are asked and put together.
            async let listed = client.myFeedback()
            async let archived = client.myArchivedFeedback()
            let result = Self.merged(await listed, archived: await archived)
            guard !Task.isCancelled else { return }
            self?.applyList(result)
        }
        loadHiddenPeople()
    }

    /// The list with what was archived put back: newest first by `createdAt` (an item without one
    /// keeps its place after the dated ones), each item once, at most `MyFeedbackItem.maxItems`.
    /// The archived list failing (or a server without it) leaves the list as it is; the list
    /// failing is the answer.
    @_optimize(size)
    nonisolated static func merged(_ list: Result<[MyFeedbackItem], APIFailure>,
                                   archived: Result<[MyFeedbackItem], APIFailure>) -> Result<[MyFeedbackItem], APIFailure> {
        guard case .success(let items) = list else { return list }
        guard case .success(let extra) = archived, !extra.isEmpty else { return list }
        var all = items
        for var item in extra where !all.contains(where: { $0.id == item.id }) {
            item.archivedAt = nil
            item.listUntil = nil
            all.append(item)
        }
        // A stable insertion by date, written out: the lists are short, and the standard library's
        // sort would add its own copy of the sort for this type to the SDK.
        var sorted: [MyFeedbackItem] = []
        sorted.reserveCapacity(all.count)
        for item in all {
            var index = sorted.count
            while index > 0, comesFirst(item, sorted[index - 1]) { index -= 1 }
            sorted.insert(item, at: index)
        }
        return .success(Array(sorted.prefix(MyFeedbackItem.maxItems)))
    }

    /// Newest first by `createdAt`; an item without one after the dated ones.
    @_optimize(size)
    private nonisolated static func comesFirst(_ item: MyFeedbackItem, _ other: MyFeedbackItem) -> Bool {
        switch (item.createdAt, other.createdAt) {
        case let (left?, right?): return left > right
        case (.some, nil): return true
        case (nil, _): return false
        }
    }

    /// Fetches the hidden people (with the list, and again after Show again fails). Quiet: a
    /// failure or a server without them leaves the link out.
    @_optimize(size)
    func loadHiddenPeople() {
        guard !dropIfProjectChanged(), !isClosed, !isFeatureOff, hiddenTask == nil, let pins else { return }
        hiddenTask = Task { [weak self] in
            let result = await pins.hiddenPeople()
            guard !Task.isCancelled else { return }
            self?.applyHiddenPeople(result)
        }
    }

    /// The chooser or the sheet went: the fetch and the thread are dropped and nothing new starts.
    func close() {
        saved.clear()
        isClosed = true
        loadTask?.cancel()
        loadTask = nil
        hiddenTask?.cancel()
        hiddenTask = nil
        showAgainTasks.values.forEach { $0.cancel() }
        showAgainTasks = [:]
        thread?.cancel()
        thread = nil
        // Feedback closed: only words the server hasn't confirmed stay (a send in flight or failed).
        if !FeedbackSession.shared.isOpen { ThreadUnsent.shared.feedbackClosed() }
    }

    // MARK: Hidden people

    /// My feedback's link shows: the person hides someone.
    var showsHiddenPeopleLink: Bool { !hiddenPeople.isEmpty }

    /// The link came on screen: counted once per sheet.
    @_optimize(size)
    func hiddenPeopleLinkShown() {
        guard !linkShownCounted, showsHiddenPeopleLink else { return }
        linkShownCounted = true
        ModerationEvents.emit(.hiddenPeopleLinkShown(count: hiddenPeople.count))
    }

    /// Opens My feedback › Hidden people.
    @_optimize(size)
    func openHiddenPeople() {
        guard !dropIfProjectChanged(), !isClosed, thread == nil, !hiddenPeople.isEmpty else { return }
        showsHiddenPeople = true
        ModerationEvents.emit(.hiddenPeopleShown(count: hiddenPeople.count))
    }

    /// Back from Hidden people to My feedback.
    func closeHiddenPeople() {
        showsHiddenPeople = false
    }

    /// Show again (`DELETE /v1/sdk/hidden-people/{id}`): the person leaves the list once the
    /// server took it, and their feedback shows again (the list is fetched again); on failure
    /// "Couldn't show again. Try again." shows under them.
    @_optimize(size)
    func showAgain(_ person: HiddenPerson) {
        guard !dropIfProjectChanged(), !isClosed, !showingAgain.contains(person.id), let pins,
              hiddenPeople.contains(where: { $0.id == person.id }) else { return }
        showingAgain.insert(person.id)
        showAgainFailed.remove(person.id)
        let id = person.id
        showAgainTasks[id] = Task { [weak self] in
            let result = await pins.showAgain(hiddenId: id)
            guard !Task.isCancelled else { return }
            self?.applyShowAgain(result, id: id)
        }
    }

    // MARK: The empty list

    /// The empty state's button came on screen: counted once per sheet.
    @_optimize(size)
    func leaveFeedbackShown() {
        guard !leaveShownCounted else { return }
        leaveShownCounted = true
        ModerationEvents.emit(.leaveFeedbackShown)
    }

    /// "Leave feedback": the host's.
    @_optimize(size)
    func leaveFeedback() {
        guard !isClosed, let onLeaveFeedback else { return }
        ModerationEvents.emit(.leaveFeedbackTapped)
        onLeaveFeedback()
        closeSheet?()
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
        case .failure(let failure) where loadState == .loaded && failure != .featureOff:
            // A refresh behind the list on show failed: the list stays as it was.
            PintivUILog.debug("my feedback: refresh failed")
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

    @_optimize(size)

    private func applyHiddenPeople(_ result: Result<[HiddenPerson], APIFailure>) {
        hiddenTask = nil
        guard !dropIfProjectChanged(), !isClosed else { return }
        switch result {
        case .success(let people):
            hiddenPeople = Array(people.prefix(HiddenPerson.maxPeople))
        case .failure:
            // Quiet: the list shows without its link (a server without hidden people is a 404).
            PintivUILog.debug("my feedback: hidden people failed")
        }
        if hiddenPeople.isEmpty { showsHiddenPeople = false }
    }

    @_optimize(size)

    private func applyShowAgain(_ result: Result<Void, APIFailure>, id: String) {
        showAgainTasks[id] = nil
        showingAgain.remove(id)
        guard !dropIfProjectChanged(), !isClosed else { return }
        switch result {
        case .success, .failure(.unexpected(status: 404)):
            // Shown again (or no longer hidden): off the list, and their feedback back.
            hiddenPeople.removeAll { $0.id == id }
            if hiddenPeople.isEmpty { showsHiddenPeople = false }
            ModerationEvents.emit(.shownAgain)
            PintivAccessibility.announce(ModerationStrings.shownAgainAnnouncement)
            load()
        case .failure(let failure):
            showAgainFailed.insert(id)
            ModerationEvents.emit(.showAgainFailed)
            PintivAccessibility.announce(ModerationStrings.showAgainFailed)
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
