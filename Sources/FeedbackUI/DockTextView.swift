import SwiftUI
import UIKit

/// The dock's comment field, a UIKit text view (SwiftUI's `TextEditor` with `@FocusState`
/// cost more main-thread time on the keyboard's way up and down). One line that grows to
/// `maxLines`, Return adds a line, and the keyboard comes up when `focusRequest` changes.
struct DockTextView: UIViewRepresentable {
    @Binding var text: String
    /// Bumped to put the keyboard on the field.
    let focusRequest: Int
    let theme: PintivTheme
    let limit: Int
    /// The field's height for its text, in points (capped at `maxLines`).
    @Binding var height: CGFloat
    static let maxLines: CGFloat = 5

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: DockTextView
        var lastFocusRequest = Int.min
        var measuredWidth: CGFloat = -1

        init(_ parent: DockTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            var value = textView.text ?? ""
            if value.count > parent.limit {
                value = String(value.prefix(parent.limit))
                textView.text = value
            }
            if parent.text != value { parent.text = value }
            DockTextView.updateHeight(textView, binding: parent.$height)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = UIFont.preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = theme.onSurface
        view.tintColor = theme.onSurface
        view.textContainerInset = UIEdgeInsets(top: 9, left: 0, bottom: 9, right: 0)
        view.textContainer.lineFragmentPadding = 5
        view.isScrollEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = DockStrings.fieldLabel
        view.accessibilityIdentifier = "pintiv.composer.comment"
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
        // Measured again only when the text was set here or the width changed (typing measures
        // in `textViewDidChange`).
        if changed || context.coordinator.measuredWidth != view.bounds.width {
            context.coordinator.measuredWidth = view.bounds.width
            DockTextView.updateHeight(view, binding: $height)
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            // A moment later (50 ms): the field is in its window by then, and the keyboard's work
            // runs as its own main-thread turn, never in one block with the dock's first layout.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak view] in
                guard let view, view.window != nil, !view.isFirstResponder else { return }
                view.becomeFirstResponder()
            }
        }
    }

    /// The height for the text, from one line to `maxLines` (scrolling past it). Off-layout.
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
