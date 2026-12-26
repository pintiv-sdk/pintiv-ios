import FeedbackNetwork
import SwiftUI
import UIKit

// The filters sheet: Show (All | Mine), the app version pulldown with
// checkboxes, When, Status, Type, Reset and "Show N pins".

@MainActor
final class PinFiltersModel: ObservableObject {
    @Published var filters: PinFilters {
        didSet {
            if filters != oldValue { scheduleCount(after: debounce) }
        }
    }
    /// Show: All | Mine (the first row; All by default). Applied with the filters.
    @Published var scope: PinsScope {
        didSet {
            if scope != oldValue { scheduleCount(after: debounce) }
        }
    }
    let versions: [String]
    let runningVersion: String?
    let statuses: [PinStatus]
    /// "Show N pins": the pins these filters would show (nil while it is being counted, or when
    /// counting failed).
    @Published private(set) var matchingCount: Int?
    /// The version pulldown is open.
    @Published var versionsExpanded = false
    /// "Show N pins" was tapped: the new filters and Show: All | Mine.
    var onApply: ((PinFilters, PinsScope) -> Void)?
    var onClose: (() -> Void)?

    private let count: @Sendable (PinFilters, PinsScope) async -> Int?
    private let debounce: TimeInterval
    private var countTask: Task<Void, Never>?
    private var isCancelled = false

    /// The version list's most rows after "All versions".
    static let maxVersionRows = 50

    /// `count` asks how many pins the filters would show (off the main thread; nil on failure).
    /// It runs at once, then `debounce` seconds after the last change. The sheet offers the first
    /// 12 statuses; a picked status no longer among them is dropped, as is an invalid version.
    init(filters: PinFilters, scope: PinsScope = .all, versions: [String], runningVersion: String?,
         statuses: [PinStatus], count: @escaping @Sendable (PinFilters, PinsScope) async -> Int?,
         debounce: TimeInterval = 0.25) {
        let offered = Array(statuses.prefix(PinFilters.maxStatuses))
        self.filters = filters.sanitized(knownStatusIds: offered.map(\.id))
        self.scope = scope
        self.versions = versions
        self.runningVersion = runningVersion
        self.statuses = offered
        self.count = count
        self.debounce = max(0, debounce)
        scheduleCount(after: 0)
    }

    func cancel() {
        isCancelled = true
        countTask?.cancel()
        countTask = nil
    }

    // MARK: What the sheet shows

    /// The pulldown's rows after "All versions": every version seen, newest first, with the
    /// running one at the top when the page didn't list it, then any picked one it didn't list.
    /// Valid versions only; at most `maxVersionRows`.
    var versionRows: [String] {
        var rows: [String] = []
        var seen = Set<String>()
        var candidates: [String] = []
        if let runningVersion, !versions.contains(runningVersion) { candidates.append(runningVersion) }
        candidates += versions
        candidates += filters.versions.subtracting(versions).sorted()
        for version in candidates where PinFilters.isValidVersion(version) && seen.insert(version).inserted {
            rows.append(version)
            if rows.count == Self.maxVersionRows { break }
        }
        return rows
    }

    /// The picked versions in the pulldown's order (any not listed go last, sorted).
    var selectedVersions: [String] {
        let rows = versionRows
        let listed = rows.filter { filters.versions.contains($0) }
        let others = filters.versions.subtracting(rows).sorted()
        return listed + others
    }

    /// "6.0.3", "All versions", "6.0.3, 6.0.2" or "3 versions".
    var versionSummary: String { PinsStrings.versionSummary(selectedVersions) }

    var showButtonTitle: String { PinsStrings.showPins(count: matchingCount) }

    func isRunning(_ version: String) -> Bool { version == runningVersion }

    // MARK: Actions

    func toggleVersionsExpanded() { versionsExpanded.toggle() }

    func toggleVersion(_ version: String) { filters.toggleVersion(version) }

    func selectAllVersions() { filters.selectAllVersions() }

    func setSince(_ since: PinsSince) { filters.since = since }

    func setScope(_ scope: PinsScope) { self.scope = scope }

    /// The badge these choices would give (Show: Mine counts as one).
    var badgeCount: Int { filters.badgeCount(scope: scope, runningVersion: runningVersion) }

    func toggleStatus(_ id: String) {
        if filters.statusIds.contains(id) {
            filters.statusIds.remove(id)
        } else {
            filters.statusIds.insert(id)
        }
    }

    func toggleType(_ type: FeedbackType) {
        if filters.types.contains(type) {
            filters.types.remove(type)
        } else {
            filters.types.insert(type)
        }
    }

    /// Back to where the sheet starts: Show All, the running version, all time, every status
    /// and type.
    func reset() {
        scope = .all
        filters = PinFilters.initial(runningVersion: runningVersion)
    }

    func apply() {
        guard !isCancelled else { return }
        onApply?(filters, scope)
    }

    // MARK: Counting

    private func scheduleCount(after delay: TimeInterval) {
        guard !isCancelled else { return }
        countTask?.cancel()
        matchingCount = nil
        let snapshot = filters
        let scopeSnapshot = scope
        let count = self.count
        let nanoseconds = PintivNumber.nanoseconds(delay)
        countTask = Task { [weak self] in
            if nanoseconds > 0 {
                do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let result = await count(snapshot, scopeSnapshot)
            guard !Task.isCancelled else { return }
            self?.applyCount(result, for: snapshot, scope: scopeSnapshot)
        }
    }

    private func applyCount(_ result: Int?, for snapshot: PinFilters, scope snapshotScope: PinsScope) {
        guard !isCancelled, snapshot == filters, snapshotScope == scope else { return }
        countTask = nil
        matchingCount = result.map { max(0, $0) }
    }
}

// MARK: The view

struct PinFiltersSheetView: View {
    @ObservedObject var model: PinFiltersModel
    let theme: PintivTheme
    var onHeightChange: (CGFloat) -> Void = { _ in }

    /// The filters scroll; "Show N pins" stays under them, above the bottom safe area (the home
    /// indicator), at every detent.
    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                content
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: PinFiltersHeightKey.self, value: geometry.size.height)
                    })
            }
            .accessibilityIdentifier("pintiv.filtersSheet.content")
            showButton
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 16)
        }
        .onPreferenceChange(PinFiltersHeightKey.self) { height in onHeightChange(height) }
        .foregroundColor(Color(theme.onSurface))
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            chipSection(PinsStrings.show, identifier: "scope", items: [PinsScope.all, .mine]) { scope in
                PinsFilterChip(title: PinsStrings.scope(scope), selected: model.scope == scope, theme: theme,
                               identifier: "pintiv.filters.scope.\(scope.rawValue)") { model.setScope(scope) }
            }
            versionSection
            chipSection(PinsStrings.when, identifier: "when", items: PinsSince.allCases) { since in
                PinsFilterChip(title: PinsStrings.since(since), selected: model.filters.since == since, theme: theme,
                               identifier: "pintiv.filters.when.\(since.rawValue)") { model.setSince(since) }
            }
            if !model.statuses.isEmpty {
                chipSection(PinsStrings.status, identifier: "status", items: model.statuses.map(\.id)) { id in
                    PinsFilterChip(title: model.statuses.first { $0.id == id }?.name ?? "",
                                   selected: model.filters.statusIds.contains(id), theme: theme,
                                   identifier: "pintiv.filters.status.\(id)") { model.toggleStatus(id) }
                }
            }
            chipSection(PinsStrings.type, identifier: "type", items: [FeedbackType.idea, .problem]) { type in
                PinsFilterChip(title: PinsStrings.type(type), selected: model.filters.types.contains(type), theme: theme,
                               identifier: "pintiv.filters.type.\(type.rawValue)") { model.toggleType(type) }
            }
        }
    }

    private var showButton: some View {
        FilledButton(title: model.showButtonTitle, theme: theme, enabled: true,
                     identifier: "pintiv.filters.show", action: model.apply)
            .accessibilityHint(PinsStrings.showPinsHint)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(PinsStrings.filtersTitle)
                .pinsFont(22, .regular, .title2)
                .foregroundColor(Color(theme.onSurface))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("pintiv.filters.title")
            Button(action: model.reset) {
                Text(PinsStrings.reset)
                    .pinsFont(14, .medium, .subheadline)
                    .foregroundColor(Color(theme.brandText))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityHint(PinsStrings.resetHint)
            .accessibilityIdentifier("pintiv.filters.reset")
        }
        .padding(.vertical, -8)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .pinsFont(14, .medium, .subheadline)
            .foregroundColor(Color(theme.onSurfaceVariant))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: App version

    private var versionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel(PinsStrings.appVersion)
            Button(action: model.toggleVersionsExpanded) {
                HStack(spacing: 8) {
                    Text(model.versionSummary)
                        .pinsFont(16, .regular, .body)
                        .foregroundColor(Color(theme.onSurface))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .rotationEffect(.degrees(model.versionsExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(theme.surface)))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(model.versionsExpanded ? theme.primary : theme.outlineVariant),
                            lineWidth: model.versionsExpanded ? 2 : 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(PinsStrings.appVersion)
            .accessibilityValue(model.versionSummary)
            .accessibilityHint(model.versionsExpanded ? PinsStrings.versionsCollapseHint : PinsStrings.versionsExpandHint)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("pintiv.filters.versionField")
            if model.versionsExpanded {
                versionList
            }
        }
    }

    private var versionList: some View {
        VStack(spacing: 0) {
            VersionRow(title: PinsStrings.allVersions, tag: nil, checked: model.filters.isAllVersions, bold: true,
                       theme: theme, identifier: "pintiv.filters.version.all", action: model.selectAllVersions)
            Rectangle()
                .fill(Color(theme.outlineVariant))
                .frame(height: 1)
                .accessibilityHidden(true)
            ForEach(model.versionRows, id: \.self) { version in
                VersionRow(title: version, tag: model.isRunning(version) ? PinsStrings.thisVersion : nil,
                           checked: model.filters.versions.contains(version), bold: false, theme: theme,
                           identifier: "pintiv.filters.version.\(version)") { model.toggleVersion(version) }
            }
        }
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(theme.surface)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(theme.outlineVariant), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pintiv.filters.versionList")
    }

    // MARK: Chips

    /// A section of chips. Each chip keeps a 44 pt target: the 5 pt margins above and below its
    /// 34 pt face are taken off the section's spacing, so the faces sit where the design has them.
    private func chipSection<Item: Hashable, Chip: View>(_ title: String, identifier: String, items: [Item],
                                                         chip: @escaping (Item) -> Chip) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            sectionLabel(title)
            PinsWrappingStack(items: items, spacing: 8, lineSpacing: -2, chip: chip)
                .padding(.bottom, -5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pintiv.filters.\(identifier)")
    }
}

private struct PinFiltersHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A filter chip: outlined, or tinted with a ✓ and a brand border when picked.
private struct PinsFilterChip: View {
    let title: String
    let selected: Bool
    let theme: PintivTheme
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected {
                    Text("✓")
                        .pinsFont(13, .medium, .footnote)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .pinsFont(14, .medium, .subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(Color(selected ? theme.brandText : theme.onSurface))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(selected ? theme.primaryContainer : theme.surface)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color(selected ? theme.primary : theme.outlineVariant), lineWidth: 1))
            .padding(.vertical, 5)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier(identifier)
    }
}

/// A row of the version pulldown: a checkbox, the version, and "This version".
private struct VersionRow: View {
    let title: String
    let tag: String?
    let checked: Bool
    let bold: Bool
    let theme: PintivTheme
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(checked ? theme.primary : theme.surface))
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color(theme.outline), lineWidth: checked ? 0 : 1.5)
                    if checked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(theme.onPrimary))
                    }
                }
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
                Text(title)
                    .pinsFont(16, bold ? .medium : .regular, .body)
                    .foregroundColor(Color(theme.onSurface))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let tag {
                    Text(tag)
                        .pinsFont(13, .regular, .footnote)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tag.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(checked ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier(identifier)
    }
}

/// Lays its chips out left to right, wrapping onto new lines (iOS 15 has no `Layout`): each chip's
/// size is measured, then placed with its alignment guides.
private struct PinsWrappingStack<Item: Hashable, Chip: View>: View {
    let items: [Item]
    let spacing: CGFloat
    let lineSpacing: CGFloat
    let chip: (Item) -> Chip
    @State private var sizes: [Item: CGSize] = [:]
    @State private var width: CGFloat = 0

    var body: some View {
        let origins = Self.origins(items: items, sizes: sizes, width: width, spacing: spacing, lineSpacing: lineSpacing)
        ZStack(alignment: .topLeading) {
            ForEach(items, id: \.self) { item in
                chip(item)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: PinsChipSizesKey<Item>.self, value: [item: geometry.size])
                    })
                    .alignmentGuide(.leading) { _ in -(origins[item]?.x ?? 0) }
                    .alignmentGuide(.top) { _ in -(origins[item]?.y ?? 0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: PinsFlowWidthKey.self, value: geometry.size.width)
        })
        .onPreferenceChange(PinsChipSizesKey<Item>.self) { value in
            if value != sizes { sizes = value }
        }
        .onPreferenceChange(PinsFlowWidthKey.self) { value in
            if abs(value - width) > 0.5 { width = value }
        }
    }

    /// Where each chip goes: along the line while it fits, else at the start of the next one.
    /// A width of 0 (not measured yet) keeps one line.
    static func origins(items: [Item], sizes: [Item: CGSize], width: CGFloat, spacing: CGFloat,
                        lineSpacing: CGFloat) -> [Item: CGPoint] {
        var result: [Item: CGPoint] = [:]
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for item in items {
            let size = sizes[item] ?? .zero
            if x > 0, width > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            result[item] = CGPoint(x: x, y: y)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return result
    }
}

private struct PinsChipSizesKey<Item: Hashable>: PreferenceKey {
    static var defaultValue: [Item: CGSize] { [:] }
    static func reduce(value: inout [Item: CGSize], nextValue: () -> [Item: CGSize]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct PinsFlowWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
