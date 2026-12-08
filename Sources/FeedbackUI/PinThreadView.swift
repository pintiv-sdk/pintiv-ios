import FeedbackNetwork
import SwiftUI
import UIKit

// The pin's thread (frame 3): the comment, the status chip, the version, the upvote toggle, the
// replies and "Add to this…". Never anyone else's screenshot: the thread has none.

/// What an upvote or reply result changed on a pin, for the pin list to merge.
enum PinThreadChange: Equatable {
    /// The server's upvote state for the pin.
    case upvote(id: String, upvotes: Int, upvoted: Bool)
    /// One more reply; `threadCount`: the loaded thread's replies, when it was loaded.
    case replied(id: String, threadCount: Int?)

    var id: String {
        switch self {
        case .upvote(let id, _, _), .replied(let id, _): return id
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
        case let .replied(_, threadCount):
            pin.replies = max(max(0, pin.replies) + 1, threadCount ?? 0)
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

    @Published private(set) var loadState: LoadState = .loading
    @Published private(set) var thread: PinThread?
    @Published private(set) var upvotes: Int
    @Published private(set) var upvoted: Bool
    @Published private(set) var isTogglingUpvote = false
    @Published private(set) var replyState: ReplyState = .idle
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
    private var isCancelled = false
    /// The popover closed: nothing new starts, but an upvote or reply already sent still lands.
    private(set) var isClosed = false

    init(pin: PinSummary, statuses: [PinStatus], client: PinsClient?) {
        self.pin = pin
        self.statuses = statuses
        self.client = client
        upvotes = max(0, pin.upvotes)
        upvoted = pin.upvoted
    }

    // MARK: What the view shows

    /// "A tester · 2 days ago · 6.0.3".
    var header: String {
        let author = thread?.author ?? (pin.mine ? .you : .tester)
        var relative: String?
        if let date = thread?.createdAt {
            relative = Self.relativeFormatter.localizedString(for: date, relativeTo: now())
        }
        return PinsStrings.threadHeader(author: PinsStrings.commentAuthor(author), relativeDate: relative,
                                        version: thread?.version ?? pin.version)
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
        loadTask = nil
        upvoteTask = nil
        replyTask = nil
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

    /// Sends "Add to this…" (also the retry after a failure).
    func sendReply() {
        guard canSendReply, let client else { return }
        // Trimmed, then cut to the request's limit in Unicode scalars, so it never fails for length.
        let text = Self.capped(replyText.trimmingCharacters(in: .whitespacesAndNewlines))
        replyState = .sending
        let id = pin.id
        // Holds the model until the request ends (see `toggleUpvote`).
        replyTask = Task {
            let result = await client.reply(feedbackId: id, text: text)
            guard !Task.isCancelled else { return }
            self.applyReply(result)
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
            thread = loaded
            if !isTogglingUpvote {
                upvotes = max(0, loaded.upvotes)
                upvoted = loaded.upvoted
            }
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
            onUpvoteToggled?(on)
        case .failure:
            upvotes = before.0
            upvoted = before.1
            PinsViewLog.debug("upvote failed")
        }
    }

    private func applyReply(_ result: Result<PinReply, APIFailure>) {
        guard !isCancelled else { return }
        replyTask = nil
        switch result {
        case .success(let reply):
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

struct PinThreadView: View {
    @ObservedObject var model: PinThreadModel
    let theme: PintivTheme
    /// The popover's natural height changed.
    var onHeightChange: (CGFloat) -> Void = { _ in }

    /// The frame's popover width; the host gives less on a narrow screen.
    static let preferredWidth: CGFloat = 356
    static let cornerRadius: CGFloat = 18

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: PinThreadHeightKey.self, value: geometry.size.height)
                })
        }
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

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            head
            Text(model.comment)
                .pinsFont(15, .regular, .subheadline)
                .foregroundColor(Color(theme.onSurface))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pintiv.thread.comment")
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
                actions
                Rectangle()
                    .fill(Color(theme.outlineVariant))
                    .frame(height: 1)
                    .accessibilityHidden(true)
                ForEach(model.replies) { reply in
                    ReplyRow(reply: reply, theme: theme)
                }
                PinReplyField(model: model, theme: theme)
            }
        }
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(model.header)
                .pinsFont(12, .regular, .caption1)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
                .accessibilityIdentifier("pintiv.thread.header")
            if let status = model.status {
                StatusChip(status: status, theme: theme)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            UpvoteButton(count: model.upvotes, upvoted: model.upvoted, theme: theme, action: model.toggleUpvote)
            Text(PinsStrings.replies(model.replyCount))
                .pinsFont(13, .medium, .footnote)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .accessibilityIdentifier("pintiv.thread.replyCount")
            Spacer(minLength: 0)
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

/// "▲ 12 · Upvoted" (filled) or "▲ 12 · Upvote" (outlined).
private struct UpvoteButton: View {
    let count: Int
    let upvoted: Bool
    let theme: PintivTheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text("▲")
                    .pinsFont(11, .medium, .caption2)
                    .accessibilityHidden(true)
                Text(PinsStrings.upvoteButton(count: count, upvoted: upvoted))
                    .pinsFont(13, .medium, .footnote)
            }
            .foregroundColor(Color(upvoted ? theme.onPrimary : theme.onPrimaryContainer))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color(upvoted ? theme.primary : .clear)))
            .overlay(Capsule().stroke(Color(theme.primary), lineWidth: upvoted ? 0 : 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PinsStrings.upvote)
        .accessibilityValue(PinsStrings.upvoteCount(count))
        .accessibilityHint(upvoted ? PinsStrings.unupvoteHint : PinsStrings.upvoteHint)
        .accessibilityAddTraits(upvoted ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier("pintiv.thread.upvote")
    }
}

/// A reply: its author ("The team" with a "Team" badge) and its text.
private struct ReplyRow: View {
    let reply: PinReply
    let theme: PintivTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(PinsStrings.replyAuthor(reply.author))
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pintiv.thread.reply")
    }
}

/// "Add to this…" with its round send button, and the failure line under it.
private struct PinReplyField: View {
    @ObservedObject var model: PinThreadModel
    let theme: PintivTheme

    private var sending: Bool { model.replyState == .sending }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(PinsStrings.addToThis, text: $model.replyText)
                    .onSubmit(model.sendReply)
                    .pinsFont(14, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .disabled(sending)
                    .submitLabel(.send)
                    .padding(.vertical, 10)
                    .accessibilityLabel(PinsStrings.addToThisLabel)
                    .accessibilityIdentifier("pintiv.thread.replyField")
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
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(sizeCategory))
        let font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight),
                                                                 compatibleWith: traits)
        return content.font(Font(font))
    }
}

extension View {
    func pinsFont(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> some View {
        modifier(PinsFontModifier(size: size, weight: weight, style: style))
    }
}
