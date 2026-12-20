import FeedbackNetwork
import SwiftUI
import UIKit

// The full emoji picker (the long-press bar's +): the web SDK's picker
// in a sheet that swipes down to close. A search field, Frequently used, then every emoji by
// category with its heading; search results replace the categories. The skin tone's round swatch
// at the bottom left (no hover footer on a phone). Tapping an emoji reacts with it (or takes it
// back) on the message the bar was opened for and closes the sheet.

/// The picker's words: the web's PICKER_TEXT and its skin tones' names.
enum EmojiPickerText {
    static let search = "Search emoji"
    static let frequent = "Frequently used"
    static let results = "Search results"
    static let none = "No emoji found"
    static let tone = "Skin tone"
    static let toneNames = ["Default skin tone", "Light skin tone", "Medium-light skin tone", "Medium skin tone",
                            "Medium-dark skin tone", "Dark skin tone"]

    /// The swatch's VoiceOver label: "Skin tone: Medium skin tone".
    static func toneLabel(_ tone: Int) -> String {
        "\(self.tone): \(toneNames.indices.contains(tone) ? toneNames[tone] : toneNames[0])"
    }
}

/// The picker's state: the catalog (decoded off the main thread on the first open), Frequently
/// used, the skin tone and the search, as the sections the grid shows.
@MainActor
final class EmojiPickerModel: ObservableObject {
    struct Cell: Identifiable, Equatable {
        /// Unique in the whole grid (one LazyVGrid holds every section, so ids must not repeat across
        /// them): the catalog's index for a category's or a result's emoji, below 0 for Frequently used.
        let id: Int
        let emoji: String
        /// What VoiceOver reads: the emoji's name.
        let name: String
    }

    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        /// The `from` of a pick in it (`reactionAdded`).
        let from: ReactionFrom
        let cells: [Cell]
    }

    /// The round swatch of each tone (0, the default, is the emoji's yellow): the web's.
    static let swatches: [UInt32] = [0xFFC83D, 0xF7DECE, 0xF3D2A2, 0xD5AB88, 0xAF7E57, 0x7C533E]

    @Published private(set) var catalog: EmojiPickerCatalog?
    /// The catalog couldn't be decoded: Frequently used only.
    @Published private(set) var loadFailed = false
    @Published private(set) var tone: Int
    @Published private(set) var sections: [Section] = []
    /// Whether the search has a query (its results, or "No emoji found", replace the categories).
    @Published private(set) var isSearching = false
    /// The results of the query shown (entries' indices); nil until its search ends.
    @Published private(set) var results: [Int]?
    @Published var query = "" {
        didSet { if query != oldValue { search() } }
    }

    private let store: EmojiPickerStore
    private var frequent: [String]
    /// A settled search's count of results (`emojiSearched`; never the text): the web's rule, half
    /// a second without a new query, or when the picker closes. Tests give their own.
    var onSearched: (Int) -> Void = { CommentEvents.emojiSearched(count: $0) }
    /// The feedback session the picker opened in (`FeedbackSession.generation`): a count still
    /// waiting when it ended (a reset, another project) is dropped, never sent after it.
    private let session: Int
    /// The session now (tests move it by hand).
    static var currentSession: @MainActor () -> Int = { FeedbackSession.shared.generation }
    /// How long a search waits unchanged before its count is reported (tests shorten it).
    static var searchSettle: TimeInterval = 0.5
    private var pendingCount: Int?
    private var settleWork: DispatchWorkItem?
    private var started = false
    /// Counts searches, so an older one's results never replace a newer one's.
    private var searches = 0

    init(store: EmojiPickerStore? = nil) {
        let store = store ?? .shared
        self.store = store
        session = Self.currentSession()
        let catalog = EmojiPickerData.current
        self.catalog = catalog
        tone = store.tone
        frequent = store.frequent(knows: Self.knows(catalog))
        rebuild()
    }

    /// Whether the picker has `emoji`: the catalog's lookup, or before it's decoded, any one emoji.
    private static func knows(_ catalog: EmojiPickerCatalog?) -> (String) -> Bool {
        if let catalog { return { catalog.lookup($0) != nil } }
        return { PinReactionKey.validEmoji($0) != nil }
    }

    /// Decodes the catalog (once) when the sheet appears.
    func start() {
        guard !started else { return }
        started = true
        guard catalog == nil else { return }
        EmojiPickerData.load { [weak self] catalog in
            self?.loaded(catalog)
        }
    }

    func loaded(_ catalog: EmojiPickerCatalog?) {
        self.catalog = catalog
        loadFailed = catalog == nil
        frequent = store.frequent(knows: Self.knows(catalog))
        if catalog != nil, isSearching { search() } else { rebuild() }
    }

    /// Whether the categories are still being decoded (the quiet loading state).
    var isLoading: Bool { catalog == nil && !loadFailed }

    /// A pick: recorded in Frequently used; the reaction's key and the section's `from`, or nil
    /// when the emoji can't be a reaction.
    func pick(_ cell: Cell, in section: Section) -> (PinReactionKey, ReactionFrom)? {
        guard let key = PinReactionKey(emoji: cell.emoji) else { return nil }
        frequent = store.record(cell.emoji, knows: Self.knows(catalog))
        return (key, section.from)
    }

    /// The search field's return: the first result, as the web's Enter.
    var firstResult: (Cell, Section)? {
        guard isSearching, let section = sections.first, section.from == .search, let cell = section.cells.first
        else { return nil }
        return (cell, section)
    }

    func chooseTone(_ tone: Int) {
        guard (0..<EmojiPickerCatalog.toneCount).contains(tone) else { return }
        self.tone = tone
        store.setTone(tone)
        rebuild()
    }

    /// A search's results are in: their count is reported once the query stays unchanged.
    private func searchSettled(count: Int) {
        pendingCount = count
        let work = DispatchWorkItem { [weak self] in
            PintivFailSafe.onMain(.pins) { self?.flushSearched() }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.searchSettle, execute: work)
    }

    /// Reports the search waiting to be reported, if any (the settle, or the picker closing).
    func flushSearched() {
        settleWork?.cancel()
        settleWork = nil
        guard let count = pendingCount else { return }
        pendingCount = nil
        guard Self.currentSession() == session else { return }
        onSearched(count)
    }

    /// Runs the query off the main thread (a short one matches most of the 1,870 emoji); the
    /// newest query's results are shown when they're in.
    private func search() {
        searches += 1
        settleWork?.cancel()
        settleWork = nil
        pendingCount = nil
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isSearching = !q.isEmpty
        results = nil
        guard isSearching, let catalog else { return rebuild() }
        let generation = searches
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = PintivFailSafe.value(.pins, fallback: [Int]()) { catalog.search(q) }
            PintivFailSafe.onMain(.pins) {
                guard let self, self.searches == generation else { return }
                self.results = found
                self.rebuild()
                self.searchSettled(count: found.count)
            }
        }
        rebuild()
    }

    /// The sections shown: the results when searching, else Frequently used and the categories.
    private func rebuild() {
        let catalog = catalog
        let tone = tone
        func cells(_ indices: [Int]) -> [Cell] {
            guard let catalog else { return [] }
            return indices.map { index in
                Cell(id: index, emoji: catalog.toned(index, tone), name: catalog.entries[index].name)
            }
        }
        if isSearching {
            sections = results.map { [Section(id: "results", title: EmojiPickerText.results, from: .search, cells: cells($0))] }
                ?? []
            return
        }
        var list = [Section(id: "frequent", title: EmojiPickerText.frequent, from: .frequent,
                            cells: frequent.enumerated().map { position, emoji in
                                Cell(id: -1 - position, emoji: emoji, name: catalog?.name(of: emoji) ?? emoji)
                            })]
        if let catalog {
            for (index, category) in catalog.categories.enumerated() {
                list.append(Section(id: "category.\(index)", title: category.name, from: .picker,
                                    cells: cells(Array(category.range))))
            }
        }
        sections = list
    }
}

/// The picker's colors: the design's on white, and readable ones on the dark sheet.
private enum EmojiPickerColors {
    static let field = PintivTheme.dynamic(light: 0xF4F5F9, dark: 0x2C2C2E)
    static let muted = PintivTheme.dynamic(light: 0x6B7090, dark: 0xA4A8BE)
    static let placeholder = PintivTheme.dynamic(light: 0x9A9FB5, dark: 0x8A8FA8)
    static let divider = PintivTheme.dynamic(light: 0xE3E5EE, dark: 0x3A3E52)
}

/// The sheet (the bar's +): the search, the sections' grid and the skin tone. `reacted`: the
/// emoji the message has from the person (tinted).
struct EmojiPickerSheet: View {
    let reacted: Set<PinReactionKey>
    let theme: PintivTheme
    let onPick: (PinReactionKey, ReactionFrom) -> Void
    let onClose: () -> Void

    @StateObject private var model = EmojiPickerModel()
    @FocusState private var searchFocused: Bool
    @State private var showsTones = false

    /// The design's grid: 9 columns of 36-point cells, 2.25 points apart.
    static let columns = 9
    static let spacing: CGFloat = 2.25
    @ScaledMetric(relativeTo: .title2) private var cellHeight: CGFloat = 36

    var body: some View {
        let reactedEmoji = Set(reacted.map { $0.emoji.replacingOccurrences(of: "\u{FE0F}", with: "") })
        VStack(spacing: 0) {
            EmojiPickerGrabber()
            searchField
                .padding(.horizontal, 23.25)
                .padding(.bottom, 6.75)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 0).id("top")
                        grid(reactedEmoji)
                        if model.isLoading || (model.isSearching && model.results == nil) {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 16)
                                .accessibilityHidden(true)
                        } else if model.isSearching, model.results?.isEmpty == true {
                            Text(EmojiPickerText.none)
                                .pinsFont(13, .regular, .footnote)
                                .foregroundColor(Color(EmojiPickerColors.muted))
                                .padding(.vertical, 12)
                                .accessibilityIdentifier("pintiv.thread.emojiPicker.none")
                        }
                    }
                    .padding(.horizontal, 23.25)
                    .padding(.bottom, 9)
                }
                .onChange(of: model.isSearching) { _ in proxy.scrollTo("top", anchor: .top) }
                .onChange(of: model.query) { _ in proxy.scrollTo("top", anchor: .top) }
            }
            Rectangle()
                .fill(Color(EmojiPickerColors.divider))
                .frame(height: 1)
                .accessibilityHidden(true)
            EmojiToneFooter(tone: model.tone, expanded: $showsTones, theme: theme) { tone in
                PintivFailSafe.run(.pins) { model.chooseTone(tone) }
            }
        }
        .foregroundColor(Color(theme.onSurface))
        .background(Color(theme.surface).ignoresSafeArea())
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { PintivFailSafe.run(.pins) { onClose() } }
        .accessibilityIdentifier("pintiv.thread.emojiPicker")
        .onAppear {
            PintivFailSafe.run(.pins) { model.start() }
        }
        .onDisappear { PintivFailSafe.run(.pins) { model.flushSearched() } }
        .modifier(EmojiPickerDetents())
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .pinsFont(14, .semibold, .subheadline)
                .foregroundColor(Color(EmojiPickerColors.muted))
                .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if model.query.isEmpty {
                    Text(EmojiPickerText.search)
                        .pinsFont(15, .regular, .subheadline)
                        .foregroundColor(Color(EmojiPickerColors.placeholder))
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
                TextField("", text: $model.query)
                    .pinsFont(15, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .pintivCaret(theme)
                    .focused($searchFocused)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .submitLabel(.search)
                    .onSubmit {
                        PintivFailSafe.run(.pins) {
                            if let first = model.firstResult { pick(first.0, in: first.1) }
                        }
                    }
                    .accessibilityLabel(EmojiPickerText.search)
                    .accessibilityIdentifier("pintiv.thread.emojiPicker.search")
            }
        }
        .padding(.horizontal, 11.25)
        .frame(minHeight: 39.25)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(EmojiPickerColors.field)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(searchFocused ? Color(theme.primary) : .clear, lineWidth: 1.125))
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
    }

    private func grid(_ reactedEmoji: Set<String>) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 28), spacing: Self.spacing), count: Self.columns),
                  alignment: .leading, spacing: Self.spacing) {
            ForEach(model.sections) { section in
                Section(header: header(section.title)) {
                    ForEach(section.cells) { cell in
                        EmojiPickerCell(cell: cell, height: min(cellHeight, 48),
                                        reacted: reactedEmoji.contains(cell.emoji.replacingOccurrences(of: "\u{FE0F}", with: "")),
                                        theme: theme) {
                            pick(cell, in: section)
                        }
                    }
                }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .pinsFont(13.5, .semibold, .footnote)
            .foregroundColor(Color(EmojiPickerColors.muted))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4.5)
            .padding(.bottom, 4.5)
            .accessibilityAddTraits(.isHeader)
    }

    private func pick(_ cell: EmojiPickerModel.Cell, in section: EmojiPickerModel.Section) {
        PintivFailSafe.run(.pins) {
            guard let picked = model.pick(cell, in: section) else { return }
            onPick(picked.0, picked.1)
        }
    }
}

/// One emoji: 36 points tall, its name for VoiceOver, tinted when the message has it from the
/// person.
private struct EmojiPickerCell: View {
    let cell: EmojiPickerModel.Cell
    let height: CGFloat
    let reacted: Bool
    let theme: PintivTheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(cell.emoji)
                .font(.system(size: 22.5))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .background(RoundedRectangle(cornerRadius: 6.75, style: .continuous)
                    .fill(reacted ? Color(theme.primaryContainer) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(cell.name)
        .accessibilityAddTraits(reacted ? .isSelected : [])
        .accessibilityIdentifier("pintiv.thread.emojiPicker.emoji")
    }
}

/// The skin tone at the bottom left: the chosen tone's round swatch; a tap shows the six, one
/// tap on one chooses it (it's remembered) and folds them back.
private struct EmojiToneFooter: View {
    let tone: Int
    @Binding var expanded: Bool
    let theme: PintivTheme
    let onChoose: (Int) -> Void

    var body: some View {
        HStack(spacing: 10) {
            if expanded {
                ForEach(0..<EmojiPickerCatalog.toneCount, id: \.self) { shade in
                    swatch(shade, selected: shade == tone) {
                        expanded = false
                        onChoose(shade)
                    }
                    .accessibilityLabel(EmojiPickerText.toneNames[shade])
                    .accessibilityAddTraits(shade == tone ? [.isSelected] : [])
                    .accessibilityIdentifier("pintiv.thread.emojiPicker.tone.\(shade)")
                }
            } else {
                swatch(tone, selected: false) { expanded = true }
                    .accessibilityLabel(EmojiPickerText.toneLabel(tone))
                    .accessibilityIdentifier("pintiv.thread.emojiPicker.tone")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 25.5)
        .frame(minHeight: 38.25)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(EmojiPickerText.tone)
        .accessibilityAction(.escape) { expanded = false }
    }

    private func swatch(_ shade: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        let color = EmojiPickerModel.swatches.indices.contains(shade) ? EmojiPickerModel.swatches[shade] : EmojiPickerModel.swatches[0]
        return Button(action: action) {
            Circle()
                .fill(Color(PintivTheme.rgb(color)))
                .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
                .frame(width: 20.25, height: 20.25)
                .padding(2)
                .overlay(Circle().strokeBorder(selected ? Color(theme.primary) : .clear, lineWidth: 2))
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

/// iOS 15's sheets have no grabber: the design's, drawn. From iOS 16 the system's shows instead.
private struct EmojiPickerGrabber: View {
    var body: some View {
        if #available(iOS 16.0, *) {
            Color.clear.frame(height: 33.25)
        } else {
            Capsule()
                .fill(Color(UIColor.tertiaryLabel))
                .frame(width: 36, height: 5)
                .padding(.top, 8)
                .padding(.bottom, 20.25)
                .accessibilityHidden(true)
        }
    }
}

/// A half-height sheet that can grow, with the system's grabber, from iOS 16 (iOS 15's SwiftUI
/// sheets open full height; they swipe down to close all the same).
private struct EmojiPickerDetents: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}
