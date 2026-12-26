import FeedbackNetwork
import SwiftUI
import UIKit

/// The sign-in model: "Get updates on this", with Google, Apple or an emailed code, and the code
/// step. Main thread only. The address and the code stay in this object's memory: never logged,
/// never put into events (the network layer emits the sign-in events itself).
@MainActor
final class SignInModel: ObservableObject {
    enum Step: Equatable {
        /// The providers and the email field.
        case email
        /// "Enter your code", after the code was emailed.
        case code
    }

    /// The request running, if any: its button shows progress, other taps are ignored.
    enum Action: Equatable {
        case google
        case apple
        case sendCode
        case verify
        case resend
    }

    /// The inline error. Never a raw error code.
    enum Message: Equatable {
        case emailInvalid
        case codeInvalid
        case failed

        var text: String {
            switch self {
            case .emailInvalid: return PintivStrings.emailInvalid
            case .codeInvalid: return PintivStrings.codeInvalid
            case .failed: return PintivStrings.signInFailed
            }
        }
    }

    static let codeLength = 6
    static let emailLengths = 3...320

    /// The address being typed.
    @Published var email = "" {
        didSet {
            guard email != oldValue, step == .email, error != nil else { return }
            error = nil
        }
    }

    /// The code being typed: ASCII digits only, at most `codeLength`. Verifies on its own when
    /// the last digit comes in (typed, pasted or filled in from Messages).
    @Published var code = "" {
        didSet {
            let cleaned = Self.cleanCode(code)
            if cleaned != code { code = cleaned }
            guard code != oldValue else { return }
            if error != nil { error = nil }
            if code.count == Self.codeLength, oldValue.count < Self.codeLength { verify() }
        }
    }

    @Published private(set) var step: Step = .email
    @Published private(set) var running: Action?
    @Published private(set) var error: Message?
    /// The address the code was sent to (shown in the code step's body).
    @Published private(set) var sentTo: String?

    /// The providers shown, in the config's order. Empty without a callback scheme the app
    /// registers.
    let providers: [WebSignInProvider]
    /// Whether the email field and "Email me a code" are shown.
    let showsEmail: Bool

    private let client: SignInClient
    private let onFinish: (Bool) -> Void
    private var task: Task<Void, Never>?
    /// Bumped by every request and every stop: a late result whose number is old is dropped.
    private var requestNumber = 0
    private var isFinished = false

    /// Google and Apple show only when the config names a callback scheme the app registers
    /// (`client.signInCallbackScheme`); email shows when the config offers it.
    /// - Parameter onFinish: `true` when signed in, `false` for "Not now". Called at most once,
    ///   never after `cancel()`.
    init(client: SignInClient, onFinish: @escaping (Bool) -> Void) {
        self.client = client
        let scheme = client.signInCallbackScheme.flatMap { $0.isEmpty ? nil : $0 }
        self.onFinish = onFinish
        let methods = client.signInMethods
        var providers: [WebSignInProvider] = []
        if scheme != nil {
            for method in methods {
                let provider: WebSignInProvider?
                switch method {
                case .google: provider = .google
                case .apple: provider = .apple
                case .email: provider = nil
                }
                if let provider, !providers.contains(provider) { providers.append(provider) }
            }
        }
        self.providers = providers
        self.showsEmail = methods.contains(.email)
    }

    // MARK: What is shown

    var showsGoogle: Bool { providers.contains(.google) }
    var showsApple: Bool { providers.contains(.apple) }
    /// The "or" line: only between providers and the email field.
    var showsDivider: Bool { showsEmail && !providers.isEmpty }
    /// False when the project offers nothing this app can do (the sheet then only says "Not now").
    var offersAnything: Bool { showsEmail || !providers.isEmpty }
    var isRunning: Bool { running != nil }
    var isEmailValid: Bool { Self.isValidEmail(email) }
    var isCodeComplete: Bool { code.count == Self.codeLength }
    /// "Email me a code" looks enabled.
    var canSendCode: Bool { isEmailValid }
    /// "Continue" looks enabled.
    var canVerify: Bool { isCodeComplete }

    /// Contains one `@` with something before it, and a dot inside the part after it; 3 to 320
    /// characters once trimmed, no spaces.
    static func isValidEmail(_ raw: String) -> Bool {
        let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard emailLengths.contains(address.unicodeScalars.count),
              !address.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
              address.filter({ $0 == "@" }).count == 1,
              let at = address.firstIndex(of: "@") else { return false }
        let local = address[..<at]
        let domain = address[address.index(after: at)...]
        guard !local.isEmpty, let dot = domain.lastIndex(of: "."), dot != domain.startIndex,
              domain.index(after: dot) != domain.endIndex else { return false }
        return true
    }

    /// ASCII digits only, at most `codeLength`.
    static func cleanCode(_ raw: String) -> String {
        String(raw.filter { $0.isASCII && $0.isNumber }.prefix(codeLength))
    }

    // MARK: Actions

    /// "Continue with Google" / "Continue with Apple": the in-app browser.
    func signIn(with provider: WebSignInProvider) {
        guard !isFinished, running == nil, step == .email, providers.contains(provider) else { return }
        error = nil
        start(provider == .google ? .google : .apple, { client in
            await client.signIn(with: provider)
        }, then: { model, result in
            switch result {
            case .success:
                model.finish(signedIn: true)
            case .failure(let failure):
                model.show(failure == .cancelled ? nil : .failed)
            }
        })
    }

    /// "Email me a code" (or the keyboard's Send).
    func sendCode() {
        guard !isFinished, running == nil, step == .email, showsEmail else { return }
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidEmail(address) else {
            show(.emailInvalid)
            return
        }
        error = nil
        start(.sendCode, { client in
            await client.startEmailSignIn(email: address)
        }, then: { model, result in
            switch result {
            case .success:
                model.sentTo = address
                model.code = ""
                model.error = nil
                model.step = .code
                PintivAccessibility.announce("\(PintivStrings.codeTitle). \(PintivStrings.codeBody(address))")
            case .failure(let failure):
                model.show(Self.message(startFailure: failure))
            }
        })
    }

    /// "Continue" on the code step.
    func verify() {
        guard !isFinished, running == nil, step == .code, isCodeComplete, let address = sentTo else { return }
        let digits = code
        error = nil
        start(.verify, { client in
            await client.verifyEmailSignIn(email: address, code: digits)
        }, then: { model, result in
            switch result {
            case .success:
                model.finish(signedIn: true)
            case .failure(let failure):
                model.show(Self.message(verifyFailure: failure))
            }
        })
    }

    /// "Send a new code".
    func resend() {
        guard !isFinished, running == nil, step == .code, let address = sentTo else { return }
        error = nil
        start(.resend, { client in
            await client.startEmailSignIn(email: address)
        }, then: { model, result in
            switch result {
            case .success:
                model.code = ""
                PintivAccessibility.announce(PintivStrings.newCodeSentAnnouncement)
            case .failure(let failure):
                model.show(failure == .cancelled ? nil : .failed)
            }
        })
    }

    /// "Use a different email": back to the email step, the address kept to edit.
    func useAnotherEmail() {
        guard !isFinished, running == nil, step == .code else { return }
        sentTo = nil
        code = ""
        error = nil
        step = .email
        PintivAccessibility.announce(PintivStrings.signInTitle)
    }

    /// The email the code went to, while the code step is up (kept by the session when the app
    /// leaves to read the email, so the step comes back). Memory only.
    var pendingCodeEmail: String? { step == .code && !isFinished ? sentTo : nil }

    /// Back to the code step for `address` (the person left the app to read the email).
    func resumeCode(for address: String) {
        guard !isFinished, running == nil else { return }
        email = address
        sentTo = address
        code = ""
        error = nil
        step = .code
    }

    /// "Not now": stops any request and goes back to the composer.
    func notNow() {
        guard !isFinished else { return }
        stopRequest()
        finish(signedIn: false)
    }

    /// The session closed: stops work, drops late results, never calls `onFinish` after it.
    func cancel() {
        isFinished = true
        stopRequest()
        sentTo = nil
        email = ""
        code = ""
    }

    // MARK: Private

    private func start<T: Sendable>(_ action: Action, _ work: @escaping @Sendable (SignInClient) async -> T,
                                    then complete: @escaping @MainActor (SignInModel, T) -> Void) {
        let client = self.client
        requestNumber += 1
        let number = requestNumber
        running = action
        task = Task { [weak self] in
            let result = await work(client)
            guard let self, !Task.isCancelled, !self.isFinished, self.requestNumber == number else { return }
            self.task = nil
            self.running = nil
            complete(self, result)
        }
    }

    private func stopRequest() {
        if running == .google || running == .apple { client.cancelWebSignIn() }
        requestNumber += 1
        task?.cancel()
        task = nil
        running = nil
    }

    private func finish(signedIn: Bool) {
        guard !isFinished else { return }
        isFinished = true
        onFinish(signedIn)
    }

    private func show(_ message: Message?) {
        error = message
        if let message { PintivAccessibility.announce(message.text) }
    }

    private static func message(startFailure failure: SignInFailure) -> Message? {
        switch failure {
        case .cancelled: return nil
        case .api(.invalidRequest): return .emailInvalid
        default: return .failed
        }
    }

    private static func message(verifyFailure failure: SignInFailure) -> Message? {
        switch failure {
        case .cancelled: return nil
        case .api(.invalidCode): return .codeInvalid
        default: return .failed
        }
    }
}

/// Sign-in's own container in the bottom container: the scroll view, the side padding and the
/// height reporting around `SignInSheetView`. The overlay sizes the container to that height.
struct SignInContainerView: View {
    @ObservedObject var model: SignInModel
    let theme: PintivTheme
    /// The content's natural height, in points (without the bottom inset).
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            SignInSheetView(model: model, theme: theme)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: SheetHeightKey.self, value: geometry.size.height)
                })
        }
        .onPreferenceChange(SheetHeightKey.self) { onHeightChange($0) }
        .foregroundColor(Color(theme.onSurface))
        .ignoresSafeArea()
    }
}

/// Sign-in's content, hosted inside `SignInContainerView` (which draws the side padding and the
/// scroll view; the bottom container draws the surface).
struct SignInSheetView: View {
    @ObservedObject var model: SignInModel
    let theme: PintivTheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: SignInField?

    private enum SignInField: Hashable {
        case email
        case code
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text(model.step == .email ? PintivStrings.signInTitle : PintivStrings.codeTitle)
                    .font(.title2)
                    .foregroundColor(Color(theme.onSurface))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pintiv.signIn.title")
                Text(bodyText)
                    .font(.subheadline)
                    .foregroundColor(Color(theme.onSurfaceVariant))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 4)

            Group {
                if model.step == .email {
                    emailStep
                } else {
                    codeStep
                }
            }
            .transition(.opacity)

            textButton(PintivStrings.notNow, hint: PintivStrings.notNowHint, id: "pintiv.signIn.notNow") {
                model.notNow()
            }

            Text(PintivStrings.signInFooter)
                .font(.caption)
                .foregroundColor(Color(theme.onSurfaceVariant))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.step)
        .onChange(of: model.step) { step in
            DispatchQueue.main.async { focus = step == .code ? .code : .email }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pintiv.signIn")
    }

    private var bodyText: String {
        if model.step == .code, let address = model.sentTo { return PintivStrings.codeBody(address) }
        return PintivStrings.signInBody
    }

    // MARK: Steps

    private var emailStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(model.providers, id: \.self) { provider in
                providerButton(provider)
            }
            if model.showsDivider {
                orDivider
            }
            if model.showsEmail {
                OutlinedField(label: PintivStrings.emailLabel, isFocused: focus == .email, theme: theme) {
                    TextField(PintivStrings.emailPlaceholder, text: $model.email)
                        .font(.body)
                        .foregroundColor(Color(theme.onSurface))
                        .pintivCaret(theme)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .submitLabel(.send)
                        .onSubmit { model.sendCode() }
                        .focused($focus, equals: .email)
                        .accessibilityLabel(PintivStrings.emailLabel)
                        .accessibilityIdentifier("pintiv.signIn.email")
                }
                errorBanner
                filledButton(PintivStrings.emailMeACode,
                             enabled: model.canSendCode,
                             running: model.running == .sendCode,
                             hint: model.canSendCode ? PintivStrings.emailMeACodeHint : PintivStrings.emailInvalid,
                             id: "pintiv.signIn.emailSubmit") {
                    model.sendCode()
                }
            } else {
                errorBanner
            }
        }
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            OutlinedField(label: PintivStrings.codeLabel, isFocused: focus == .code, theme: theme) {
                TextField(PintivStrings.codePlaceholder, text: $model.code)
                    .font(.body.monospacedDigit())
                    .foregroundColor(Color(theme.onSurface))
                    .pintivCaret(theme)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .disableAutocorrection(true)
                    .focused($focus, equals: .code)
                    .accessibilityLabel(PintivStrings.codeLabel)
                    .accessibilityIdentifier("pintiv.signIn.code")
            }
            errorBanner
            filledButton(PintivStrings.verify,
                         enabled: model.canVerify,
                         running: model.running == .verify,
                         hint: model.canVerify ? PintivStrings.verifyHint : PintivStrings.verifyDisabledHint,
                         id: "pintiv.signIn.verify") {
                model.verify()
            }
            VStack(spacing: 0) {
                textButton(PintivStrings.useAnotherEmail, hint: PintivStrings.useAnotherEmailHint,
                           id: "pintiv.signIn.useAnotherEmail") {
                    model.useAnotherEmail()
                }
                textButton(PintivStrings.resendCode, hint: PintivStrings.resendCodeHint,
                           running: model.running == .resend, id: "pintiv.signIn.resend") {
                    model.resend()
                }
            }
        }
    }

    // MARK: Parts

    private var orDivider: some View {
        HStack(spacing: 16) {
            Rectangle().fill(Color(theme.outlineVariant)).frame(height: 1).accessibilityHidden(true)
            Text(PintivStrings.or)
                .font(.subheadline)
                .foregroundColor(Color(theme.onSurfaceVariant))
            Rectangle().fill(Color(theme.outlineVariant)).frame(height: 1).accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let message = model.error {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.circle")
                    .accessibilityHidden(true)
                Text(message.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline)
            .foregroundColor(Color(theme.onErrorContainer))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(theme.errorContainer)))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pintiv.signIn.error")
        }
    }

    private func providerButton(_ provider: WebSignInProvider) -> some View {
        let isGoogle = provider == .google
        let running = model.running == (isGoogle ? .google : .apple)
        return Button {
            model.signIn(with: provider)
        } label: {
            ButtonLabel(text: isGoogle ? PintivStrings.continueWithGoogle : PintivStrings.continueWithApple,
                        running: running, color: Color(theme.onSurfaceVariant))
        }
        .buttonStyle(SignInButtonStyle(kind: .outlined, enabled: true, theme: theme))
        .accessibilityHint(PintivStrings.providerHint)
        .accessibilityValue(running ? PintivStrings.inProgress : "")
        .accessibilityIdentifier(isGoogle ? "pintiv.signIn.google" : "pintiv.signIn.apple")
    }

    private func filledButton(_ title: String, enabled: Bool, running: Bool, hint: String, id: String,
                              action: @escaping () -> Void) -> some View {
        let looksEnabled = enabled || running
        return Button(action: action) {
            ButtonLabel(text: title, running: running,
                        color: looksEnabled ? Color(theme.onPrimary) : Color(theme.onSurface).opacity(0.38))
        }
        .buttonStyle(SignInButtonStyle(kind: .filled, enabled: looksEnabled, theme: theme))
        .disabled(!looksEnabled)
        .accessibilityHint(hint)
        .accessibilityValue(running ? PintivStrings.inProgress : "")
        .accessibilityIdentifier(id)
    }

    private func textButton(_ title: String, hint: String, running: Bool = false, id: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ButtonLabel(text: title, running: running, color: Color(theme.accentText))
        }
        .buttonStyle(SignInButtonStyle(kind: .text, enabled: true, theme: theme))
        .accessibilityHint(hint)
        .accessibilityValue(running ? PintivStrings.inProgress : "")
        .accessibilityIdentifier(id)
    }
}

/// A button's label: progress while its request runs, then the words. Grows with Dynamic Type.
private struct ButtonLabel: View {
    let text: String
    let running: Bool
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            if running {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: color))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.body.weight(.medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(color)
    }
}

/// The design's buttons: filled primary and outlined (56pt, fully rounded), and text buttons.
private struct SignInButtonStyle: ButtonStyle {
    enum Kind {
        case filled
        case outlined
        case text
    }

    let kind: Kind
    let enabled: Bool
    let theme: PintivTheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return configuration.label
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: kind == .text ? 48 : 56)
            .background(background(shape))
            .overlay(kind == .outlined ? shape.strokeBorder(Color(theme.outlineVariant), lineWidth: 1) : nil)
            // Filled with the accent on the sheet: the ink edge where it has under 3:1 there.
            .modifier(AccentEdge(shape: shape, fill: theme.primary, surface: DockPalette(theme: theme).sheet,
                                 shown: kind == .filled && enabled))
            .overlay(configuration.isPressed ? shape.fill(Color(theme.onSurface).opacity(0.1)) : nil)
            .contentShape(shape)
    }

    @ViewBuilder
    private func background(_ shape: RoundedRectangle) -> some View {
        switch kind {
        case .filled:
            shape.fill(enabled ? Color(theme.primary) : Color(theme.onSurface).opacity(0.08))
        case .outlined, .text:
            Color.clear
        }
    }
}

/// The outlined text field: a 1pt border with 4pt corners and the label sitting on the border.
private struct OutlinedField<Field: View>: View {
    let label: String
    let isFocused: Bool
    let theme: PintivTheme
    let field: Field

    init(label: String, isFocused: Bool, theme: PintivTheme, @ViewBuilder field: () -> Field) {
        self.label = label
        self.isFocused = isFocused
        self.theme = theme
        self.field = field()
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            field
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(isFocused ? Color(theme.primary) : Color(theme.outline),
                                      lineWidth: isFocused ? 2 : 1)
                )
            Text(label)
                .font(.caption)
                .foregroundColor(isFocused ? Color(theme.accentText) : Color(theme.onSurfaceVariant))
                .lineLimit(1)
                .padding(.horizontal, 4)
                .background(Color(theme.surface))
                .padding(.leading, 12)
                .alignmentGuide(.top) { dimensions in dimensions[VerticalAlignment.center] }
                .accessibilityHidden(true)
        }
    }
}
