import FeedbackNetwork
import Foundation
import UIKit

/// What the composer needs from the network: the in-memory draft and its submission. In the app
/// it is `PintivNetwork`; tests give a fake.
protocol FeedbackSending: AnyObject, Sendable {
    /// The live draft for the configured project, if any (an expired one is gone).
    func liveDraft() -> Draft?
    /// Starts a new draft (replacing any other) with a new idempotency key.
    func createDraft(screenshot: Data?, capture: CaptureMetadata?, screenId: String?) -> Draft
    /// Changes the draft if it is still `id`; returns it.
    @discardableResult
    func updateDraft(id: UUID, _ change: (inout Draft) -> Void) -> Draft?
    /// Feedback closed with the draft kept: its 24 hours start now.
    func keepDraft(id: UUID)
    /// Drops the draft if it is still `id`.
    func removeDraft(id: UUID)
    /// Sends the draft (retrying, with its own idempotency key). Success means a `2xx`.
    func submit(draftId: UUID) async -> Result<String?, APIFailure>
    /// Whether a send of the draft is still running (it is not offered back while it is).
    func isSubmitting(draftId: UUID) -> Bool
}

/// What the sign-in sheet needs from the network. In the app it is `PintivNetwork`.
protocol SignInClient: AnyObject, Sendable {
    /// The methods the project's config offers, in its order.
    var signInMethods: [SignInMethod] { get }
    /// The scheme Google and Apple come back to: the config's `signIn.callbackScheme` when the app
    /// registers it (`CFBundleURLTypes`). Nil hides Google and Apple.
    var signInCallbackScheme: String? { get }
    /// Whether an end-user session is kept. Reads the Keychain: called off the main thread.
    func hasSession() async -> Bool
    func startEmailSignIn(email: String) async -> Result<Void, SignInFailure>
    func verifyEmailSignIn(email: String, code: String) async -> Result<SignedInCustomer, SignInFailure>
    func signIn(with provider: WebSignInProvider) async -> Result<SignedInCustomer, SignInFailure>
    /// Closes the Google or Apple browser, if one is open (the sheet closed or "Not now").
    func cancelWebSignIn()
}

extension PintivNetwork: FeedbackSending {
    func updateDraft(id: UUID, _ change: (inout Draft) -> Void) -> Draft? { drafts.update(id: id, change) }
    func keepDraft(id: UUID) { drafts.keep(id: id) }
    func removeDraft(id: UUID) { drafts.remove(id: id) }
}

extension PintivNetwork: SignInClient {
    func cancelWebSignIn() { webAuth.cancel() }

    func hasSession() async -> Bool {
        await Task.detached(priority: .userInitiated) { [self] in self.hasSession }.value
    }
}

/// Everything a feedback session's UI talks to, so tests can swap each part.
struct FeedbackServices {
    var sending: FeedbackSending
    var signIn: SignInClient
    /// Drives the "Still sending…" and success timers (a fake clock in tests).
    var clock: PintivClock

    static var live: FeedbackServices {
        let network = NetworkBridge.network
        return FeedbackServices(sending: network, signIn: network, clock: network.clock)
    }
}
