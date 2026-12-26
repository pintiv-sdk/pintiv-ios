import FeedbackNetwork
import Foundation
import UIKit

// Pins feel instant: a pin you send looks like any of yours at once and works at once (its thread
// opens from its own words, with Edit, Archive and Delete), the upload and its quiet retries run
// out of sight, and any pin's thread opens at once from what the pin layer has, its replies and
// reactions filling in quietly.

/// A comment sent in this pin mode, as its pin knows it: before it lands (its own words) and after
/// (its feedback ID). Its thread's model reads it directly (`PinThreadModel.sent`). Main thread only.
@MainActor
final class SentPin {
    /// Where its report is.
    enum State: Equatable {
        /// Held for Undo's seconds: nothing has gone yet.
        case holding
        /// On its way.
        case sending
        /// Saved on the device (offline, or the server couldn't take it now): the outbox sends it.
        case saved
        /// The server took it.
        case landed
        /// Refused for good ("Couldn't send").
        case refused
        /// The person deleted it (or took it back).
        case deleted
    }

    /// Its own ID on this device, never sent.
    let key = UUID()
    let draftId: UUID
    /// The report's idempotency key (nil: the draft was gone at Send).
    let idempotencyKey: String?
    /// Its words (an Edit saved through its thread replaces them).
    var comment: String
    let type: FeedbackType?
    /// Its images' small previews, as the comment sheet showed them (at most `PinThread.maxImages`).
    let images: [UIImage]
    let sentAt: Date
    /// Its spot, normalized to the screenshot.
    let position: CGPoint
    private(set) var state: State = .holding
    private(set) var serverId: String?
    /// Delete on it was Undo (during the hold) or a refused one's: no `commentDeleted` for it.
    var deleteCountsAsDeleted = true
    /// The hold it's in, while it waits for Undo's seconds.
    weak var held: HeldSend?
    let sending: FeedbackSending
    /// What waits for its feedback ID (an Edit, an Archive, a reply, a reaction). At most 8.
    private var waiting: [(String?) -> Void] = []
    /// It landed (its ID known): the samples' "Your feedback" box steps aside.
    var onLanded: (() -> Void)?

    @_optimize(size)
    init(draftId: UUID, idempotencyKey: String?, comment: String, type: FeedbackType?, images: [UIImage], sentAt: Date,
         position: CGPoint, sending: FeedbackSending) {
        self.draftId = draftId
        self.idempotencyKey = idempotencyKey
        self.comment = comment
        self.type = type
        self.images = Array(images.prefix(PinThread.maxImages))
        self.sentAt = sentAt
        self.position = position
        self.sending = sending
    }

    /// `model`'s comment as it's sent now, its pin at `position`.
    @_optimize(size) @inline(never)
    static func sending(_ model: ComposerModel, at position: CGPoint) -> SentPin {
        let sending = model.services.sending
        let draft = sending.liveDraft()
        return SentPin(draftId: model.draftId, idempotencyKey: draft?.id == model.draftId ? draft?.idempotencyKey : nil,
                       comment: model.trimmedComment, type: model.type, images: model.imagePreviews, sentAt: Date(),
                       position: position, sending: sending)
    }

    /// Its pin's ID in the pin layer, never sent.
    var localId: String { InstantPins.localPrefix + key.uuidString }

    /// The feedback ID it landed as: from its own send, or a quiet retry's later one.
    var landedId: String? {
        if let serverId { return serverId }
        guard state == .saved, let idempotencyKey else { return nil }
        return sending.landedId(idempotencyKey: idempotencyKey)
    }

    /// Whether its thread opens: any not taken back or deleted, before or after it lands.
    var opens: Bool { state != .deleted }

    /// Undo's seconds ran out (or it was sent early): on its way.
    @inline(never)
    func committed() {
        if state == .holding { state = .sending }
    }

    /// Its send ended.
    @_optimize(size) @inline(never)
    func ended(_ outcome: SubmitOutcome) {
        let wasDeleted = state == .deleted
        switch outcome {
        case .sent(let id):
            serverId = id
            if !wasDeleted { state = .landed }
        case .saved, .savedRetryLater:
            if !wasDeleted { state = .saved }
        case .failed:
            if !wasDeleted { state = .refused }
        }
        tellWaiting(wasDeleted ? nil : serverId)
        if !wasDeleted, serverId != nil { onLanded?() }
    }

    /// Taken back or deleted: what waited is told it never lands.
    func markDeleted() {
        state = .deleted
        tellWaiting(nil)
    }

    @_optimize(size)
    private func tellWaiting(_ id: String?) {
        let waiters = waiting
        waiting = []
        for waiter in waiters { waiter(id) }
    }

    /// Runs `action` with its feedback ID: now when it's known, else once its send ends (nil: it
    /// never lands in this session). At most 8 wait; past it, the oldest is told nil.
    @_optimize(size)
    func whenLanded(_ action: @escaping (String?) -> Void) {
        if let id = landedId, state != .deleted { return action(id) }
        guard state == .holding || state == .sending else { return action(nil) }
        waiting.append(action)
        if waiting.count > InstantPins.maxWaiting { waiting.removeFirst()(nil) }
    }

    /// Its pin in the pin layer: yours, its own words, no number.
    @_optimize(size)
    var summary: PinSummary {
        PinSummary(id: localId, number: 0, x: Double(position.x), y: Double(position.y),
                   type: type, mine: true, preview: comment, createdAt: sentAt)
    }

    /// Its thread from its own words, before the server's: you, now, its images, no replies yet.
    @_optimize(size)
    var thread: PinThread {
        var images: [PinImage] = []
        for (index, image) in self.images.enumerated() {
            guard let url = InstantPins.localImageURL(key, index: index) else { continue }
            images.append(PinImage(id: url.absoluteString, url: url, width: PintivNumber.int(image.size.width),
                                   height: PintivNumber.int(image.size.height)))
        }
        return PinThread(id: localId, author: .you, comment: comment, type: type, createdAt: sentAt, images: images)
    }
}

/// The instant pins' rules (unit tests run them).
enum InstantPins {
    /// What Delete does to a just-sent pin.
    enum Delete {
        /// Held for Undo: as Undo, nothing is sent (the comment goes; it isn't put back in the field).
        case asUndo
        /// On its way or saved on the device: hidden now, never sent again (after a relaunch too),
        /// and deleted on the server if it lands anyway.
        case withdraw
        /// Landed (its ID known): deleted on the server, as any of your pins.
        case onServer
        /// Refused for good (or landed with no ID): the pin goes, nothing to do on the server.
        case removeOnly
        /// Already gone.
        case none
    }

    @_optimize(size)
    static func delete(_ state: SentPin.State, landedId: String?) -> Delete {
        switch state {
        case .deleted: return .none
        case .holding: return .asUndo
        case .refused: return .removeOnly
        case .landed, .sending, .saved:
            if landedId != nil { return .onServer }
            return state == .landed ? .removeOnly : .withdraw
        }
    }

    /// How many threads are loaded ahead when pin mode opens: the first few on screen.
    static let prefetchCount = 3
    /// A thread loaded ahead is used within this long, else loaded again on open.
    static let prefetchFresh: TimeInterval = 60
    /// How long a thread's load runs before VoiceOver hears "Loading" (when it hasn't come by then).
    static let spokenLoadingAfter: TimeInterval = 0.3
    /// At most this many calls wait for one pin's feedback ID.
    static let maxWaiting = 8

    static let localPrefix = "pintiv-local:"
    static let localImageScheme = "pintiv-local-image"

    static func isLocal(_ id: String) -> Bool { id.hasPrefix(localPrefix) }

    /// A local image's link, never fetched: its image is the pin's own (in the thread's image cache).
    static func localImageURL(_ key: UUID, index: Int) -> URL? {
        URL(string: localImageScheme + "://" + key.uuidString + "/" + String(index))
    }

    /// What a thread shows after a failed load: nothing the first time (the person's next action
    /// tries again, quietly); today's line from the second.
    static func showsLoadFailure(failures: Int) -> Bool { failures >= 2 }
}
