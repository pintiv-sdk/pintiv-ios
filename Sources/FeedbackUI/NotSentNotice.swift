import UIKit

/// The notice that a reply wasn't sent after its thread closed, with Open: the dark bar at the
/// bottom of the screen (16 pt corners, no shadow, 14 pt medium text 16 pt in), Open a 36 pt high button on its
/// right (10 pt corners, 14 pt semibold, the bar's text at 15% for its fill). UIKit, so Open takes its
/// touch in the pass-through window while the rest of the screen still reaches the app.
final class NotSentNotice: UIView {
    /// How long it stays (longer with VoiceOver on, so Open can be reached).
    static let duration: TimeInterval = 6
    static let voiceOverDuration: TimeInterval = 12
    static let insets = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 15)
    static let gap: CGFloat = 16
    /// Its widest (a phone's width less 24 pt each side).
    static let maxWidth: CGFloat = 400

    let label = UILabel()
    let openButton = UIButton(type: .system)
    var onOpen: (() -> Void)?

    @_optimize(size) init(text: String, theme: PintivTheme, opens: Bool, many: Bool) {
        super.init(frame: .zero)
        backgroundColor = theme.inverseSurface
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        label.text = text
        label.numberOfLines = 0
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = theme.onInverseSurface
        label.accessibilityIdentifier = "pintiv.notSent.text"
        var open = UIButton.Configuration.filled()
        open.title = PinsStrings.openKept
        open.baseBackgroundColor = theme.onInverseSurface.withAlphaComponent(0.15)
        open.baseForegroundColor = theme.onInverseSurface
        open.cornerStyle = .fixed
        open.background.cornerRadius = 10
        open.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
        open.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
            return attributes
        }
        openButton.configuration = open
        openButton.isHidden = !opens
        openButton.accessibilityHint = many ? PinsStrings.openKeptManyHint : PinsStrings.openKeptHint
        openButton.accessibilityIdentifier = "pintiv.notSent.open"
        openButton.addTarget(self, action: #selector(openTapped), for: .touchUpInside)
        addSubview(label)
        addSubview(openButton)
        accessibilityIdentifier = "pintiv.notSent"
        shouldGroupAccessibilityChildren = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @_optimize(size) @objc private func openTapped() { onOpen?() }

    private var openSize: CGSize? {
        guard !openButton.isHidden else { return nil }
        let fit = openButton.sizeThatFits(CGSize(width: 200, height: 200))
        return CGSize(width: max(44, ceil(fit.width)), height: max(36, ceil(fit.height)))
    }

    @_optimize(size) override func sizeThatFits(_ size: CGSize) -> CGSize {
        let insets = Self.insets
        let width = min(size.width, Self.maxWidth)
        let open = openSize
        let openWidth = open.map { $0.width + Self.gap } ?? 0
        let labelWidth = max(40, width - insets.left - insets.right - openWidth)
        let text = label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude))
        let content = max(ceil(text.height), open?.height ?? 0)
        return CGSize(width: width, height: max(44, content + insets.top + insets.bottom))
    }

    @_optimize(size) override func layoutSubviews() {
        super.layoutSubviews()
        let insets = Self.insets
        var right = bounds.maxX - insets.right
        if let open = openSize {
            openButton.frame = CGRect(x: right - open.width, y: ((bounds.height - open.height) / 2).rounded(),
                                      width: open.width, height: open.height)
            right = openButton.frame.minX - Self.gap
        }
        label.frame = CGRect(x: insets.left, y: insets.top, width: max(0, right - insets.left),
                             height: max(0, bounds.height - insets.top - insets.bottom))
    }

    /// Open's touch reaches the bar's whole height on its side of the text.
    @_optimize(size) override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, !openButton.isHidden, point.x >= openButton.frame.minX - Self.gap / 2 else { return hit }
        return openButton
    }
}

/// The notice's root: lays the bar out at the bottom, above the floating button when it sits there.
final class NotSentNoticeController: UIViewController {
    let notice: NotSentNotice
    /// The distance from the window's bottom to the bar's bottom.
    var bottomInset: CGFloat

    @_optimize(size) init(notice: NotSentNotice, bottomInset: CGFloat) {
        self.notice = notice
        self.bottomInset = bottomInset
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @_optimize(size) override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(notice)
    }

    @_optimize(size) override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        notice.frame = Self.frame(for: notice, in: view.bounds, safe: view.safeAreaInsets, bottomInset: bottomInset)
    }

    /// The bar's frame: 24 pt from the safe area's sides (at most `NotSentNotice.maxWidth`), centered,
    /// its bottom `bottomInset` above the window's.
    @_optimize(size) static func frame(for notice: NotSentNotice, in bounds: CGRect, safe: UIEdgeInsets, bottomInset: CGFloat) -> CGRect {
        let width = max(0, bounds.width - safe.left - safe.right - 48)
        let size = notice.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let x = (safe.left + (bounds.width - safe.left - safe.right - size.width) / 2).rounded()
        return CGRect(x: x, y: (bounds.height - bottomInset - size.height).rounded(), width: size.width, height: size.height)
    }
}
