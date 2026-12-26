import FeedbackNetwork
import SwiftUI
import UIKit

// ⋯ › Edit on the person's own comment: the comment becomes a field bordered in the
// brand color, with the cursor at the end and the keyboard up, and Cancel (tonal) and Save
// (primary) under it on the right. The line under them says why a Save didn't go in.

/// The editor in place of the comment. Only this field takes the keyboard while it shows.
struct ThreadEditField: View {
    @ObservedObject var model: PinThreadModel
    let theme: PintivTheme
    @State private var height: CGFloat = 44

    private var saving: Bool { model.editState == .saving }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ThreadEditTextView(text: $model.editText, theme: theme, isEditable: !saving,
                               limit: PinThread.maxCommentLength, height: $height)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .padding(.horizontal, 7)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(theme.surface)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(theme.primary), lineWidth: 1.5))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(action: model.cancelEdit) {
                    pill(OwnFeedbackStrings.cancel, fill: theme.surfaceContainer, text: theme.onSurface)
                }
                .buttonStyle(PressableStyle())
                .disabled(saving)
                .accessibilityIdentifier("pintiv.thread.editCancel")
                // After a `409 edit_closed` there is nothing to save: Cancel goes back to reading.
                if model.editState != .closed {
                    Button(action: model.saveEdit) {
                        ZStack {
                            pill(OwnFeedbackStrings.save, fill: theme.primary, text: theme.onPrimary, edged: true)
                                .opacity(saving ? 0 : 1)
                            if saving {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: Color(theme.onPrimary)))
                                    .scaleEffect(0.7)
                                    .padding(.horizontal, 20)
                                    .background(Capsule().fill(Color(theme.primary))
                                        .modifier(AccentEdge(shape: Capsule(), fill: theme.primary, surface: theme.surface))
                                        .frame(height: 32))
                            }
                        }
                        .opacity(model.canSaveEdit || saving ? 1 : 0.38)
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!model.canSaveEdit)
                    .accessibilityLabel(OwnFeedbackStrings.save)
                    .accessibilityIdentifier("pintiv.thread.editSave")
                }
            }
            if let failure = model.editFailure {
                Text(failure)
                    .pinsFont(13, .regular, .footnote)
                    .foregroundColor(Color(theme.onErrorContainer))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("pintiv.thread.editFailed")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pintiv.thread.editor")
    }

    /// A 32-point capsule in a 44-point tap area: 14 pt medium text, 14 pt each side. `edged`: an
    /// accent fill, with its ink edge where it has under 3:1 on the card.
    private func pill(_ title: String, fill: UIColor, text: UIColor, edged: Bool = false) -> some View {
        Text(title)
            .pinsFont(14, .medium, .subheadline)
            .foregroundColor(Color(text))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(Capsule().fill(Color(fill)))
            // Save (the accent) on the card: its ink edge where it has under 3:1 there.
            .modifier(AccentEdge(shape: Capsule(), fill: fill, surface: theme.surface, shown: edged))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// The editor's text view (UIKit, as the dock's field: iOS 15 has no growing SwiftUI field): the
/// keyboard comes up once it is in its window, with the cursor after the last character. Grows
/// to `maxLines`, then scrolls.
struct ThreadEditTextView: UIViewRepresentable {
    @Binding var text: String
    let theme: PintivTheme
    var isEditable = true
    let limit: Int
    @Binding var height: CGFloat
    static let maxLines: CGFloat = 6

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ThreadEditTextView
        var focused = false
        var measuredWidth: CGFloat = -1

        init(_ parent: ThreadEditTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            var value = textView.text ?? ""
            if value.unicodeScalars.count > parent.limit {
                value = PinThreadModel.capped(value, max: parent.limit)
                textView.text = value
            }
            if parent.text != value { parent.text = value }
            ThreadEditTextView.updateHeight(textView, binding: parent.$height)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = EditTextView()
        // SwiftUI gives the view its width after the first update: measured again then, so a long
        // comment shows whole (up to `maxLines`) rather than as one clipped line.
        view.onWidthChange = { [weak coordinator = context.coordinator] view in
            guard let coordinator else { return }
            coordinator.measuredWidth = view.bounds.width
            ThreadEditTextView.updateHeight(view, binding: coordinator.parent.$height)
        }
        // The keyboard comes up once the field is in its window, with the cursor at the end:
        // also when the window comes after SwiftUI's first update.
        view.wantsFocus = isEditable
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15))
        view.adjustsFontForContentSizeCategory = true
        view.textColor = theme.onSurface
        view.tintColor = theme.onSurface
        view.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        view.textContainer.lineFragmentPadding = 5
        view.isScrollEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = OwnFeedbackStrings.editLabel
        view.accessibilityIdentifier = "pintiv.thread.editField"
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        var changed = false
        if view.text != text {
            view.text = text
            changed = true
        }
        if view.isEditable != isEditable { view.isEditable = isEditable }
        if changed || context.coordinator.measuredWidth != view.bounds.width {
            context.coordinator.measuredWidth = view.bounds.width
            ThreadEditTextView.updateHeight(view, binding: $height)
        }
        guard !context.coordinator.focused else { return }
        context.coordinator.focused = true
        (view as? EditTextView)?.focusSoon()
    }

    /// The editor's `UITextView`: reports width changes (to measure the text again) and takes
    /// the keyboard once it is in a window, with the cursor after the last character.
    final class EditTextView: UITextView {
        var onWidthChange: ((UITextView) -> Void)?
        /// Take the keyboard when the field is next in a window (once).
        var wantsFocus = false
        private var lastWidth: CGFloat = -1

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width != lastWidth else { return }
            lastWidth = bounds.width
            PintivFailSafe.run(.pins) { onWidthChange?(self) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { focusSoon() }
        }

        /// A moment later (50 ms), as the dock's field: the keyboard's work runs as its own
        /// main-thread turn, never in one block with the thread's layout.
        func focusSoon() {
            guard wantsFocus else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                PintivFailSafe.run(.pins) {
                    guard let self, self.wantsFocus, self.window != nil, self.isEditable else { return }
                    self.wantsFocus = false
                    if !self.isFirstResponder { self.becomeFirstResponder() }
                    let end = (self.text ?? "").utf16.count
                    self.selectedRange = NSRange(location: end, length: 0)
                    self.scrollRangeToVisible(self.selectedRange)
                }
            }
        }
    }

    /// The height for the text, from one line to `maxLines` (scrolling past it).
    static func updateHeight(_ view: UITextView, binding: Binding<CGFloat>) {
        let width = view.bounds.width
        guard width > 0 else { return }
        let line = view.font?.lineHeight ?? 20
        let insets = view.textContainerInset.top + view.textContainerInset.bottom
        let maxHeight = (line * maxLines + insets).rounded(.up)
        let fitted = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(maxHeight, max((line + insets).rounded(.up), fitted.rounded(.up)))
        let scrolls = fitted > maxHeight
        if view.isScrollEnabled != scrolls { view.isScrollEnabled = scrolls }
        if abs(binding.wrappedValue - height) > 0.5 {
            DispatchQueue.main.async { binding.wrappedValue = height }
        }
    }
}
