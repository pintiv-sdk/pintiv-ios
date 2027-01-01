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
    /// Drops the draft if it is still `id` (on disk too).
    func removeDraft(id: UUID)
    /// The draft to offer back when feedback opens: the live one, else the one kept on disk from
    /// an earlier launch. May read the disk: call it off the main thread.
    func keptDraft() -> Draft?
    /// Sends the draft (retrying, with its own idempotency key). Success means a `2xx`.
    func submit(draftId: UUID) async -> Result<String?, APIFailure>
    /// As `submit`, but a send that finds no connection is saved on the device (the outbox) to
    /// send itself later: `.saved`. A refusal is never saved.
    func submitOrSave(draftId: UUID) async -> SubmitOutcome
    /// Whether a send of the draft is still running (it is not offered back while it is).
    func isSubmitting(draftId: UUID) -> Bool
    /// Starts `submitOrSave(draftId:)` and returns its task. The draft is read before this
    /// returns, so a new draft (the next pin, right after Undo's time ran out) can't replace it
    /// under the send.
    func beginSubmitOrSave(draftId: UUID) -> Task<SubmitOutcome, Never>
    /// The draft is held for Undo's seconds (`held`), or not any more: a reset in those seconds
    /// keeps it for its sender. Memory only.
    func setHeld(draftId: UUID, held: Bool)
    /// Feedback closes for good with the draft in its Undo seconds (pintiv's own error guard, a host
    /// switch): it stays on the device for its sender (its copy written at the tap becomes a
    /// saved report), never deleted unsent.
    func keepHeld(draftId: UUID)
    /// Whether the person was told "Sent" (online at Send): if the send ends saved for later, its
    /// report is quiet (sent later out of sight, no pill). False clears an earlier mark.
    func setQuiet(draftId: UUID, _ quiet: Bool)
    /// The person deleted their just-sent pin before it landed: its report (sent under `key`) is
    /// never sent again, after a relaunch too, and is deleted on the server if it lands anyway.
    /// Reads and writes the disk: off the main thread.
    func withdraw(idempotencyKey key: String)
    /// The feedback ID the report sent under `key` landed as, when known (a quiet retry's later
    /// send included). Memory only.
    func landedId(idempotencyKey key: String) -> String?
    /// Whether the refused comment `draftId` was set aside because a newer draft had taken its
    /// place (offered back once nothing newer is open). Memory only.
    func isSetAside(draftId: UUID) -> Bool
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
    /// The person's update emails when the app's identity covers them (the config's `updates`,
    /// for the identity token in use): then pintiv's own sign-in never shows. Nil otherwise.
    /// Memory only, cheap on the main thread.
    var appUpdates: AppUpdates? { get }
}

extension SignInClient {
    /// Fakes without the app's identity: pintiv's own sign-in, as before.
    var appUpdates: AppUpdates? { nil }
}

extension FeedbackSending {
    /// Fakes: nothing to keep at a reset.
    func setHeld(draftId: UUID, held: Bool) {}
    func keepHeld(draftId: UUID) {}
    func setQuiet(draftId: UUID, _ quiet: Bool) {}
    /// Fakes: nothing kept on the device.
    func withdraw(idempotencyKey key: String) {}
    func landedId(idempotencyKey key: String) -> String? { nil }
    func isSetAside(draftId: UUID) -> Bool { false }

    /// Fakes: the send starts in a task (they read their drafts as they like).
    func beginSubmitOrSave(draftId: UUID) -> Task<SubmitOutcome, Never> {
        Task { await self.submitOrSave(draftId: draftId) }
    }

    /// Without an outbox (test fakes): `submit`, never saved.
    func submitOrSave(draftId: UUID) async -> SubmitOutcome {
        switch await submit(draftId: draftId) {
        case .success(let id): return .sent(id)
        case .failure(let failure): return .failed(failure)
        }
    }

    /// Fakes keep their draft in memory only.
    func keptDraft() -> Draft? { liveDraft() }
}

extension PintivNetwork: FeedbackSending {
    func submitOrSave(draftId: UUID) async -> SubmitOutcome { await submitOrSave(draftId: draftId, saveOffline: true) }
    func beginSubmitOrSave(draftId: UUID) -> Task<SubmitOutcome, Never> { beginSubmitOrSave(draftId: draftId, saveOffline: true) }
    func updateDraft(id: UUID, _ change: (inout Draft) -> Void) -> Draft? { drafts.update(id: id, change) }
    func keepDraft(id: UUID) { drafts.keep(id: id, sender: { [weak self] in self?.draftSender() }) }
    func removeDraft(id: UUID) { drafts.remove(id: id) }
    func isSetAside(draftId: UUID) -> Bool { drafts.isSetAside(id: draftId) }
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
    /// Drives the Undo hold and the toasts' timers (a fake clock in tests).
    var clock: PintivClock
    /// Pins on the screen: the pins routes and the config's pins setup. Nil: pins stay off.
    var pins: PinsClient? = nil
    /// The features behind their own config level (drawing, similar feedback, My feedback, the screenshot prompt, shake and
    /// the footer): their config and routes. Nil: every one stays off and the footer shows.
    var features: FeaturesClient? = nil
    /// App Review's review pins and the tip in pin mode Nil: none.
    var reviewPins: ReviewPinsClient? = nil

    static var live: FeedbackServices {
        let network = NetworkBridge.network
        return FeedbackServices(sending: network, signIn: network, clock: network.clock, pins: network, features: network,
                                reviewPins: network)
    }
}

/// What pin mode needs from the network. In the app it is `PintivNetwork`; tests give a fake.
/// Every call is safe from any thread and never throws: failures come back as `APIFailure`.
protocol PinsClient: AnyObject, Sendable {
    /// The config's `features.pins` and `statuses`, and whether the identity token says
    /// `tester: true`, from the cached config (`.off` without one).
    func pinsSetup() -> PinsSetup
    /// `GET /v1/sdk/pins`.
    func pins(_ query: PinsQuery) async -> Result<PinsPage, APIFailure>
    /// `GET /v1/sdk/feedback/{id}/thread`.
    func thread(feedbackId: String) async -> Result<PinThread, APIFailure>
    /// `POST /v1/sdk/feedback/{id}/replies`.
    func reply(feedbackId: String, text: String) async -> Result<PinReply, APIFailure>
    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/upvote`.
    func setUpvote(feedbackId: String, on: Bool) async -> Result<UpvoteState, APIFailure>
    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/reactions/{reaction}`.
    func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool) async -> Result<ReactionState, APIFailure>
    /// `PUT` (on) or `DELETE` (off) `/v1/sdk/feedback/{id}/replies/{replyId}/reactions/{reaction}`.
    func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey,
                          on: Bool) async -> Result<ReplyReactionState, APIFailure>
    /// `setReaction` with where the reaction was picked (`?from=`, for the server's counts only).
    func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool,
                     from: String?) async -> Result<ReactionState, APIFailure>
    /// `setReplyReaction` with where the reaction was picked.
    func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey, on: Bool,
                          from: String?) async -> Result<ReplyReactionState, APIFailure>
    /// `POST /v1/sdk/feedback/{id}/replies` with up to 3 images (multipart; JSON without
    /// images). The images are JPEGs already shrunk and stripped (`ImageShrinker`).
    func reply(feedbackId: String, text: String, images: [Data]) async -> Result<PinReply, APIFailure>
    /// `reply` with its `Idempotency-Key`: made at the first Send, the same on every retry of the
    /// same text and images, so a reply whose answer was lost is posted once.
    func reply(feedbackId: String, text: String, images: [Data],
               idempotencyKey: String?) async -> Result<PinReply, APIFailure>
    /// `DELETE /v1/sdk/feedback/{id}`: the person's own feedback, for everyone.
    func deleteFeedback(feedbackId: String) async -> Result<Void, APIFailure>
    /// `DELETE /v1/sdk/feedback/{id}/replies/{replyId}`: the person's own reply.
    func deleteReply(feedbackId: String, replyId: String) async -> Result<Void, APIFailure>
    /// `PATCH /v1/sdk/feedback/{id}`: the person's own comment, edited (`editClosed` once the team
    /// has acted on it).
    func editFeedback(feedbackId: String, text: String) async -> Result<FeedbackEdited, APIFailure>
    /// `PUT` (a reason) or `DELETE` (nil, Undo) `/v1/sdk/feedback/{id}/report`: someone else's comment.
    func setReported(feedbackId: String, reason: ReportReason?) async -> Result<Bool, APIFailure>
    /// `POST /v1/sdk/hidden-people`: hides the item's author.
    func hidePerson(feedbackId: String) async -> Result<HiddenPerson, APIFailure>
    /// `GET /v1/sdk/hidden-people`: the people the caller hid (a `404`: a server without them).
    func hiddenPeople() async -> Result<[HiddenPerson], APIFailure>
    /// `DELETE /v1/sdk/hidden-people/{id}`: Show again.
    func showAgain(hiddenId: String) async -> Result<Void, APIFailure>
}

extension PinsClient {
    /// Fakes without reports or hidden people: a server without those routes (`404`), so ⋯ offers
    /// neither and nothing says so.
    func setReported(feedbackId: String, reason: ReportReason?) async -> Result<Bool, APIFailure> {
        .failure(.unexpected(status: 404))
    }

    func hidePerson(feedbackId: String) async -> Result<HiddenPerson, APIFailure> {
        .failure(.unexpected(status: 404))
    }

    func hiddenPeople() async -> Result<[HiddenPerson], APIFailure> { .failure(.unexpected(status: 404)) }

    func showAgain(hiddenId: String) async -> Result<Void, APIFailure> { .failure(.unexpected(status: 404)) }

    /// Fakes without edit: refused, so the editor stays and says so.
    func editFeedback(feedbackId: String, text: String) async -> Result<FeedbackEdited, APIFailure> {
        .failure(.invalidRequest)
    }

    /// Fakes without reactions: refused, so the UI rolls back.
    func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool) async -> Result<ReactionState, APIFailure> {
        .failure(.invalidRequest)
    }

    /// Fakes without reply reactions: refused, so the UI rolls back.
    func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey,
                          on: Bool) async -> Result<ReplyReactionState, APIFailure> {
        .failure(.invalidRequest)
    }

    /// Fakes that don't tell where a reaction was picked: the route without it.
    func setReaction(feedbackId: String, reaction: PinReactionKey, on: Bool,
                     from: String?) async -> Result<ReactionState, APIFailure> {
        await setReaction(feedbackId: feedbackId, reaction: reaction, on: on)
    }

    func setReplyReaction(feedbackId: String, replyId: String, reaction: PinReactionKey, on: Bool,
                          from: String?) async -> Result<ReplyReactionState, APIFailure> {
        await setReplyReaction(feedbackId: feedbackId, replyId: replyId, reaction: reaction, on: on)
    }

    /// Fakes without delete: refused, so the thread stays and says so.
    func deleteFeedback(feedbackId: String) async -> Result<Void, APIFailure> { .failure(.invalidRequest) }

    func deleteReply(feedbackId: String, replyId: String) async -> Result<Void, APIFailure> { .failure(.invalidRequest) }

    /// Fakes without reply images: the text alone.
    func reply(feedbackId: String, text: String, images: [Data]) async -> Result<PinReply, APIFailure> {
        await reply(feedbackId: feedbackId, text: text)
    }

    /// Fakes that don't look at the key: the reply as before (with its images, if any).
    func reply(feedbackId: String, text: String, images: [Data],
               idempotencyKey: String?) async -> Result<PinReply, APIFailure> {
        images.isEmpty ? await reply(feedbackId: feedbackId, text: text)
            : await reply(feedbackId: feedbackId, text: text, images: images)
    }
}

extension PintivNetwork: PinsClient {}
