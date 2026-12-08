import FeedbackNetwork
import SwiftUI

/// Frame 2's "Similar on this screen" card: a tinted card with up to 3 items, each with its
/// preview, its status name (when the config knows it) and an upvote button with the count.
struct SimilarCard: View {
    @ObservedObject var model: ComposerModel
    let theme: PintivTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(SimilarStrings.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Color(theme.onSurface))
                    .accessibilityAddTraits(.isHeader)
                Text(SimilarStrings.subtitle)
                    .font(.caption)
                    .foregroundColor(Color(theme.onSurfaceVariant))
            }
            .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(model.similarItems.enumerated()), id: \.element.id) { index, item in
                SimilarRow(item: item, status: model.statusName(of: item), index: index, theme: theme,
                           busy: model.upvotingId == item.id, enabled: model.upvotingId == nil && !model.isSending) {
                    model.upvoteSimilar(item.id)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(theme.primaryContainer).opacity(0.6)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pintiv.similar")
    }
}

/// One similar item: its text and status, and the upvote button.
private struct SimilarRow: View {
    let item: SimilarItem
    let status: String?
    let index: Int
    let theme: PintivTheme
    let busy: Bool
    let enabled: Bool
    let onUpvote: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.preview)
                    .font(.subheadline)
                    .foregroundColor(Color(theme.onSurface))
                    .lineLimit(3)
                if let status {
                    Text(status)
                        .font(.caption)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            upvoteButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(theme.surface)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pintiv.similar.item.\(index)")
    }

    private var upvoteButton: some View {
        Button(action: onUpvote) {
            VStack(spacing: 0) {
                if busy {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.primary)))
                } else {
                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(theme.primary))
                    Text(verbatim: "\(item.upvotes)")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(Color(theme.onSurface))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(minWidth: 48, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(Color(item.upvoted ? theme.primaryContainer : theme.surface)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(theme.outlineVariant), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SimilarStrings.upvoteLabel(item.upvotes))
        .accessibilityHint(SimilarStrings.upvoteHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("pintiv.similar.upvote.\(index)")
    }
}

/// After an upvote: says so, then the sheet closes on its own (as state 7 does after a send).
struct SimilarUpvotedView: View {
    let theme: PintivTheme

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle().fill(Color(theme.primaryContainer)).frame(width: 72, height: 72)
                Image(systemName: "arrowtriangle.up.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(Color(theme.onPrimaryContainer))
            }
            .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(SimilarStrings.upvotedTitle)
                    .font(.title)
                    .foregroundColor(Color(theme.onSurface))
                Text(SimilarStrings.upvotedBody)
                    .font(.subheadline)
                    .foregroundColor(Color(theme.onSurfaceVariant))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pintiv.similar.upvoted")
    }
}
