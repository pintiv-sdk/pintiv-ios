import FeedbackNetwork
import SwiftUI
import UIKit

// The thread's views for answers and trust: the fixed chip and the update line
// (design: Flow 13, frame 2), the "New" badge on a team reply (Flow 12, frame 2), and the
// long-press bar of quick reactions with its full picker (Flow 17, frame 1).

/// The fixed chip's and the update line's green (the design's `#15803D` on `#DCF7E4`), lighter on
/// a dark green in dark mode.
enum FixedColors {
    static let text = PintivTheme.dynamic(light: 0x15803D, dark: 0x86EFAC)
    static let fill = PintivTheme.dynamic(light: 0xDCF7E4, dark: 0x173D26)
}

/// The status chip of a fixed item: "Fixed in 6.0.4" (or "Fixed"), green.
struct FixedStatusChip: View {
    let text: String

    var body: some View {
        Text(text)
            .pinsFont(12, .medium, .caption1)
            .foregroundColor(Color(FixedColors.text))
            .lineLimit(2)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(FixedColors.fill)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(PinsStrings.statusLabel): \(text)")
            .accessibilityIdentifier("pintiv.thread.status")
    }
}

/// "You’re on 6.0.3. Update the app to get the fix.": a light green band the card's full width,
/// under the header. `inset` is the card's own padding, which the band reaches across.
struct FixUpdateLine: View {
    let text: String
    let inset: CGFloat
    let onShown: () -> Void

    var body: some View {
        Text(text)
            .pinsFont(13, .regular, .footnote)
            .foregroundColor(Color(FixedColors.text))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color(FixedColors.fill))
            .padding(.horizontal, -inset)
            .accessibilityIdentifier("pintiv.thread.updateLine")
            .onAppear { PintivFailSafe.run(.pins) { onShown() } }
    }
}

/// "New" on a team reply that came since the person last looked: white on a brand capsule.
struct NewReplyBadge: View {
    let theme: PintivTheme

    var body: some View {
        Text(PinsStrings.newBadge)
            .pinsFont(11, .semibold, .caption2)
            .foregroundColor(Color(theme.onPrimary))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color(theme.primary)))
            .fixedSize()
            .accessibilityIdentifier("pintiv.thread.reply.new")
    }
}

/// Where each message that takes a long press is, for the quick reactions' bar to sit above it.
struct QuickReactionAnchorKey: PreferenceKey {
    static var defaultValue: [ReactionTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [ReactionTarget: Anchor<CGRect>], nextValue: () -> [ReactionTarget: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The bar's laid-out size.
struct QuickReactionBarSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// A message that opens the quick reactions on a long press (0.45 s, as the system's menus), or
/// VoiceOver's "Quick reactions". While its bar is open it has the dashed brand outline on a
/// light tint.
struct QuickReactionPressable: ViewModifier {
    let target: ReactionTarget
    let isEnabled: Bool
    let isPressed: Bool
    let theme: PintivTheme
    /// How far the outline reaches past the message.
    var outset = EdgeInsets(top: 10, leading: 10, bottom: 6, trailing: 10)
    let onOpen: () -> Void

    static let minimumDuration: Double = 0.45

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .background(outline)
                .contentShape(Rectangle())
                .simultaneousGesture(LongPressGesture(minimumDuration: Self.minimumDuration, maximumDistance: 10)
                    .onEnded { _ in PintivFailSafe.run(.pins) { onOpen() } })
                .anchorPreference(key: QuickReactionAnchorKey.self, value: .bounds) { [target: $0] }
                .accessibilityAction(named: Text(PinsStrings.quickReactions)) { PintivFailSafe.run(.pins) { onOpen() } }
        } else {
            content
        }
    }

    @ViewBuilder
    private var outline: some View {
        if isPressed {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(theme.primary).opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(theme.primary), style: StrokeStyle(lineWidth: 2, dash: [4, 3])))
                .padding(EdgeInsets(top: -outset.top, leading: -outset.leading, bottom: -outset.bottom,
                                    trailing: -outset.trailing))
                .accessibilityHidden(true)
        }
    }
}

/// The long-press bar: a white capsule with a shadow, 👍 ❤️ 😂 🎉 🔥 👏 and + at the end.
struct QuickReactionBar: View {
    /// The six, with the message's state (a given one is tinted).
    let reactions: [PinReaction]
    let theme: PintivTheme
    let onPick: (PinReactionKey) -> Void
    let onMore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ForEach(reactions, id: \.key) { reaction in
                Button { onPick(reaction.key) } label: {
                    Text(reaction.emoji)
                        .pinsFont(22, .regular, .title2)
                        .background(Circle().fill(Color(reaction.reacted ? theme.primaryContainer : .clear)).padding(-4))
                        .frame(minHeight: 26)
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(PinsStrings.reactionLabel(reaction, showsCount: false))
                .accessibilityIdentifier("pintiv.thread.quickReaction.\(reaction.key.rawValue)")
            }
            Button(action: onMore) {
                Text("+")
                    .pinsFont(20, .semibold, .title3)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .frame(minHeight: 26)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(PinsStrings.allReactions)
            .accessibilityIdentifier("pintiv.thread.quickReaction.more")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color(theme.surface)))
        .shadow(color: Color(red: 4 / 255, green: 8 / 255, blue: 56 / 255).opacity(0.18), radius: 10, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PinsStrings.quickReactions)
        .accessibilityIdentifier("pintiv.thread.quickReactions")
    }
}

// The full picker (the bar's +) is EmojiPickerSheet (EmojiPickerViews.swift).

extension ReactionTarget: Identifiable {
    var id: String {
        switch self {
        case .feedback: return "feedback"
        case .reply(let id): return "reply." + id
        }
    }
}
