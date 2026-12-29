import SwiftUI
import UIKit

/// The dock's comment field, a UIKit text view (SwiftUI's `TextEditor` with `@FocusState`
/// cost more main-thread time on the keyboard's way up and down). One line that grows to
/// `maxLines`, Return adds a line, and the keyboard comes up when `focusRequest` changes, or when the
/// field starts showing another composer (`DockFieldView` keeps trying for a moment when the field
/// can't take it yet).
struct DockTextView: UIViewRepresentable {
    @Binding var text: String
    /// Bumped to put the keyboard on the field.
    let focusRequest: Int
    /// The composer's link to the field: cancelling a request reaches the field through it.
    let focus: DockFocus
    let theme: PintivTheme
    /// The text's color (and the cursor's: a field's cursor takes its text color).
    var textColor: UIColor? = nil
    let limit: Int
    /// The field's height for its text, in points (capped at `maxLines`).
    @Binding var height: CGFloat
    static let maxLines: CGFloat = 5

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: DockTextView
        /// The composer the field shows (the sheet keeps one field for every comment of an open).
        weak var focusOwner: DockFocus?
        var lastFocusRequest = Int.min
        var measuredWidth: CGFloat = -1

        init(_ parent: DockTextView) { self.parent = parent }

        /// Measures the field for its width (a field made with its text has none yet, so its first
        /// measure is skipped; it measures again once layout gives it one).
        func measure(_ view: UITextView) {
            measuredWidth = view.bounds.width
            DockTextView.updateHeight(view, binding: parent.$height)
        }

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

    func makeUIView(context: Context) -> DockFieldView {
        let view = DockFieldView()
        view.delegate = context.coordinator
        // A text put back in a new field (a kept draft, Undo) is measured once the field has its width,
        // not only when the person types: SwiftUI may give it the width without updating it again.
        view.onWidthChange = { [weak coordinator = context.coordinator] field in
            guard let coordinator, coordinator.measuredWidth != field.bounds.width else { return }
            coordinator.measure(field)
        }
        view.onMeasureNow = { [weak coordinator = context.coordinator] field in
            guard let coordinator else { return false }
            coordinator.measuredWidth = field.bounds.width
            return DockTextView.updateHeight(field, binding: coordinator.parent.$height, now: true)
        }
        view.backgroundColor = .clear
        // 16 pt at the default text size, padded 14/16 as the comment sheet's frames draw it.
        view.font = DockMetrics.uiFont()
        view.adjustsFontForContentSizeCategory = true
        view.textColor = textColor ?? theme.onSurface
        view.tintColor = textColor ?? theme.onSurface
        let padding = DockMetrics.fieldPadding
        view.textContainerInset = UIEdgeInsets(top: padding.top, left: padding.leading, bottom: padding.bottom,
                                               right: padding.trailing)
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityLabel = DockStrings.fieldLabel
        view.accessibilityIdentifier = "pintiv.composer.comment"
        view.text = text
        return view
    }

    func updateUIView(_ view: DockFieldView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        var changed = false
        if view.text != text {
            view.text = text
            changed = true
        }
        // Measured again only when the text was set here or the width changed (typing measures
        // in `textViewDidChange`).
        if changed || coordinator.measuredWidth != view.bounds.width {
            coordinator.measure(view)
        }
        // Another composer in the same field (the next comment, a kept draft): its first request
        // always counts, as a new field's does.
        let newOwner = coordinator.focusOwner !== focus
        if newOwner {
            if coordinator.focusOwner?.field === view { coordinator.focusOwner?.field = nil }
            coordinator.focusOwner = focus
            focus.field = view
        }
        if newOwner || coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            // A request the composer took back before this update (the keyboard sent down) is over.
            if newOwner || focusRequest != focus.cancelledRequest {
                view.requestFocus()
                #if DEBUG
                Self.debugBusyMainThread(view)
                #endif
            }
        }
    }

    static func dismantleUIView(_ view: DockFieldView, coordinator: Coordinator) {
        view.cancelPendingFocus()
        if coordinator.focusOwner?.field === view { coordinator.focusOwner?.field = nil }
    }

    #if DEBUG
    /// UI tests: `-pintivDebugDockFocusBusy 0.2` holds the main thread that many seconds (at most 1) right after
    /// a keyboard request made while the field isn't in its window yet, as a busy device can: the field
    /// then joins its window after the request's first try. Debug builds only.
    static func debugBusyMainThread(_ view: UIView) {
        // The launch argument alone, never the app's saved preferences.
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let value = arguments["pintivDebugDockFocusBusy"]
        let seconds = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init) ?? 0
        let busy = min(1, max(0, seconds))
        guard busy > 0, view.window == nil else { return }
        Thread.sleep(forTimeInterval: busy)
    }
    #endif

    /// The height for the text, from one line to `maxLines` (scrolling past it). Off-layout.
    /// `now`: the binding is set at once (outside a SwiftUI update only, as the sheet's measure
    /// pass is); otherwise on the next turn. True when the height changed.
    @discardableResult
    static func updateHeight(_ view: UITextView, binding: Binding<CGFloat>, now: Bool = false) -> Bool {
        let width = view.bounds.width
        guard width > 0 else { return false }
        let line = view.font?.lineHeight ?? 20
        let insets = view.textContainerInset.top + view.textContainerInset.bottom
        let maxHeight = (line * maxLines + insets).rounded(.up)
        let fitted = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(maxHeight, max((line + insets).rounded(.up), fitted.rounded(.up)))
        let scrolls = fitted > maxHeight
        if view.isScrollEnabled != scrolls {
            view.isScrollEnabled = scrolls
            // Its natural size changes with scrolling (the whole text's height, or none): the
            // layout reads it again, so a long text never keeps its full height over the buttons.
            view.invalidateIntrinsicContentSize()
        }
        guard abs(binding.wrappedValue - height) > 0.5 else { return false }
        if now {
            binding.wrappedValue = height
        } else {
            DispatchQueue.main.async { binding.wrappedValue = height }
        }
        return true
    }
}

/// The dock's `UITextView`. It takes the keyboard after a request even when it can't at once (on a
/// busy or slow device it may join its window, or the sheet finish rising, only later): it tries
/// again when it joins its window, when it lays out and at a few moments after the request, within
/// `DockFocusRetry`'s bounds. It stops for good once it has the keyboard, the request is cancelled
/// (the keyboard sent down), or another field starts editing.
final class DockFieldView: UITextView {
    private var retry = DockFocusRetry()
    /// An event's try is waiting (one at a time).
    private var eventTryScheduled = false
    private var editingObservers: [NSObjectProtocol] = []
    /// Called in layout when the field's width changed since the last layout (the field measures its
    /// height for it).
    var onWidthChange: ((DockFieldView) -> Void)?
    /// Sets the field's height for its text at once (the sheet's measure pass, before its first
    /// frame). True when the height changed.
    var onMeasureNow: ((DockFieldView) -> Bool)?

    /// The sheet measures its content: the field's lines count now, not a turn later.
    func measureNow() -> Bool { onMeasureNow?(self) ?? false }
    private var lastLaidOutWidth: CGFloat = -1

    deinit {
        editingObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Puts the keyboard on the field: tries now-ish (50 ms) and again until it can, or out of time.
    func requestFocus() {
        // A request still waiting for its first try stands (the field is made, and asked, as the
        // dock is measured; the composer then asks again as the dock opens): one request, one
        // keyboard session.
        if retry.isPending, !retry.tried {
            PintivUILog.debug("dock field: keyboard request \(retry.generation) already waiting")
            return
        }
        let generation = retry.request(now: CACurrentMediaTime())
        requestsStarted &+= 1
        PintivUILog.debug("dock field: keyboard request \(generation) (in a window: \(window != nil))")
        observeOtherFields()
        scheduleTimedTries(generation: generation)
        // The end on the clock: a request a hung main thread kept open ends here at the latest.
        DispatchQueue.main.asyncAfter(deadline: .now() + DockFocusRetry.maxWallWait + DockFocusRetry.eventDelay) {
            [weak self] in
            PintivFailSafe.run(.sheet) { self?.tryFocus(generation: generation) }
        }
    }

    /// The timed tries, from now. The last one, just past the window, only ends a request that was
    /// never met (or, after the field joined its window, gives it its full window).
    private func scheduleTimedTries(generation: Int) {
        for delay in DockFocusRetry.tries + [DockFocusRetry.window + DockFocusRetry.eventDelay] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                PintivFailSafe.run(.sheet) { self?.tryFocus(generation: generation) }
            }
        }
    }

    /// The keyboard was sent down or the person moved on: no try puts it back.
    func cancelPendingFocus() {
        retry.cancel()
        stopObservingOtherFields()
    }

    var isFocusPending: Bool { retry.isPending }
    /// The keyboard requests this field started (one joined to a request already waiting isn't one).
    private(set) var requestsStarted = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        // Joined its window while a request waits: the request's tries start again from now.
        if retry.joinedWindow(now: CACurrentMediaTime()) { scheduleTimedTries(generation: retry.generation) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scheduleEventTry()
        let width = bounds.width
        if width != lastLaidOutWidth {
            lastLaidOutWidth = width
            if width > 0 { onWidthChange?(self) }
        }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { PintivUILog.debug("dock field: the keyboard went") }
        return resigned
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        PintivUILog.debug("dock field: took the keyboard: \(became)")
        // A tap on the field counts too: the request is met.
        if became || isFirstResponder { focusMet() }
        return became
    }

    private func scheduleEventTry() {
        guard retry.isPending, !eventTryScheduled else { return }
        eventTryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + DockFocusRetry.eventDelay) { [weak self] in
            PintivFailSafe.run(.sheet) {
                guard let self else { return }
                self.eventTryScheduled = false
                self.tryFocus(generation: nil)
            }
        }
    }

    private func tryFocus(generation: Int?) {
        guard retry.isPending else { return }
        let step = retry.step(now: CACurrentMediaTime(), field: fieldState(), generation: generation)
        switch step {
        case .focus:
            if !becomeFirstResponder() {
                PintivUILog.debug("dock field: the keyboard request was refused; trying again")
            }
        case .wait:
            break
        case .none:
            if !retry.isPending {
                stopObservingOtherFields()
                if !isFirstResponder { PintivUILog.debug("dock field: the keyboard request ended without the keyboard") }
            }
        }
    }

    private func focusMet() {
        retry.focused()
        stopObservingOtherFields()
    }

    /// What a try needs to know, read from the view tree (cheap: a walk up to the window).
    private func fieldState() -> DockFocusRetry.Field {
        var visible = isEditable && isUserInteractionEnabled
        var view: UIView? = self
        while visible, let current = view {
            if current.isHidden || current.alpha < 0.01 { visible = false }
            view = current.superview
        }
        let covered = window?.rootViewController?.presentedViewController != nil
        return DockFocusRetry.Field(inWindow: window != nil, visible: visible, covered: covered,
                                    isFocused: isFirstResponder)
    }

    /// While a request is pending, another field starting to edit (the person moved on) ends it.
    private func observeOtherFields() {
        guard editingObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            editingObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                PintivFailSafe.run(.sheet) {
                    guard let self, (note.object as AnyObject?) !== self else { return }
                    self.cancelPendingFocus()
                }
            })
        }
    }

    private func stopObservingOtherFields() {
        editingObservers.forEach { NotificationCenter.default.removeObserver($0) }
        editingObservers = []
    }
}
