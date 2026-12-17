import FeedbackNetwork
import SwiftUI
import UIKit

// My feedback's views: the chooser's option with its new-reply badge, and the sheet listing the
// person's feedback with its status, fix and the team's replies, then each item's thread (pin
// mode's thread view). The sheet lives in the chooser's window, which is excluded from capture. As
// designed: a half-height sheet with ×, compact cards (thumbnail, chip and date, comment, one
// summary line), and the chooser's reply pill.

/// The chooser's "My feedback" option, under the server's options. Hides when the list answers
/// `403 feature_off`; the badge shows once the list is in and has a new reply.
struct MyFeedbackChooserOption: View {
    @ObservedObject var model: MyFeedbackModel
    let theme: PintivTheme
    let onPick: () -> Void

    var body: some View {
        if !model.isFeatureOff {
            let pill = model.replyPill
            let row = ChooserContent.myFeedbackRow(replyPill: pill)
            Button(action: onPick) { ChooserRowView(row: row, theme: theme) }
                .buttonStyle(MyFeedbackPressStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(row.title). \(row.subtitle)"))
                .accessibilityHint(Text(row.accessibilityHint))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("pintiv.chooser.myFeedback")
                .accessibilityValue(Text(pill.map(MyFeedbackStrings.optionNewRepliesValue) ?? ""))
        }
    }
}

/// The chooser's "1 reply" / "N replies" pill on My feedback's row: pintiv on its tint.
struct ReplyPill: View {
    let text: String
    let theme: PintivTheme

    var body: some View {
        Text(text)
            .pinsFont(12, .semibold, .caption1)
            .foregroundColor(Color(theme.onPrimary))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color(theme.primary)))
            .accessibilityHidden(true)
            .accessibilityIdentifier("pintiv.chooser.myFeedback.pill")
    }
}

/// The new-reply marker: a small pintiv dot.
struct NewReplyDot: View {
    let theme: PintivTheme
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(Color(theme.primary))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct MyFeedbackPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: The sheet

/// My feedback's sheet: SwiftUI content in a page sheet over the chooser's window.
final class MyFeedbackSheetController: UIHostingController<MyFeedbackSheetView> {
    var onDone: (@MainActor () -> Void)?
    private let theme: PintivTheme

    init(model: MyFeedbackModel, theme: PintivTheme, showsPoweredBy: Bool) {
        self.theme = theme
        var done: (() -> Void)?
        var threadChanged: ((Bool) -> Void)?
        super.init(rootView: MyFeedbackSheetView(model: model, theme: theme, showsPoweredBy: showsPoweredBy,
                                                 onDone: { done?() }, onThreadChange: { threadChanged?($0) }))
        done = { [weak self] in self?.onDone?() }
        threadChanged = { [weak self] open in self?.threadChanged(open) }
        view.accessibilityIdentifier = "pintiv.myFeedback"
    }

    /// Half height for the list; a thread opens the sheet to full height.
    private func threadChanged(_ open: Bool) {
        guard open, let sheet = sheetPresentationController, sheet.selectedDetentIdentifier != .large else { return }
        if UIAccessibility.isReduceMotionEnabled {
            sheet.selectedDetentIdentifier = .large
        } else {
            sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
        }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.surface
        view.maximumContentSizeCategory = .accessibilityExtraExtraExtraLarge
    }

    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.open, fallback: false) {
            onDone?()
            return true
        }
    }
}

struct MyFeedbackSheetView: View {
    @ObservedObject var model: MyFeedbackModel
    let theme: PintivTheme
    /// "Powered by pintiv" under the list (never on a thread).
    let showsPoweredBy: Bool
    let onDone: () -> Void
    var onThreadChange: (Bool) -> Void = { _ in }
    @State private var threadHeight: CGFloat = 0
    /// The sheet's bottom safe area (the home indicator's), read once laid out.
    @State private var bottomInset: CGFloat = 0
    @ObservedObject private var thumbnails = MyFeedbackThumbnails.shared
    @ObservedObject private var outbox = OutboxCoordinator.shared
    /// The saved report whose Discard waits for its confirmation.
    @State private var discarding: SavedReportRow?

    var body: some View {
        VStack(spacing: 0) {
            header
            if let thread = model.thread {
                // The thread scrolls inside itself: as tall as its content, at most the sheet.
                VStack(spacing: 0) {
                    PinThreadView(model: thread, theme: theme, onHeightChange: { threadHeight = $0 })
                        .frame(maxHeight: threadHeight > 0 ? threadHeight : .infinity)
                        .id(thread.pin.id)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                if model.showsArchived {
                    MyFeedbackArchivedList(model: model, theme: theme, thumbnails: thumbnails)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // The list and My feedback › Archived both end with it.
                if showsPoweredBy {
                    // At the bottom, just above the home indicator (not above the whole bottom
                    // safe area), so the list gets that space.
                    PoweredByFooter(theme: theme)
                        .padding(.horizontal, 20)
                        .padding(.bottom, MyFeedbackLayout.footerBottomPadding(safeAreaBottom: bottomInset))
                }
            }
        }
        .background(GeometryReader { proxy in
            Color.clear.preference(key: MyFeedbackBottomInsetKey.self, value: proxy.safeAreaInsets.bottom)
        })
        .onPreferenceChange(MyFeedbackBottomInsetKey.self) { bottomInset = $0 }
        .ignoresSafeArea(.container, edges: model.thread == nil && showsPoweredBy ? .bottom : [])
        .background(Color(theme.surface).ignoresSafeArea())
        .onAppear {
            model.loadIfNeeded()
            model.saved.refresh(revision: outbox.revision)
        }
        .onChange(of: outbox.revision) { model.saved.refresh(revision: $0) }
        .onChange(of: model.thread != nil) { open in onThreadChange(open) }
        .alert(PintivStrings.discardSavedTitle, isPresented: Binding(get: { discarding != nil },
                                                                      set: { if !$0 { discarding = nil } })) {
            Button(PintivStrings.discard, role: .destructive) {
                if let row = discarding { model.saved.confirmDiscard(row) }
                discarding = nil
            }
            Button(PintivStrings.cancel, role: .cancel) { discarding = nil }
        } message: {
            Text(PintivStrings.discardSavedMessage)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            if model.thread != nil {
                Button(action: {
                    threadHeight = 0
                    model.closeThread()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                        Text(MyFeedbackStrings.back)
                            .font(.body)
                    }
                    .foregroundColor(Color(theme.onPrimaryContainer))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(MyFeedbackStrings.backLabel))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("pintiv.myFeedback.back")
            } else if model.showsArchived {
                // "‹ Archived": back to My feedback.
                Button(action: model.closeArchived) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                        Text(OwnFeedbackStrings.archivedTitle)
                            .font(titleFont)
                    }
                    .foregroundColor(Color(theme.onSurface))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(OwnFeedbackStrings.archivedTitle))
                .accessibilityHint(Text(OwnFeedbackStrings.backFromArchived))
                .accessibilityAddTraits([.isButton, .isHeader])
                .accessibilityIdentifier("pintiv.myFeedback.archived.back")
            } else {
                Text(MyFeedbackStrings.title)
                    .font(titleFont)
                    .foregroundColor(Color(theme.onSurface))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pintiv.myFeedback.title")
            }
            Spacer(minLength: 8)
            // × at the top right: 18 pt, a 44 pt target.
            Button(action: onDone) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Color(theme.onSurface))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(MyFeedbackStrings.close))
            .accessibilityHint(Text(MyFeedbackStrings.closeHint))
            .accessibilityIdentifier("pintiv.myFeedback.close")
            .padding(.trailing, -12)
        }
        .padding(.leading, model.thread == nil && !model.showsArchived ? 20 : 12)
        .padding(.trailing, 20)
        .padding(.top, 22)
        .padding(.bottom, 2)
    }

    @Environment(\.sizeCategory) private var sizeCategory

    /// The sheet's title: 22 pt regular, scaled with Dynamic Type.
    private var titleFont: Font {
        _ = sizeCategory   // re-evaluated when the text size changes
        return Font(UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .regular)))
    }

    // MARK: The list and its states

    @ViewBuilder
    private var list: some View {
        if model.saved.rows.isEmpty {
            serverList
        } else {
            // The saved reports on top, then the server's list (or its state) under "Sent".
            SavedAndSentList(model: model, saved: model.saved, theme: theme, thumbnails: thumbnails,
                             onDiscard: { discarding = $0 }, message: { title, text, retry in
                                 AnyView(message(title: title, text: text, retry: retry).padding(.vertical, 12))
                             })
        }
    }

    @ViewBuilder
    private var serverList: some View {
        switch model.loadState {
        case .idle, .loading:
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.primary)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(Text(MyFeedbackStrings.loading))
                .accessibilityIdentifier("pintiv.myFeedback.loading")
        case .failed:
            message(title: nil, text: model.isFeatureOff ? MyFeedbackStrings.offMessage : MyFeedbackStrings.failedMessage,
                    retry: !model.isFeatureOff)
                .accessibilityIdentifier("pintiv.myFeedback.failed")
        case .loaded where model.items.isEmpty && model.archivedItems.isEmpty:
            message(title: MyFeedbackStrings.emptyTitle, text: MyFeedbackStrings.emptyMessage, retry: false)
                .accessibilityIdentifier("pintiv.myFeedback.empty")
        case .loaded:
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 14) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        Button { model.open(item) } label: {
                            MyFeedbackRowView(info: model.rowInfo(item), theme: theme, thumbnails: thumbnails)
                        }
                        .buttonStyle(MyFeedbackPressStyle())
                        .accessibilityElement(children: .combine)
                        .accessibilityHint(Text(MyFeedbackStrings.itemHint))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("pintiv.myFeedback.item.\(index)")
                    }
                    MyFeedbackArchivedRow(model: model, theme: theme)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 12)
            }
        }
    }

    /// The quiet states: a plain line or two, centered, and "Try again" after a failure.
    private func message(title: String?, text: String, retry: Bool) -> some View {
        VStack(spacing: 8) {
            if let title {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundColor(Color(theme.onSurface))
            }
            Text(text)
                .font(.subheadline)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
            if retry {
                Button(action: model.load) {
                    Text(MyFeedbackStrings.tryAgain)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Color(theme.onPrimaryContainer))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(MyFeedbackStrings.tryAgainHint))
                .accessibilityIdentifier("pintiv.myFeedback.retry")
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One item as a compact card: the person's own screenshot's thumbnail on the left (when
/// the server sends one), then the chip and the date, the comment and one summary line.
struct MyFeedbackRowView: View {
    let info: MyFeedbackRowInfo
    let theme: PintivTheme
    @ObservedObject var thumbnails: MyFeedbackThumbnails

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let url = info.thumbnailURL {
                MyFeedbackThumbnailView(url: url, theme: theme, thumbnails: thumbnails)
            }
            VStack(alignment: .leading, spacing: 6) {
                if info.chip != nil || info.date != nil {
                    HStack(spacing: 8) {
                        switch info.chip {
                        case .status(let status)?: MyFeedbackStatusChip(status: status, theme: theme)
                        case .fixed(let text)?: MyFeedbackFixedChip(text: text, theme: theme)
                        case nil: EmptyView()
                        }
                        if let date = info.date {
                            Text(date)
                                .pinsFont(12, .regular, .caption1)
                                .foregroundColor(Color(theme.onSurfaceVariant))
                                .lineLimit(1)
                                .accessibilityIdentifier("pintiv.myFeedback.date")
                        }
                    }
                }
                Text(info.preview)
                    .pinsFont(15, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = info.summaryText {
                    HStack(spacing: 6) {
                        switch info.summary {
                        case .newReplies?: NewReplyDot(theme: theme)
                        case .upvotes?: Text("▲").pinsFont(11, .medium, .caption2).accessibilityHidden(true)
                        default: EmptyView()
                        }
                        Text(summary)
                            .pinsFont(13, .medium, .footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundColor(Color(theme.brandText))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(summaryIdentifier)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(theme.surfaceContainer)))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var summaryIdentifier: String {
        switch info.summary {
        case .newReplies?: return "pintiv.myFeedback.newReply"
        case .updateTheApp?: return "pintiv.myFeedback.update"
        case .upvotes?: return "pintiv.myFeedback.upvotes"
        case nil: return "pintiv.myFeedback.summary"
        }
    }
}

/// The 48×72 pt thumbnail: white with a hairline border until the image is in (or when it fails).
struct MyFeedbackThumbnailView: View {
    let url: URL
    let theme: PintivTheme
    @ObservedObject var thumbnails: MyFeedbackThumbnails
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack {
            shape.fill(Color(theme.surface))
            if let image = thumbnails.image(for: url) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 48, height: 72)
                    .clipped()
            }
        }
        .frame(width: 48, height: 72)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(theme.outlineVariant), lineWidth: 1 / max(1, displayScale)))
        .onAppear { thumbnails.load(url) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(MyFeedbackStrings.thumbnailLabel))
        .accessibilityIdentifier("pintiv.myFeedback.thumbnail")
    }
}

/// The status: the config's name on a light wash of its color, as the thread's chip.
struct MyFeedbackStatusChip: View {
    let status: PinStatus
    let theme: PintivTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let uiColor = PinsColor.from(hex: status.color) ?? theme.onSurfaceVariant
        let text = StatusChipContrast.textColor(status: uiColor, surface: theme.surfaceContainer,
                                                style: colorScheme == .dark ? .dark : .light)
        Text(status.name)
            .pinsFont(12, .medium, .caption1)
            .foregroundColor(Color(text))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(uiColor).opacity(StatusChipContrast.washAlpha)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(MyFeedbackStrings.statusLabel): \(status.name)"))
            .accessibilityIdentifier("pintiv.myFeedback.status")
    }
}

/// "Fixed in 6.0.4": pintiv blue on its tint.
struct MyFeedbackFixedChip: View {
    let text: String
    let theme: PintivTheme

    var body: some View {
        Text(text)
            .pinsFont(12, .medium, .caption1)
            .foregroundColor(Color(theme.brandText))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(theme.primaryContainer)))
            .accessibilityIdentifier("pintiv.myFeedback.fixed")
    }
}

/// My feedback's layout rules: pure, tested without views.
enum MyFeedbackLayout {
    /// The footer's space under it: the bottom safe area less 20 pt (at least 4 pt), so the footer
    /// sits right above the home indicator and the list gets the rest of the safe area. Without a
    /// bottom safe area (a home button): 8 pt, as before.
    static func footerBottomPadding(safeAreaBottom: CGFloat) -> CGFloat {
        guard safeAreaBottom.isFinite, safeAreaBottom > 0 else { return 8 }
        return max(4, safeAreaBottom - 20)
    }
}

/// The sheet's bottom safe area, reported up to the sheet's view.
struct MyFeedbackBottomInsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The list with saved reports: "Waiting to send · N" and the saved reports, then "Sent" and the
/// server's items (or a spinner, the failure or nothing, under the saved reports).
private struct SavedAndSentList: View {
    @ObservedObject var model: MyFeedbackModel
    @ObservedObject var saved: SavedReportsModel
    let theme: PintivTheme
    @ObservedObject var thumbnails: MyFeedbackThumbnails
    let onDiscard: (SavedReportRow) -> Void
    let message: (String?, String, Bool) -> AnyView

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 14) {
                MyFeedbackSectionHeader(text: PintivStrings.waitingToSendHeader(saved.rows.count),
                                        accessibilityText: "\(PintivStrings.waitingToSendAccessibilityHeader), \(saved.rows.count)",
                                        theme: theme, identifier: "pintiv.myFeedback.waitingHeader")
                    .padding(.bottom, -4)
                let now = saved.now()
                ForEach(saved.rows) { row in
                    SavedReportCard(row: row, thumbnail: saved.thumbnails[row.id], now: now, theme: theme,
                                    onDiscard: { onDiscard(row) })
                }
                server
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private var server: some View {
        switch model.loadState {
        case .idle, .loading:
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.primary)))
                .frame(maxWidth: .infinity, minHeight: 60)
                .accessibilityLabel(Text(MyFeedbackStrings.loading))
                .accessibilityIdentifier("pintiv.myFeedback.loading")
        case .failed:
            message(nil, model.isFeatureOff ? MyFeedbackStrings.offMessage : MyFeedbackStrings.failedMessage,
                    !model.isFeatureOff)
                .accessibilityIdentifier("pintiv.myFeedback.failed")
        case .loaded where model.items.isEmpty:
            MyFeedbackArchivedRow(model: model, theme: theme)
        case .loaded:
            MyFeedbackSectionHeader(text: PintivStrings.sentHeader, accessibilityText: PintivStrings.sentHeader,
                                    theme: theme, identifier: "pintiv.myFeedback.sentHeader")
                .padding(.top, 6)
                .padding(.bottom, -4)
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                Button { model.open(item) } label: {
                    MyFeedbackRowView(info: model.rowInfo(item), theme: theme, thumbnails: thumbnails)
                }
                .buttonStyle(MyFeedbackPressStyle())
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text(MyFeedbackStrings.itemHint))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("pintiv.myFeedback.item.\(index)")
            }
            MyFeedbackArchivedRow(model: model, theme: theme)
        }
    }
}
