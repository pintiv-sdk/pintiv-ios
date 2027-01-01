import FeedbackNetwork
import SwiftUI
import UIKit

// Someone else's feedback, from its thread's ⋯ in pin mode: Report's reasons ("What’s wrong with
// it?", four choices and Report) and Hide's confirmation ("Hide everything from Sam?"), each a
// sheet over pin mode. The request goes from the sheet; a failure keeps the sheet with its line,
// and nothing is saved for later (offline, it says so and the person can try again).

/// Report's reasons (one picked, then Report sends it) or Hide's confirmation (Hide sends it;
/// Cancel closes): one model for both sheets.
@MainActor
final class ModerationSheetModel: ObservableObject {
    enum Kind {
        case report
        case hide
    }

    enum State: Equatable {
        case idle
        case sending
        case failed
        /// Hide only: the person hides as many people as the server allows
        /// (`409 hidden_people_limit`): trying again can't work until they show someone again.
        case limit
    }

    /// Report's sheet; else Hide's.
    let isReport: Bool
    let pin: PinSummary
    /// Hide: the name the menu showed; nil: "this person".
    let name: String?
    let theme: PintivTheme
    @Published var reason: ReportReason?
    @Published private(set) var state: State = .idle
    /// The server took it: the host closes the sheet and takes the pin off. `gone`: the server no
    /// longer shows it at all (the team hid it, or it was deleted): it goes, with no Undo.
    var onDone: ((PinSummary, _ gone: Bool) -> Void)?
    var onClose: (() -> Void)?
    private let client: PinsClient
    private var task: Task<Void, Never>?

    init(_ kind: Kind, pin: PinSummary, name: String? = nil, theme: PintivTheme = .default, client: PinsClient) {
        isReport = kind == .report
        self.theme = theme
        self.pin = pin
        self.name = name
        self.client = client
    }

    /// Report needs a reason first; neither goes twice at once, and Hide stops at the limit.
    @_optimize(size)
    var canSend: Bool { state != .sending && state != .limit && (!isReport || reason != nil) }

    @_optimize(size)

    func send() {
        guard canSend else { return }
        let reason = self.reason
        state = .sending
        let id = pin.id
        let client = client
        let isReport = isReport
        task = Task { [weak self] in
            var failure: APIFailure?
            if isReport {
                if case .failure(let error) = await client.setReported(feedbackId: id, reason: reason) { failure = error }
            } else if case .failure(let error) = await client.hidePerson(feedbackId: id) {
                failure = error
            }
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.finish(failure, reason: reason)
        }
    }

    @_optimize(size)

    /// `reason`: the one sent (the person may pick another while it's on its way).
    private func finish(_ failure: APIFailure?, reason: ReportReason?) {
        let report = isReport
        switch failure {
        case nil:
            state = .idle
            if report, let reason {
                ModerationEvents.emit(.reported(reason))
            } else {
                ModerationEvents.emit(.hidden)
            }
            if !report { PintivAccessibility.announce(ModerationStrings.hiddenAnnouncement) }
            onDone?(pin, false)
        case .unexpected(status: 404):
            // Gone already (the team hid it, or it was deleted): gone here too, with nothing
            // to undo and nothing counted.
            state = .idle
            onDone?(pin, true)
        case .conflict where !report:
            state = .limit
            ModerationEvents.emit(.hideFailed)
            PintivAccessibility.announce(ModerationStrings.hideLimit)
        default:
            state = .failed
            ModerationEvents.emit(report ? .reportFailed : .hideFailed)
            PintivAccessibility.announce(report ? ModerationStrings.reportFailed : ModerationStrings.hideFailed)
        }
    }

    /// The line under the choices after a failure, or nil.
    @_optimize(size)
    var failureLine: String? {
        switch state {
        case .failed: return isReport ? ModerationStrings.reportFailed : ModerationStrings.hideFailed
        case .limit: return ModerationStrings.hideLimit
        case .idle, .sending: return nil
        }
    }

    @_optimize(size)

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// Report's sheet ("What’s wrong with it?": the four reasons as outlined rows, the picked one
/// tinted with an accent outline, then Report, filled) or Hide's ("Hide everything from Sam?",
/// what it does, then Hide, filled, and Cancel, outlined).
struct ModerationSheetView: View {
    /// The theme comes with the model: the view keeps one reference (a copy of a view copies
    /// what it stores, and the theme is many colors).
    @ObservedObject var model: ModerationSheetModel

    @_optimize(size)

    var body: some View {
        let theme = model.theme
        let report = model.isReport
        let prefix = report ? "pintiv.report." : "pintiv.hide."
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ModerationText(report ? ModerationStrings.reasonsTitle : ModerationStrings.hideTitle(model.name),
                               20, .semibold, .title3, theme.onSurface, isHeader: true)
                    .padding(.bottom, report ? 8 : 0)
                if !report {
                    ModerationText(ModerationStrings.hideMessage(model.name), 16, .regular, .callout,
                                   theme.onSurfaceVariant)
                        .padding(.bottom, 8)
                }
                // By position: the reasons never change while the sheet is up.
                ForEach(report ? ReportReason.allCases.indices : 0..<0, id: \.self) { index in
                    let reason = ReportReason.allCases[index]
                    ModerationButton(title: ModerationStrings.reason(reason), look: .choice(model.reason == reason),
                                     theme: theme, identifier: "pintiv.report.reason.\(reason.rawValue)") {
                        model.reason = reason
                    }
                }
                if let line = model.failureLine {
                    ModerationText(line, 14, .regular, .footnote, .systemRed, identifier: prefix + "failed")
                }
                ModerationButton(title: report ? ModerationStrings.reportButton : ModerationStrings.hideConfirm(model.name),
                                 look: .filled, isEnabled: model.canSend, isBusy: model.state == .sending, theme: theme,
                                 identifier: prefix + (report ? "send" : "confirm"),
                                 hint: report ? (model.reason == nil ? ModerationStrings.pickReasonHint
                                                 : ModerationStrings.reportHint) : nil) {
                    PintivFailSafe.run(.pins) { model.send() }
                }
                .padding(.top, report ? 8 : 0)
                if !report {
                    ModerationButton(title: ModerationStrings.cancel, look: .outlined, theme: theme,
                                     identifier: "pintiv.hide.cancel") {
                        PintivFailSafe.run(.pins) { model.onClose?() }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 20)
        }
        .background(Color(theme.surface).ignoresSafeArea())
        .accessibilityIdentifier(report ? "pintiv.reportSheet" : "pintiv.hideSheet")
    }
}

/// A line of pintiv's text: its size and weight scaled with the text style, a color, wrapping.
/// One view for every line of Report, Hide and Hidden people, so each adds no type of its own.
struct ModerationText: View {
    let text: String
    let size: CGFloat
    let weight: UIFont.Weight
    let style: UIFont.TextStyle
    let color: UIColor
    var isHeader = false
    var identifier: String?
    /// Fixed-width digits, for a count.
    var monospacedDigits = false

    init(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle, _ color: UIColor,
         isHeader: Bool = false, identifier: String? = nil, monospacedDigits: Bool = false) {
        self.text = text
        self.size = size
        self.weight = weight
        self.style = style
        self.color = color
        self.isHeader = isHeader
        self.identifier = identifier
        self.monospacedDigits = monospacedDigits
    }

    /// The text before its font and color.
    var styledText: Text { monospacedDigits ? Text(text).monospacedDigit() : Text(text) }

    @_optimize(size)
    var body: some View {
        styledText
            .pinsFont(size, weight, style)
            .foregroundColor(Color(color))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
            .accessibilityIdentifier(identifier ?? "")
    }
}

/// The buttons of Report, Hide, Hidden people and the empty My feedback, 12 pt corners:
/// - `filled`: the main one, 50 pt high, the accent filled, 16 pt semibold;
/// - `outlined`: Cancel, 50 pt high, a hairline outline;
/// - `choice`: a reason, 50 pt high, 16 pt regular, leading; picked, the accent's tint and a
///   1.5 pt accent outline, and VoiceOver reads it as selected;
/// - `compact`: Show again, 40 pt high, as wide as its words.
struct ModerationButton: View {
    enum Look: Equatable {
        case filled
        case outlined
        case choice(Bool)
        case compact
    }

    let title: String
    let look: Look
    let isEnabled: Bool
    let isBusy: Bool
    /// The colors it needs from the theme, not the theme: a copy of a view copies what it stores.
    private let ink: UIColor
    private let fill: UIColor
    private let edge: UIColor
    let identifier: String?
    /// VoiceOver's name, when it isn't the title.
    let label: String?
    let hint: String?
    let action: () -> Void

    init(title: String, look: Look, isEnabled: Bool = true, isBusy: Bool = false, theme: PintivTheme,
         identifier: String? = nil, label: String? = nil, hint: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.look = look
        self.isEnabled = isEnabled
        self.isBusy = isBusy
        let picked = look == .choice(true)
        ink = look == .filled ? theme.onPrimary : theme.onSurface
        fill = look == .filled ? theme.primary : picked ? theme.primaryContainer : theme.surface
        edge = look == .filled ? .clear : picked ? theme.accentText : theme.outlineVariant
        self.identifier = identifier
        self.label = label
        self.hint = hint
        self.action = action
    }

    @_optimize(size)

    var body: some View {
        let filled = look == .filled
        let picked = look == .choice(true)
        let choice = picked || look == .choice(false)
        let compact = look == .compact
        Button(action: action) {
            ZStack {
                Text(title)
                    .pinsFont(16, choice ? .regular : .semibold, .callout)
                    .foregroundColor(Color(ink))
                    .multilineTextAlignment(choice ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(isBusy ? 0 : 1)
                if isBusy {
                    ProgressView().tint(filled ? Color(ink) : nil)
                }
            }
            .frame(maxWidth: compact ? nil : .infinity, alignment: choice ? .leading : .center)
            .padding(.horizontal, compact ? 14 : 16)
            // Some room above and below the words at large text (none shows at the default size:
            // the words sit well inside the button's least height).
            .padding(.vertical, choice ? 12 : compact ? 6 : 8)
            .frame(minWidth: 44, minHeight: compact ? 40 : 50)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(fill)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(edge), lineWidth: picked ? 1.5 : 1))
            .opacity(isEnabled || isBusy ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(Text(label ?? title))
        .accessibilityHint(Text(hint ?? ""))
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// A moderation sheet's host: VoiceOver's escape closes it.
final class ModerationSheetHostingController: UIHostingController<ModerationSheetView> {
    var onEscape: (() -> Void)?

    @_optimize(size)

    override func accessibilityPerformEscape() -> Bool {
        PintivFailSafe.value(.pins, fallback: false) {
            guard let onEscape else { return false }
            onEscape()
            return true
        }
    }
}
