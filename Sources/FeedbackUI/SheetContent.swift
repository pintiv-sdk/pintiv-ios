import SwiftUI
import UIKit

/// The bottom sheet's SwiftUI content: the composer (states 3, 4, 6 and 8), success (state 7) or
/// sign-in (state 4b). It reports its natural height so the overlay sizes the sheet to it.
struct SheetRootView: View {
    @ObservedObject var model: ComposerModel
    let theme: PintivTheme
    /// The content's natural height, in points (without the grabber or the bottom inset).
    let onHeightChange: (CGFloat) -> Void
    /// The thumbnail was tapped: the overlay opens the review.
    let onReview: () -> Void

    @State private var headingHeight: CGFloat = 0
    @State private var bodyHeight: CGFloat = 0

    /// The composer's heading stays above the scrolling part (§A5): with the keyboard up, the
    /// comment field and what follows scroll under it.
    private var showsPinnedHeading: Bool {
        !model.isLowered && ComposerView.showsComposer(model)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.isLowered {
                LoweredSheetBar(model: model, theme: theme)
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: SheetHeightKey.self, value: geometry.size.height)
                    })
                Spacer(minLength: 0)
            } else {
                if showsPinnedHeading {
                    ComposerHeading(isFailure: model.stage == .failure, theme: theme)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                        .padding(.bottom, 8)
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: SheetHeadingHeightKey.self, value: geometry.size.height)
                        })
                }
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        content(proxy: proxy)
                            .padding(.horizontal, 24)
                            .padding(.top, showsPinnedHeading ? 12 : 8)
                            .padding(.bottom, 16)
                            .background(GeometryReader { geometry in
                                Color.clear.preference(key: SheetHeightKey.self, value: geometry.size.height)
                            })
                    }
                }
            }
        }
        .onPreferenceChange(SheetHeightKey.self) { height in
            bodyHeight = height
            onHeightChange(height + (showsPinnedHeading ? headingHeight : 0))
        }
        .onPreferenceChange(SheetHeadingHeightKey.self) { height in
            headingHeight = height
            if showsPinnedHeading, bodyHeight > 0 { onHeightChange(height + bodyHeight) }
        }
        .foregroundColor(Color(theme.onSurface))
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func content(proxy: ScrollViewProxy) -> some View {
        switch (model.stage, model.screen) {
        case (.success, _):
            SuccessView(theme: theme)
        case (.upvoted, _):
            SimilarUpvotedView(theme: theme)
        case (_, .signIn):
            if let signIn = model.signIn {
                SignInSheetView(model: signIn, theme: theme)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("pintiv.signIn")
            }
        default:
            ComposerView(model: model, theme: theme, scrollProxy: proxy, onReview: onReview)
        }
    }
}

private struct SheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct SheetHeadingHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The failure banner (state 8) and "What could we improve here?", kept above the scrolling part.
struct ComposerHeading: View {
    let isFailure: Bool
    let theme: PintivTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if isFailure { FailureBanner(theme: theme) }
            Text(PintivStrings.composerTitle)
                .font(.title2)
                .foregroundColor(Color(theme.onSurface))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("pintiv.composer.title")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: The lowered sheet (frame 8)

/// The sheet lowered to a bar: "Your feedback", one line of what's typed, and Continue. The whole
/// bar is one button (VoiceOver reads it as one) that brings the full sheet back.
struct LoweredSheetBar: View {
    @ObservedObject var model: ComposerModel
    let theme: PintivTheme

    var body: some View {
        let preview = model.loweredPreview
        Button(action: { model.restore() }) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ComposerSheetStrings.barTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Color(theme.onSurface))
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundColor(Color(theme.onSurfaceVariant))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(ComposerSheetStrings.continueTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Color(theme.onPrimary))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 20)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(Color(theme.primary)))
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview.isEmpty ? ComposerSheetStrings.barTitle
                            : "\(ComposerSheetStrings.barTitle), \(preview)")
        .accessibilityHint(ComposerSheetStrings.barHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(ComposerSheetStrings.continueTitle)) { model.restore() }
        .accessibilityIdentifier("pintiv.composer.lowered")
    }
}

// MARK: The composer

/// States 3 and 4 (and 6 and 8, which are the composer sending or failed).
struct ComposerView: View {
    @ObservedObject var model: ComposerModel
    /// O1: whether the device has no connection while the sheet shows.
    @ObservedObject var reachability = PintivReachability.shared
    let theme: PintivTheme
    let scrollProxy: ScrollViewProxy
    let onReview: () -> Void

    @FocusState private var commentFocused: Bool
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isFailure: Bool { model.stage == .failure }
    private var showsThumbnail: Bool { model.isExpanded && model.hasScreenshot }

    /// Whether the sheet shows the composer (rather than success, upvoted or sign-in): its heading
    /// is then pinned above the scrolling part by `SheetRootView`.
    @MainActor
    static func showsComposer(_ model: ComposerModel) -> Bool {
        switch (model.stage, model.screen) {
        case (.success, _), (.upvoted, _), (_, .signIn): return false
        default: return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            screenshotAndComment
            if model.stage == .editing && !model.similarItems.isEmpty {
                SimilarCard(model: model, theme: theme)
            }
            if model.isExpanded && !isFailure {
                typeChips
                getUpdatesRow
            }
            if reachability.isOffline && model.stage == .editing && model.screen == .composer {
                OfflineNote(theme: theme)
            }
            actions
            if model.isExpanded && !isFailure && !model.isSending {
                Text(model.footer)
                    .font(.caption)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pintiv.composer.footer")
            }
            if model.showsPoweredBy {
                PoweredByFooter(theme: theme)
                    .padding(.top, -8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(model.hasScreenshot ? "pintiv.composer" : "pintiv.composer.textOnly")
        .onChange(of: commentFocused) { focused in
            guard focused else { return }
            model.expand()
            // Once the sheet has grown with the keyboard, keep the field in view.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if reduceMotion {
                    scrollProxy.scrollTo(CommentAnchor.id, anchor: .top)
                } else {
                    withAnimation(.easeOut(duration: 0.2)) { scrollProxy.scrollTo(CommentAnchor.id, anchor: .top) }
                }
            }
        }
    }

    // MARK: Thumbnail and comment

    private var screenshotAndComment: some View {
        HStack(alignment: .top, spacing: 16) {
            if showsThumbnail, let screenshot = model.screenshot {
                VStack(spacing: 4) {
                    Thumbnail(image: screenshot.paintedImage, pin: model.pin, theme: theme, onTap: onReview)
                    removeScreenshotButton
                }
            }
            commentField
        }
    }

    /// "Remove" under the thumbnail (every mode, frame 6b): sends without the screenshot.
    private var removeScreenshotButton: some View {
        Button(action: { model.removeScreenshotFromComposer() }) {
            RemoveScreenshotLabel(theme: theme)
        }
        .buttonStyle(PressableStyle())
        .disabled(model.isSending || model.isFinished)
        .accessibilityLabel(PintivStrings.removeScreenshot)
        .accessibilityHint(PintivStrings.removeScreenshotHint)
        .accessibilityIdentifier("pintiv.composer.removeScreenshot")
    }

    private var commentHeight: CGFloat {
        let base: CGFloat = model.isExpanded ? 182 : 112
        return sizeCategory.isAccessibilityCategory ? base * 2 : base
    }

    private var commentField: some View {
        ZStack(alignment: .topLeading) {
            if model.comment.isEmpty {
                Text(PintivStrings.commentPlaceholder)
                    .font(.body)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .accessibilityHidden(true)
            }
            TextEditor(text: $model.comment)
                .font(.body)
                .foregroundColor(Color(theme.onSurface))
                .focused($commentFocused)
                .pintivHidesEditorBackground()
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .disabled(model.isSending || model.isFinished)
                .accessibilityLabel(PintivStrings.commentLabel)
                .accessibilityHint(model.comment.isEmpty ? "\(PintivStrings.commentHint) \(PintivStrings.commentPlaceholder)" : "")
                .accessibilityValue(model.comment.count >= ComposerModel.commentLimit - 200
                    ? "\(model.comment), \(PintivStrings.characterCount(model.comment.count, limit: ComposerModel.commentLimit))"
                    : model.comment)
                .accessibilityIdentifier("pintiv.composer.comment")
        }
        .frame(maxWidth: .infinity, minHeight: commentHeight, maxHeight: commentHeight, alignment: .topLeading)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color(commentFocused ? theme.primary : theme.outline), lineWidth: commentFocused ? 2 : 1)
        )
        .overlay(characterCounter, alignment: .bottomTrailing)
        .id(CommentAnchor.id)
    }

    @ViewBuilder
    private var characterCounter: some View {
        if model.comment.count >= ComposerModel.commentLimit - 200 {
            Text("\(model.comment.count)/\(ComposerModel.commentLimit)")
                .font(.caption2)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .padding(6)
                .accessibilityHidden(true)
        }
    }

    // MARK: Type chips

    @ViewBuilder
    private var typeChips: some View {
        let chips = Group {
            TypeChip(title: PintivStrings.typeIdea, selected: model.type == .idea, theme: theme,
                     identifier: "pintiv.composer.type.idea") { model.choose(.idea) }
            TypeChip(title: PintivStrings.typeProblem, selected: model.type == .problem, theme: theme,
                     identifier: "pintiv.composer.type.problem") { model.choose(.problem) }
        }
        if sizeCategory.isAccessibilityCategory {
            VStack(alignment: .leading, spacing: 8) { chips }
        } else {
            HStack(spacing: 8) { chips }
        }
    }

    // MARK: Get updates

    private var getUpdatesRow: some View {
        Button(action: { model.openSignIn() }) {
            HStack(spacing: 0) {
                Image(systemName: model.isSignedIn ? "bell.badge" : "bell")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundColor(Color(theme.onSurface))
                    .frame(width: 24, height: 24)
                    .padding(.trailing, 16)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.isSignedIn ? PintivStrings.getUpdatesSignedIn : PintivStrings.getUpdatesTitle)
                        .font(.body)
                        .foregroundColor(Color(theme.onSurface))
                    Text(model.isSignedIn ? PintivStrings.getUpdatesSignedInSubtitle : PintivStrings.getUpdatesSubtitle)
                        .font(.caption)
                        .foregroundColor(Color(theme.onSurfaceVariant))
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: model.isSignedIn ? "checkmark" : "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color(model.isSignedIn ? theme.primary : theme.onSurface))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(theme.surfaceContainer)))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PressableStyle())
        .disabled(model.isSignedIn || model.isSending)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.isSignedIn ? PintivStrings.getUpdatesSignedIn : PintivStrings.getUpdatesTitle)
        .accessibilityHint(model.isSignedIn ? "" : PintivStrings.getUpdatesSubtitle)
        .accessibilityAddTraits(model.isSignedIn ? [] : .isButton)
        .accessibilityIdentifier("pintiv.composer.getUpdates")
    }

    // MARK: Send, Try again, Close

    @ViewBuilder
    private var actions: some View {
        if isFailure {
            HStack(spacing: 8) {
                FilledButton(title: PintivStrings.tryAgain, theme: theme, enabled: model.canSend,
                             identifier: "pintiv.composer.tryAgain", action: model.send)
                Button(action: model.closeKeepingDraft) {
                    Text(PintivStrings.close)
                        .font(.body.weight(.semibold))
                        .foregroundColor(Color(theme.primary))
                        .padding(.horizontal, 24)
                        .frame(minHeight: 56)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityHint(PintivStrings.closeHint)
                .accessibilityIdentifier("pintiv.composer.close")
            }
        } else if case .sending(let still) = model.stage {
            HStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.primary)))
                Text(still ? PintivStrings.stillSending : PintivStrings.sending)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Color(theme.onPrimaryContainer))
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Capsule().fill(Color(theme.primaryContainer)))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("pintiv.composer.sending")
        } else {
            FilledButton(title: PintivStrings.send, theme: theme, enabled: model.canSend,
                         identifier: "pintiv.composer.send", action: model.send)
                .accessibilityHint(model.canSend ? "" : PintivStrings.sendDisabledHint)
        }
    }
}

private enum CommentAnchor {
    static let id = "pintiv.comment"
}

/// "Remove" under the thumbnail (6b): the word sits directly under "Review"; the rest of the
/// 44 pt tap area is below it, not around it.
struct RemoveScreenshotLabel: View {
    let theme: PintivTheme

    var body: some View {
        Text(PintivStrings.removeScreenshotShort)
            .font(.caption.weight(.semibold))
            .foregroundColor(Color(theme.readablePrimary))
            .frame(minWidth: Thumbnail.width, minHeight: 44, alignment: .top)
            .contentShape(Rectangle())
    }
}

/// The screenshot's thumbnail with its pin, and "Review" under it.
struct Thumbnail: View {
    let image: UIImage
    let pin: CGPoint?
    let theme: PintivTheme
    let onTap: () -> Void

    static let width: CGFloat = 72

    private var height: CGFloat { Self.height(for: image.size) }

    /// The screenshot's own proportions at 72 pt wide (a landscape one is short), within reason.
    static func height(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return 160 }
        return min(200, max(24, (width * size.height / size.width).rounded()))
    }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: Self.width, height: height)
                    .overlay(pinMark)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(theme.outlineVariant), lineWidth: 1))
                Text(PintivStrings.review)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Color(theme.readablePrimary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(PintivStrings.review), \(PintivStrings.thumbnailLabel)")
        .accessibilityHint(PintivStrings.thumbnailHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("pintiv.composer.thumbnail")
    }

    @ViewBuilder
    private var pinMark: some View {
        if let pin {
            GeometryReader { geometry in
                let markHeight: CGFloat = 16
                let markWidth = markHeight * PintivPinPath.designSize.width / PintivPinPath.designSize.height
                PintivPinMark(color: Color(theme.primary), edge: 1)
                    .frame(width: markWidth, height: markHeight)
                    .position(x: pin.x * geometry.size.width, y: pin.y * geometry.size.height - markHeight / 2)
            }
        }
    }
}

/// An M3 filter chip: outlined, or tonal with a check when selected.
struct TypeChip: View {
    let title: String
    let selected: Bool
    let theme: PintivTheme
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(Color(selected ? theme.onPrimaryContainer : theme.onSurfaceVariant))
            .padding(.leading, selected ? 8 : 16)
            .padding(.trailing, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(selected ? theme.primaryContainer : .clear)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(theme.outlineVariant), lineWidth: selected ? 0 : 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }
}

/// The filled primary button (Send, Try again), with M3's disabled look.
struct FilledButton: View {
    let title: String
    let theme: PintivTheme
    let enabled: Bool
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundColor(enabled ? Color(theme.onPrimary) : Color(theme.onSurface).opacity(0.38))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Capsule().fill(enabled ? Color(theme.primary) : Color(theme.onSurface).opacity(0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .accessibilityIdentifier(identifier)
    }
}

/// State 8's banner.
struct FailureBanner: View {
    let theme: PintivTheme

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 20))
                .accessibilityHidden(true)
            Text(PintivStrings.failure)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundColor(Color(theme.onErrorContainer))
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(theme.errorContainer)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pintiv.composer.error")
    }
}

/// State 7.
struct SuccessView: View {
    let theme: PintivTheme

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle().fill(Color(theme.primaryContainer)).frame(width: 72, height: 72)
                Image(systemName: "checkmark")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(Color(theme.onPrimaryContainer))
            }
            .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(PintivStrings.successTitle)
                    .font(.title)
                    .foregroundColor(Color(theme.onSurface))
                Text(PintivStrings.successBody)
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
        .accessibilityIdentifier("pintiv.success")
    }
}

/// Dims a little while pressed (no animation needed for Reduce Motion: it is an opacity change).
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension View {
    /// TextEditor's own background off, so the sheet's shows (iOS 16 has an API; iOS 15 uses the
    /// appearance proxy, set once on first use for pintiv's text views only).
    @ViewBuilder
    func pintivHidesEditorBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden).background(Color.clear)
        } else {
            self.background(Color.clear).onAppear { PintivTextViewAppearance.apply() }
        }
    }
}

/// iOS 15 only: TextEditor's UITextView is opaque by default; clear it for pintiv's overlay window
/// only (appearance scoped to pintiv's window class, so the host app's text views are untouched).
enum PintivTextViewAppearance {
    @MainActor private static var applied = false

    @MainActor
    static func apply() {
        guard !applied else { return }
        applied = true
        UITextView.appearance(whenContainedInInstancesOf: [PintivOverlayWindow.self]).backgroundColor = .clear
    }
}

// MARK: The sheet's container

/// The sheet's handle for VoiceOver: "Lower" and "Expand" as custom actions, and the swipe up or
/// down of an adjustable element doing the same.
final class SheetHandleView: UIView {
    var onLower: (() -> Bool)?
    var onExpand: (() -> Bool)?

    /// Shows the handle to VoiceOver with the action that applies now (`lowered`: Expand; else
    /// Lower), or hides it when the sheet can't be lowered.
    func configure(canLower: Bool, isLowered: Bool) {
        let active = canLower || isLowered
        isAccessibilityElement = active
        guard active else {
            accessibilityCustomActions = nil
            return
        }
        let action = isLowered
            ? UIAccessibilityCustomAction(name: ComposerSheetStrings.expand) { [weak self] _ in self?.onExpand?() ?? false }
            : UIAccessibilityCustomAction(name: ComposerSheetStrings.lower) { [weak self] _ in self?.onLower?() ?? false }
        accessibilityCustomActions = [action]
    }

    override func accessibilityIncrement() { _ = onExpand?() }

    override func accessibilityDecrement() { _ = onLower?() }
}

/// The bottom sheet: a rounded surface with a grabber, hosting `SheetRootView`. The overlay sizes
/// it to its content and lifts it with the keyboard.
final class SheetContainerView: UIView {
    /// The grabber's band at the top, above the content.
    static let grabberArea: CGFloat = 24

    private let grabber = UIView()
    /// The top band around the grabber: what VoiceOver reads as the handle, with "Lower" or
    /// "Expand" when the sheet can be lowered (frame 8). Hidden from VoiceOver otherwise.
    let handle = SheetHandleView()
    private(set) var host: UIHostingController<SheetRootView>?
    /// Space kept free at the bottom of the content (the home indicator, when no keyboard).
    var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { setNeedsLayout() } }
    }

    init(theme: PintivTheme) {
        super.init(frame: .zero)
        backgroundColor = theme.surface
        layer.cornerRadius = 28
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: -2)
        grabber.backgroundColor = theme.onSurfaceVariant.withAlphaComponent(0.4)
        grabber.layer.cornerRadius = 2
        grabber.isAccessibilityElement = false
        grabber.isUserInteractionEnabled = false
        handle.isAccessibilityElement = false
        handle.accessibilityLabel = ComposerSheetStrings.handleLabel
        handle.accessibilityTraits = [.adjustable]
        handle.accessibilityIdentifier = "pintiv.sheet.handle"
        addSubview(handle)
        addSubview(grabber)
        accessibilityViewIsModal = false
        accessibilityIdentifier = "pintiv.sheet"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var hasContent: Bool { host != nil }

    /// Shows `content`, as a child of `parent` (so SwiftUI gets its environment and traits).
    func show(_ content: SheetRootView, in parent: UIViewController) {
        if let host {
            host.rootView = content
            return
        }
        let controller = UIHostingController(rootView: content)
        controller.view.backgroundColor = .clear
        parent.addChild(controller)
        addSubview(controller.view)
        controller.didMove(toParent: parent)
        host = controller
        setNeedsLayout()
    }

    /// Removes the hosted content (when the overlay closes).
    func removeContent() {
        guard let host else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        self.host = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        grabber.frame = CGRect(x: bounds.midX - 16, y: 10, width: 32, height: 4)
        handle.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.grabberArea)
        host?.view.frame = CGRect(x: 0, y: Self.grabberArea, width: bounds.width,
                                  height: max(0, bounds.height - Self.grabberArea - bottomInset))
    }
}
