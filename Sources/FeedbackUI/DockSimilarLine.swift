import FeedbackNetwork
import SwiftUI

/// The similar-feedback line (as on the web's comment field): one line above the dock's field
/// with the top similar match, its status when the config knows it, and its upvote with the count.
/// Shows only once there's a match (`ComposerModel.dockSimilarItem`). Upvoting keeps the dock and
/// the comment; the button shows as upvoted with the new count.
struct DockSimilarLine: View {
    @ObservedObject var model: ComposerModel
    let item: SimilarItem
    let theme: PintivTheme

    @ScaledMetric(relativeTo: .footnote) private var buttonHeight: CGFloat = 28

    var body: some View {
        let state = DockSimilarLineState(item: item, status: model.statusName(of: item),
                                         upvotingId: model.dockUpvotingId)
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Text(verbatim: "\(SimilarStrings.dockPrefix) \(item.preview)")
                    .font(.footnote)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if let status = state.status {
                    Text(verbatim: status)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(Color(theme.onSurface))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(theme.surfaceContainer)))
                        // The status keeps its word; the preview gives way first.
                        .fixedSize()
                        .layoutPriority(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            upvoteButton(state)
        }
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
        .accessibilityValue(state.isUpvoted ? SimilarStrings.upvoted : "")
        .accessibilityAction(named: Text(SimilarStrings.upvote)) {
            PintivFailSafe.run(.sheet) { if state.canUpvote { model.upvoteSimilar(item.id) } }
        }
        .accessibilityIdentifier("pintiv.dock.similar")
    }

    private func upvoteButton(_ state: DockSimilarLineState) -> some View {
        Button {
            model.upvoteSimilar(item.id)
        } label: {
            HStack(spacing: 4) {
                if state.isBusy {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.primary)))
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.caption2)
                }
                Text(verbatim: "\(state.count)")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundColor(Color(state.isUpvoted ? theme.onPrimary : theme.accentText))
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: max(28, buttonHeight))
            .background(Capsule().fill(Color(state.isUpvoted ? theme.primary : .clear)))
            .overlay(Capsule().stroke(Color(theme.primary), lineWidth: 1.5))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(!state.canUpvote)
        .accessibilityLabel(SimilarStrings.dockUpvoteLabel(state.count, upvoted: state.isUpvoted))
        .accessibilityHint(SimilarStrings.dockUpvoteHint)
        .accessibilityIdentifier("pintiv.dock.similar.upvote")
    }
}

/// What the dock's similar line shows, apart from SwiftUI so tests can check it.
struct DockSimilarLineState: Equatable {
    let status: String?
    let count: Int
    let isUpvoted: Bool
    let isBusy: Bool
    let accessibilityLabel: String

    /// The upvote can be tapped: not already upvoted, and no upvote is being sent.
    var canUpvote: Bool { !isUpvoted && !isBusy }

    init(item: SimilarItem, status: String?, upvotingId: String?) {
        self.status = status
        count = max(0, item.upvotes)
        isUpvoted = item.upvoted
        isBusy = upvotingId != nil
        accessibilityLabel = SimilarStrings.dockLineLabel(preview: item.preview, status: status, count: count)
    }
}
