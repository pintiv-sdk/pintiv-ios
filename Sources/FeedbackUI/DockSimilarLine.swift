import FeedbackNetwork
import SwiftUI

/// "Sounds like…": on top of the dock, "Sounds like", the top similar
/// match's first line, and "▲ n · Upvote". Shows only once there's a match
/// (`ComposerModel.dockSimilarItem`). Upvote adds the person's vote to that item instead of
/// sending the comment (the session drops the comment, with Undo for 5 seconds).
struct DockSimilarLine: View {
    @ObservedObject var model: ComposerModel
    let item: SimilarItem
    let theme: PintivTheme

    @ScaledMetric(relativeTo: .footnote) private var buttonHeight: CGFloat = 28

    var body: some View {
        let state = DockSimilarLineState(item: item, status: model.statusName(of: item),
                                         upvotingId: model.dockUpvotingId)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: SimilarStrings.dockPrefix)
                    .font(.caption)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .lineLimit(1)
                Text(verbatim: SimilarStrings.firstLine(item.preview))
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Color(theme.onSurface))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            upvoteButton(state)
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
        .accessibilityValue(state.isUpvoted ? SimilarStrings.upvoted : "")
        .accessibilityAction(named: Text(SimilarStrings.upvote)) {
            PintivFailSafe.run(.sheet) { if state.canUpvote { model.upvoteSimilar(item.id) } }
        }
        .accessibilityIdentifier("pintiv.dock.similar")
    }

    /// "▲ 5 · Upvote": an outlined capsule in the primary color.
    private func upvoteButton(_ state: DockSimilarLineState) -> some View {
        Button {
            PintivFailSafe.run(.sheet) { model.upvoteSimilar(item.id) }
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
                Text(verbatim: SimilarStrings.dockUpvoteTitle(state.count))
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundColor(Color(state.isUpvoted ? theme.onPrimary : theme.accentText))
            .padding(.horizontal, 12)
            .frame(minWidth: 44, minHeight: max(30, buttonHeight))
            .background(Capsule().fill(Color(state.isUpvoted ? theme.primary : theme.surface)))
            .overlay(Capsule().stroke(Color(theme.primary), lineWidth: 1.5))
            .contentShape(Capsule())
            .fixedSize()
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
