import FeedbackNetwork
import ImageIO
import SwiftUI
import UIKit

// My feedback's saved reports: the reports saved offline, at the top of My feedback under
// "Waiting to send · N", read from the device (so they show even when the server's list can't load).

/// A saved report as My feedback shows it.
struct SavedReportRow: Identifiable, Equatable {
    let id: String
    let comment: String
    let createdAt: Date
    let hasScreenshot: Bool
}

/// The saved reports for My feedback: read off the main thread, again whenever the outbox changes
/// (`OutboxCoordinator.revision`), with small thumbnails decoded off the main thread (memory only).
@MainActor
final class SavedReportsModel: ObservableObject {
    @Published private(set) var rows: [SavedReportRow] = []
    @Published private(set) var thumbnails: [String: UIImage] = [:]

    /// Reads the saved reports (off the main thread).
    var load: @Sendable () -> [OutboxItem]
    /// A saved report's masked JPEG (off the main thread).
    var screenshot: @Sendable (OutboxItem) -> Data?
    /// Deletes one (off the main thread); true when it was there.
    var discard: @Sendable (String) -> Bool
    var now: () -> Date = { Date() }

    private var loadTask: Task<Void, Never>?
    private var loadedRevision = -1

    init(load: @escaping @Sendable () -> [OutboxItem], screenshot: @escaping @Sendable (OutboxItem) -> Data?,
         discard: @escaping @Sendable (String) -> Bool) {
        self.load = load
        self.screenshot = screenshot
        self.discard = discard
    }

    /// The app's own: the network's outbox.
    static func live() -> SavedReportsModel {
        let network = OutboxCoordinator.shared.network()
        return SavedReportsModel(load: { network.savedReports() }, screenshot: { network.savedScreenshot($0) },
                                 discard: { network.discardSavedReport(id: $0) })
    }

    /// Reads the list if the outbox changed since.
    func refresh(revision: Int) {
        guard revision != loadedRevision else { return }
        loadedRevision = revision
        reload()
    }

    func reload() {
        loadTask?.cancel()
        let load = load
        let screenshot = screenshot
        let known = Set(thumbnails.keys)
        loadTask = Task { [weak self] in
            let (items, images) = await Task.detached(priority: .userInitiated) { () -> ([OutboxItem], [String: UIImage]) in
                let items = load()
                var images: [String: UIImage] = [:]
                for item in items where !known.contains(item.id) {
                    if let data = screenshot(item), let image = SavedReportsModel.thumbnail(data) { images[item.id] = image }
                }
                return (items, images)
            }.value
            guard let self, !Task.isCancelled else { return }
            // Newest first, as the server's list.
            self.rows = items.reversed().map {
                SavedReportRow(id: $0.id, comment: $0.comment, createdAt: $0.createdAt, hasScreenshot: $0.hasScreenshot)
            }
            var kept = self.thumbnails.filter { key, _ in items.contains { $0.id == key } }
            kept.merge(images) { _, new in new }
            self.thumbnails = kept
        }
    }

    /// "Discard" confirmed: deleted, and the list read again.
    func confirmDiscard(_ row: SavedReportRow) {
        rows.removeAll { $0.id == row.id }
        thumbnails[row.id] = nil
        let discard = discard
        let id = row.id
        Task { [weak self] in
            let deleted = await Task.detached(priority: .userInitiated) { discard(id) }.value
            // Not deleted (it was being sent at that moment, so it arrives): read the list again.
            if !deleted { self?.reload() }
        }
    }

    func clear() {
        loadTask?.cancel()
        rows = []
        thumbnails = [:]
        loadedRevision = -1
    }

    /// The JPEG cut down to 216 px on its long side (enough for a 72 pt card at 3×).
    nonisolated static func thumbnail(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 216,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// "Just now", "5 min ago", "3 hr ago", "2 days ago" (`spoken`: "5 minutes ago").
    nonisolated static func age(_ date: Date, now: Date, spoken: Bool = false) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 60 else { return PintivStrings.justNow }
        let minutes = PintivNumber.int(seconds / 60)
        if minutes < 60 { return spoken ? PintivStrings.minutesAgoSpoken(minutes) : PintivStrings.minutesAgo(minutes) }
        let hours = minutes / 60
        if hours < 24 { return spoken ? PintivStrings.hoursAgoSpoken(hours) : PintivStrings.hoursAgo(hours) }
        return PintivStrings.daysAgo(hours / 24)
    }
}

/// "Waiting to send · 2" (or "Sent"): the small grey header over a part of the list.
struct MyFeedbackSectionHeader: View {
    let text: String
    let accessibilityText: String
    let theme: PintivTheme
    let identifier: String

    var body: some View {
        Text(text)
            .pinsFont(13, .medium, .footnote)
            .foregroundColor(Color(theme.onSurfaceVariant))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Text(accessibilityText))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }
}

/// One saved report's card: its thumbnail, the grey "Waiting to send" chip and its age, the
/// comment, then "Sends when you're back online" and Discard. Tapping the card does nothing (there
/// is no thread until it's sent).
struct SavedReportCard: View {
    let row: SavedReportRow
    let thumbnail: UIImage?
    let now: Date
    let theme: PintivTheme
    let onDiscard: () -> Void
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if row.hasScreenshot { thumbnailView }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    WaitingChip(theme: theme)
                    Text(SavedReportsModel.age(row.createdAt, now: now))
                        .accessibilityLabel(Text(SavedReportsModel.age(row.createdAt, now: now, spoken: true)))
                        .pinsFont(12, .regular, .caption1)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .lineLimit(1)
                        .accessibilityIdentifier("pintiv.myFeedback.saved.age")
                }
                .accessibilityElement(children: .combine)
                Text(row.comment)
                    .pinsFont(15, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .center, spacing: 8) {
                    Text(PintivStrings.sendsWhenOnline)
                        .pinsFont(13, .regular, .footnote)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(action: onDiscard) {
                        Text(PintivStrings.discard)
                            .pinsFont(13, .medium, .footnote)
                            .foregroundColor(Color(theme.brandText))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -12)
                    .accessibilityLabel(Text(PintivStrings.discardSavedAccessibility))
                    .accessibilityIdentifier("pintiv.myFeedback.saved.discard")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(theme.surfaceContainer)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pintiv.myFeedback.saved")
    }

    private var thumbnailView: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack {
            shape.fill(Color(theme.surface))
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 48, height: 72)
                    .clipped()
            }
        }
        .frame(width: 48, height: 72)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(theme.outlineVariant), lineWidth: 1 / max(1, displayScale)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(MyFeedbackStrings.thumbnailLabel))
        .accessibilityIdentifier("pintiv.myFeedback.saved.thumbnail")
    }
}

/// The grey "Waiting to send" chip with the cloud-off icon.
struct WaitingChip: View {
    let theme: PintivTheme

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "icloud.slash")
                .font(.system(size: 11, weight: .medium))
                .accessibilityHidden(true)
            Text(PintivStrings.waitingToSend)
                .pinsFont(12, .medium, .caption1)
                .lineLimit(1)
        }
        .foregroundColor(Color(theme.onSurfaceVariant))
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(theme.onSurfaceVariant).opacity(0.12)))
        .accessibilityIdentifier("pintiv.myFeedback.saved.chip")
    }
}
