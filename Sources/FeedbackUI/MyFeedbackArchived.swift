import FeedbackNetwork
import SwiftUI

// My feedback › Archived: the list's last row, "Archived (n) ›", and the
// screen it opens: "‹ Archived", how long items stay on the list, and each item with its
// archive date, "On your list until …" and Restore.

/// "Archived (n) ›", the last row of My feedback, when anything is archived.
struct MyFeedbackArchivedRow: View {
    @ObservedObject var model: MyFeedbackModel
    let theme: PintivTheme

    var body: some View {
        if model.archivedCount > 0 {
            Button(action: model.openArchived) {
                HStack(spacing: 8) {
                    Text(OwnFeedbackStrings.archivedRow(model.archivedCount))
                        .pinsFont(15, .medium, .subheadline)
                        .foregroundColor(Color(theme.onSurface))
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("pintiv.myFeedback.archivedRow")
        }
    }
}

/// My feedback › Archived: the note, then the archived items, newest archived first.
struct MyFeedbackArchivedList: View {
    @ObservedObject var model: MyFeedbackModel
    let theme: PintivTheme
    @ObservedObject var thumbnails: MyFeedbackThumbnails

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let days = model.archivedKeptDays {
                    Text(OwnFeedbackStrings.keptNote(days: days))
                        .pinsFont(13, .regular, .footnote)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pintiv.myFeedback.archived.note")
                }
                if model.archivedItems.isEmpty {
                    Text(OwnFeedbackStrings.archivedEmpty)
                        .pinsFont(15, .regular, .subheadline)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
                let now = Date()
                ForEach(Array(model.archivedItems.enumerated()), id: \.element.id) { index, item in
                    MyFeedbackArchivedCard(item: item, now: now, theme: theme, thumbnails: thumbnails,
                                           restoring: model.restoring.contains(item.id),
                                           failed: model.restoreFailed.contains(item.id),
                                           onRestore: { model.restore(item) })
                        .accessibilityIdentifier("pintiv.myFeedback.archived.item.\(index)")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
        .accessibilityIdentifier("pintiv.myFeedback.archived")
    }
}

/// What an archived card shows, worked out without views (tested).
struct MyFeedbackArchivedInfo: Equatable {
    /// The archive date: "Dec 11" (with the year when it isn't this year's); nil without one.
    let archivedDate: String?
    /// "On your list until Mar 11"; nil without `listUntil`.
    let until: String?

    init(_ item: MyFeedbackItem, now: Date) {
        archivedDate = item.archivedAt.map { MyFeedbackDates.day($0, now: now) }
        until = item.listUntil.map { OwnFeedbackStrings.onListUntil(MyFeedbackDates.day($0, now: now)) }
    }
}

/// One archived item: its thumbnail (when the server sends one), the grey "Archived" chip and
/// its date, the comment, then "On your list until …" and Restore.
struct MyFeedbackArchivedCard: View {
    let item: MyFeedbackItem
    let now: Date
    let theme: PintivTheme
    @ObservedObject var thumbnails: MyFeedbackThumbnails
    let restoring: Bool
    let failed: Bool
    let onRestore: () -> Void

    var body: some View {
        let info = MyFeedbackArchivedInfo(item, now: now)
        HStack(alignment: .top, spacing: 12) {
            if let url = item.thumbnailURL {
                MyFeedbackThumbnailView(url: url, theme: theme, thumbnails: thumbnails)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(OwnFeedbackStrings.archivedChip)
                        .pinsFont(12, .medium, .caption1)
                        .lineLimit(1)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(theme.onSurfaceVariant).opacity(0.12)))
                    if let date = info.archivedDate {
                        Text(date)
                            .pinsFont(12, .regular, .caption1)
                            .foregroundColor(Color(theme.onSurfaceVariant))
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                Text(item.preview)
                    .pinsFont(15, .regular, .subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .center, spacing: 8) {
                    if let until = info.until {
                        Text(until)
                            .pinsFont(13, .regular, .footnote)
                            .foregroundColor(Color(theme.onSurfaceVariant))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button(action: onRestore) {
                        Text(OwnFeedbackStrings.restore)
                            .pinsFont(13, .medium, .footnote)
                            .foregroundColor(Color(theme.brandText))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(restoring)
                    .opacity(restoring ? 0.5 : 1)
                    .padding(.vertical, -12)
                    .accessibilityHint(Text(OwnFeedbackStrings.restoreHint))
                    .accessibilityIdentifier("pintiv.myFeedback.archived.restore")
                }
                if failed {
                    Text(OwnFeedbackStrings.restoreFailed)
                        .pinsFont(13, .regular, .footnote)
                        .foregroundColor(Color(theme.onErrorContainer))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pintiv.myFeedback.archived.restoreFailed")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(theme.surfaceContainer)))
        .accessibilityElement(children: .contain)
    }
}
