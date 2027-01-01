#if DEBUG
import FeedbackNetwork
import Foundation
import ImageIO
import UIKit

extension Pintiv {
    /// Debug builds only, for the sample apps' UI tests and screenshots: the feedback flow talks
    /// to an in-process stub instead of any server (nothing leaves the device). The real network
    /// layer runs on top of it (drafts, idempotency keys, retries), only HTTP is faked.
    ///
    /// The script is `key=value` pairs separated by `;`:
    /// - `submissions=500,201`: the status of each `POST /v1/submissions` in turn (the last one
    ///   repeats; default `201`). Retries are off, so one tap is one request.
    /// - `replies=500,201`: the status of each `POST /v1/sdk/feedback/{id}/replies` in turn (the
    ///   last one repeats; `0` is no network); `replyDelay=2`: seconds each reply takes. A retry
    ///   under the same `Idempotency-Key` gets the reply made then, as the server answers.
    /// - `methods=email,google,apple`: the config's `signIn.methods` (default all three).
    /// - `scheme=pintivsample`: the config's `signIn.callbackScheme` (default `pintivsample`;
    ///   `scheme=` leaves it out). Google and Apple show only when the app also registers it in
    ///   its `CFBundleURLTypes`, as the samples do.
    /// - `delay=2`: seconds each submission takes (default 0.5).
    /// - `offline=1`: the device has no connection (the path is reported unusable, and the
    ///   submissions and My feedback routes fail as with no network; the config still answers, as
    ///   the cached copy would) until the app next comes to the foreground: then it is back online,
    ///   and the reports saved meanwhile send themselves.
    /// - `signedIn=1`: start with an end-user session.
    /// - `entry=choose`: the config's `entry` asks for the chooser (default `capture`, today's
    ///   behavior), with a capture option and an ideas-board link.
    /// - `behavior=this_screen`: the capture option's behavior (default `pick_screen`).
    /// - `board=https://127.0.0.1/ideas`: the ideas board's link (default `https://127.0.0.1/ideas`,
    ///   the device itself, so nothing leaves it; `board=` leaves the link option out).
    /// - `display=0.06,1`: the config's `display` tint and border (default `0.06,1`, the server's
    ///   defaults; `display=` leaves `display` out, so the theme's dim shows; a tint over 0.5, which
    ///   the spec doesn't allow, shows the SDK's fallback, the theme's dim).
    /// - `pins=1`: pins on the screen: the config's `features.pins` is `everyone`, with the
    ///   statuses Open, Planned and Fixed, and the pins routes are answered in memory: five fixture
    ///   pins on every screen, filtered as a server would, plus the pins sent from this run (as
    ///   `mine`). Upvotes toggle and replies append. `pins=0` or absent: off (0.2.0's pin mode).
    /// - `pinsOff=1` (with `pins=1`): the config still says pins are on, but every pins route
    ///   answers `403` `{"error":{"code":"feature_off",...}}`, as the server does when it doesn't
    ///   serve pins to this build.
    /// - `features=drawing,similar,myFeedback,screenshotPrompt,shake` (or `features=all`): those
    ///   features are `everyone` in the config (absent: all `off`); a `name:testers` entry makes
    ///   one `testers`. The similar feedback and My feedback routes are answered in memory with
    ///   fixtures (three similar items; four of the person's own: a new team reply, an open item,
    ///   a fix in a later version than the running app, and a fix in this one), shaped exactly as
    ///   the spec's `SdkMyFeedbackList`.
    /// - `myFeedbackEmpty=1`: My feedback has nothing (its empty state, with Leave feedback).
    /// - `myFeedbackExtras=1`: My feedback's items also carry the optional fields the spec doesn't
    ///   define (`newReplyCount`, `upvoteCount`, `fixedAt`, the replies as a list, and on the first three
    ///   a thumbnail link drawn in memory).
    /// - `poweredBy=0`: the config's `branding.poweredBy` is false (absent: true).
    /// - `brandTheme=light|dark|auto`, `accent=#RRGGBB`, `accentDark=#RRGGBB`: the config's
    ///   `branding.theme`, `accentColor` and `accentColorDark`, sent as given (so a malformed value
    ///   shows the SDK's fallback); `branding` is sent whole, as the server does, once one is given.
    /// - `similarFails=1`: `POST /v1/sdk/similar` answers `429`.
    /// - `myFeedbackOff=1`: the My feedback routes answer `403` `feature_off`.
    /// - `tourTips=1`, `tourWhereToFind=0`, `tourText=Settings › Help`: the config's `tour` (absent
    ///   without them). `tips` is the older servers' switch for the retired first-time tips: sent
    ///   as given, and the SDK ignores it.
    /// - `browse=own` or `browse=everyone`: the value of the config's `pinsBrowse` field, the same
    ///   for store and testers' builds (default `off`; the field is always sent, as the server
    ///   does). The SDK ignores it: this only lets tests check that, whatever it says.
    /// - `moderation=1` (with `pins=1`): the report and hide routes are answered in memory (a
    ///   reported pin and every pin of a hidden person leave the list and their threads `404`;
    ///   `GET /v1/sdk/hidden-people` lists who was hidden, `DELETE` shows them again); without it
    ///   they answer `404`, as a server older than them does, so ⋯ offers Close alone. With
    ///   `offline=1` they fail as with no network (so ⋯ offers Close, with nothing said).
    /// - `names=1` (with `pins=1`): the fixture pins' comments are by someone the app identified
    ///   (`byline` `identified`, "Sam R.", as the spec's example); without it they are "App user".
    ///   Every pin, thread and reply carries its `byline`, as the server does.
    /// - `ownPin=1` (with `pins=1`): the first fixture pin on each screen is the person's own
    ///   ("You", with the team's reply and one of their own), so its ⋯ offers Delete.
    ///   `ownPin=2`: the same pin with no reply from the team (one of their own alone), so its ⋯
    ///   also offers Edit. `PATCH /v1/sdk/feedback/{id}` edits the person's own comment while no
    ///   team reply is on it (`409 edit_closed` after one; `404` for anyone else's), and a reply's
    ///   delete is `409 edit_closed` once a team reply follows it, as the server does.
    ///   `DELETE /v1/sdk/feedback/{id}` and `DELETE .../replies/{replyId}` take the person's own
    ///   pin or reply off (`404` for anyone else's). `POST`/`DELETE
    ///   /v1/sdk/me/feedback/{id}/archive` archive and restore the person's own (archived pins
    ///   leave the list), and `GET /v1/sdk/me/feedback?archived=true` lists them after two
    ///   archived fixtures, each `listUntil` 90 days after its `archivedAt`.
    /// - `answers=1` (with `pins=1`): the first fixture pin is the person's own with `newReply`
    ///   (its thread's team reply `isNew`; fetching the thread marks it seen), the third (Fixed) is
    ///   `fixed` with `fixedIn` `6.0.4` (its thread too), and four more pins sit at one spot so
    ///   they group in a bubble.
    /// - Answers and trust (with `pins=1`): the third fixture pin (Fixed) is `fixed`, in the
    ///   version after the running app's (so its thread shows the update line); `fixedIn=6.0.4`
    ///   sets that version, `fixedIn=none` leaves it out ("Fixed"). The second pin has two 🔥 (any
    ///   emoji works on both reaction routes). With `ownPin=1`, the team's reply on the person's
    ///   own pin is `isNew` (and the pin `newReply`) until its thread is first fetched.
    /// - `appUpdates=person@example.com`: the app identified the person (the stub network gets a
    ///   made-up identity token, never a real one) and the config's answer to a request with it
    ///   says their updates go to that email (`updates`, `via` `app`), so Updates starts on with
    ///   its popover and pintiv's sign-in never shows.
    /// - `hiding=standard|secure_fields_only|none`: the config's `screenshotHiding` (Hide in
    ///   screenshots), sent as given, so an unknown value shows the SDK's fallback (`standard`);
    ///   absent: the field is left out.
    /// - `fixAskLegacy=1` (with `fixAsk=1`): the ask leaves out the report's details, as an older
    ///   server does, so the card reads My feedback for them.
    /// - `fixAsk=1`: the config carries a due "Is this fixed for you?" (`fixAsk`) for My
    ///   feedback's third fixture ("The timer digits blur during saccades.", fixed in the running
    ///   app's version), until it is answered or shown in this run, as the server serves it;
    ///   `POST /v1/sdk/fix-asks/{id}/shown` and `.../answer` are answered in memory (`200`; with
    ///   `offline=1` they fail as with no network, so the answer waits on the device).
    /// - `threadDelay=2` (with `pins=1`): seconds a pin's thread takes to answer (default 0.15, as
    ///   every pins route), so the thread's first frame (the pin list's entry alone) can be seen.
    /// - `anchoredPins=1` (with `pins=1`): each fixture pin is anchored to what the app's window
    ///   shows at its spot when the screen's pins are first fetched (as a pin dropped there would
    ///   be), so the pins move with the content when the app scrolls under pin mode; all five are on
    ///   the running version, so all five show.
    /// - `threadFails=N` (with `pins=1`): the first N thread loads answer `503` (a failed load shows
    ///   nothing the first time; the next action tries again).
    /// - `longComment=1` (with `pins=1`): the first fixture pin's comment is longer than the list's
    ///   preview (which, as the server's, is the comment's first 140 code points, cut wherever that
    ///   falls), so its thread opens on the cut preview.
    /// - `sandboxSamples=1`: the config's `sandboxSamples` is true (the stub's key is a sandbox
    ///   key), so pin mode shows the sandbox samples; `appName=<name>`: the config's `appName`
    ///   (absent: left out, so the app's display name signs the replies).
    ///
    /// With the pins routes answered (`pins=1`), each pin also has the five reactions
    /// (`PUT`/`DELETE .../reactions/{reaction}` toggle the caller's, kept per pin; `thumbs_up` is
    /// an ordinary reaction, apart from the upvotes, as on the server), each reply takes the same five as emoji (`PUT`/`DELETE
    /// .../replies/{replyId}/reactions/{emoji}`, kept per reply; 👍 there is an ordinary
    /// reaction), and replies take `multipart/form-data` with up to 3 images, answered with links
    /// on `127.0.0.1` (never loaded from anywhere: nothing leaves the device). A submission's own
    /// images come back on its thread the same way.
    /// - `buildReview=1`: App Review is on for this build (the config's `reviewBuild.capture`,
    ///   answered only to a tester build that names itself in full, as the server does), and the
    ///   two capture routes are answered in memory: a screen is `image_needed` until its image
    ///   came, then `exists`; taps are `recorded`. Each stored image (already masked) is also
    ///   written to the app's Caches folder, `pintiv-debug-build-review/`, so the sample's
    ///   screenshots can show what left the device. Debug builds with the stub only.
    /// - `reviewPins=1` (with `buildReview=1`): App Review's review pins.
    ///   `GET /v1/sdk/review-build/pins` answers one of the team's pins set to Team and testers on every screen ("Alex K.", `AK`, no replies yet), to a tester build that
    ///   names itself in full only (else `403` `not_a_tester_build` or `400`, as the server); a
    ///   reply on it (`POST /v1/sdk/feedback/{id}/replies` with the same build headers) is the
    ///   caller's own ("You") and is kept in memory, so the pin shows it when opened again; with
    ///   pins off (no `pins=1`), it is refused (`403` `feature_off`), as the server does today.
    ///   The pin and each reply take the five reactions (`PUT`/`DELETE
    ///   /v1/sdk/feedback/{id}/reactions/{reaction}` and `.../replies/{replyId}/reactions/{emoji}`,
    ///   with the same build headers; the caller's kept in memory, answered as the ordinary list,
    ///   no votes), refused with pins off as a reply is.
    /// - `reviewTeamReply=1` (with `reviewPins=1`): the team answers each reply of the caller's
    ///   ("Great, thanks for checking!", from "Alex K.", `AK`), shown the next time the review pins
    ///   are asked for (the next time pin mode opens), as the server serves the team's replies.
    /// - `openRequests=Settings,Profile`: the screens the team asked this build's testers to open
    ///   (`reviewBuild.openRequests`), sent with `buildReview=1` only.
    ///
    /// Pass nil to go back to the real network.
    @_spi(PintivDebug)
    public static func useStubNetwork(_ script: String?) {
        PintivMain.run {
            guard let script else {
                HTTPTransportDebugStub.transport = nil
                FixAskCoordinator.shared.network = { NetworkBridge.network }
                DebugThumbnails.isOn = false
                PinImage.debugImageHost = nil
                FeedbackSession.shared.resetServicesForDebug()
                OutboxCoordinator.shared.network = { NetworkBridge.network }
                OutboxCoordinator.shared.hasWaiting = OutboxCoordinator.defaultHasWaiting
                StubConnectivity.shared.start(offline: false)
                PintivReachability.shared.overrideForDebug(offline: nil)
                return
            }
            DebugThumbnails.isOn = true
            PinImage.debugImageHost = StubPins.imageHost
            let stub = StubScript(script)
            // The stub's outbox is a folder of its own (never the real one, so nothing saved
            // against the stub is ever sent to a pintiv host, and the other way round), kept across
            // runs so a report saved in one run sends in the next. Its hashing key, likewise, is in
            // the debug store kept for the stub's outbox.
            let outboxDirectory = OutboxStore.defaultDirectory()?.deletingLastPathComponent()
                .appendingPathComponent("outbox-debug-stub", isDirectory: true)
            let transport = StubTransport(script: stub)
            // The app's own network never reaches a pintiv host: its usage batches go to the stub, the rest fails.
            HTTPTransportDebugStub.transport = transport
            let network = PintivNetwork(transport: { _ in transport },
                                        secureStore: StubSecureStore(),
                                        outboxDirectory: outboxDirectory,
                                        // Its kept draft, likewise, in a folder of its own.
                                        draftDirectory: DraftFile.defaultDirectory()?.deletingLastPathComponent()
                                            .appendingPathComponent("draft-debug-stub", isDirectory: true),
                                        // Its made-up configs' Branding is never kept as the app's.
                                        keepsBranding: false,
                                        // Its saved answers to "Is this fixed for you?", likewise.
                                        fixAnswersDirectory: PintivNetwork.fixAnswersDirectory()?.deletingLastPathComponent()
                                            .appendingPathComponent("fix-answers-debug-stub", isDirectory: true))
            network.setProjectKeyProvider { PintivStore.shared.read(\.projectKey) ?? "pk_test_stub" }
            network.setBuildKindProvider { NetworkBridge.currentBuildKind }
            network.setConfiguredBase(PintivStore.shared.read(\.apiHost).base)
            LiveConfig.observe(network)
            network.setEventSink(withReason: NetworkBridge.eventSink)
            var policy = RetryPolicy()
            policy.maxRetries = 0
            network.retryPolicy = policy
            if stub.appUpdatesEmail != nil { network.identify(token: StubTransport.identityToken) }
            if stub.signedIn {
                // A session: the next reset() has something to forget.
                network.resetMarker.markSet()
                NetworkBridge.network.resetMarker.markSet()
                network.sessions.save(StubTransport.sessionToken, projectKey: network.sessionScope(PintivStore.shared.read(\.projectKey) ?? "pk_test_stub"),
                                      epoch: network.sessions.epoch)
            }
            let session = FeedbackSession.shared
            session.servicesProvider = {
                FeedbackServices(sending: network, signIn: network, clock: network.clock, pins: network, features: network,
                                 reviewPins: network)
            }
            session.immediateDecision = { network.immediateOpenDecision() }
            session.awaitedDecision = { await network.openDecision() }
            session.freshDecision = { network.freshOpenDecision() }
            session.followOnFreshDecision = { network.freshOpenDecision(joinRunning: false) }
            // A named button's open (`feedback(from:placement:)`) asks the stub too, never a pintiv host.
            session.placementDecisions = FeedbackSession.placementDecisions(network: network)
            network.setOutboxEventSink(OutboxEvents.sink)
            // `-pintivDebugOutboxClear YES`: a UI test starts with no saved report (debug only).
            if UserDefaults.standard.bool(forKey: "pintivDebugOutboxClear") { network.outbox?.removeAll() }
            // `-pintivDebugDraftClear YES`: a UI test starts with no kept draft, so an earlier
            // test's unsent comment isn't offered back ("Continue your comment?") (debug only).
            if UserDefaults.standard.bool(forKey: "pintivDebugDraftClear") { network.discardDraft() }
            // `-pintivDebugReviewAskClear YES`: App Review's tip starts not dismissed (debug only).
            if UserDefaults.standard.bool(forKey: "pintivDebugReviewAskClear") { ReviewAskStore.shared.clear() }
            OutboxCoordinator.shared.network = { network }
            OutboxCoordinator.shared.hasWaiting = { network.hasSavedReports }
            FixAskCoordinator.shared.network = { network }
            // The stub's person has sent feedback (My feedback's fixtures), so the ask is looked for.
            if stub.fixAsk { network.reporterMarker.markSent() }
            StubConnectivity.shared.start(offline: stub.offline)
        }
    }
}

/// `offline=1`: no connection until the app next comes to the foreground.
final class StubConnectivity: @unchecked Sendable {
    static let shared = StubConnectivity()
    private let lock = NSLock()
    private var offlineNow = false
    /// Main thread only.
    private var observer: NSObjectProtocol?

    var isOffline: Bool { lock.pintivLocked { offlineNow } }

    @MainActor
    func start(offline: Bool) {
        lock.pintivLocked { offlineNow = offline }
        PintivReachability.shared.overrideForDebug(offline: offline)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard offline else { return }
        // Back online when the app returns after it went to the background (not at launch, when
        // a scene-based app gets `willEnterForeground` too).
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StubConnectivity.shared.wentToBackground() }
        }
    }

    @MainActor
    private func wentToBackground() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                          object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StubConnectivity.shared.start(offline: false) }
        }
    }
}

extension FeedbackSession {
    func resetServicesForDebug() {
        servicesProvider = { .live }
        immediateDecision = { NetworkBridge.network.immediateOpenDecision() }
        awaitedDecision = { await NetworkBridge.network.openDecision() }
        freshDecision = FeedbackSession.liveFreshDecision
        followOnFreshDecision = FeedbackSession.liveFollowOnFreshDecision
        placementDecisions = FeedbackSession.livePlacementDecisions
    }
}

/// The stub's script, parsed.
struct StubScript: Sendable {
    var submissions: [Int] = [201]
    /// `replies=500,201`: the status of each `POST .../replies` in turn (the last one repeats;
    /// empty: the pins stub answers each); `0` is no network. `replyDelay=2`: seconds each takes.
    var replies: [Int] = []
    var replyDelay: TimeInterval = 0
    var methods: [String] = ["email", "google", "apple"]
    var scheme: String? = "pintivsample"
    var delay: TimeInterval = 0.5
    var signedIn = false
    var offline = false
    var chooses = false
    var behavior = "pick_screen"
    var board: String? = "https://127.0.0.1/ideas"
    var display: (tint: Double, border: Bool)? = (0.06, true)
    var pins = false
    var pinsOff = false
    var features: [String: String] = [:]
    var poweredBy = true
    /// The config's `branding.theme`, `accentColor` and `accentColorDark`, as given.
    var brandTheme: String?
    var accent: String?
    var accentDark: String?
    var similarFails = false
    var myFeedbackOff = false
    var myFeedbackExtras = false
    var myFeedbackEmpty = false
    /// The config's `tour` (absent unless one of these is given).
    var tourTips: Bool?
    var tourWhereToFind: Bool?
    var tourText: String?
    /// The config's `pinsBrowse` for both builds: `off`, `own` or `everyone`. The SDK ignores it.
    var pinsBrowse = "off"
    /// The fixture pins' authors are people the app identified.
    var names = false
    var moderation = false
    /// The first fixture pin on each screen is the person's own (`mine`, by "You"), with the
    /// team's reply and one of their own.
    var ownPin = false
    /// `ownPin=2`: the person's own pin has no team reply (Edit shows).
    var ownPinOpen = false
    /// `answers=1`: the reply dot, a fixed pin and a busy spot.
    var answers = false
    /// `fixedIn=6.0.4` (or `none`): the Fixed fixture pin's fix version (absent: the one after the
    /// running app's, so its thread shows the update line).
    var fixedIn: String?
    /// The config's `updates` email (`via` `app`), sent to a request with the identity token.
    var appUpdatesEmail: String?
    /// The config's `screenshotHiding`, sent as given (absent unless `hiding=` is given; the SDK
    /// reads anything it doesn't know as `standard`).
    var screenshotHiding: String?
    /// `sandboxSamples=1` and `appName=…`: the sandbox samples.
    var sandboxSamples = false
    var appName: String?
    /// `fixAsk=1`: a due "Is this fixed for you?" in the config, its routes answered in memory.
    var fixAsk = false
    /// `fixAskLegacy=1`: the ask without the report's details (an older server).
    var fixAskLegacy = false
    /// `buildReview=1`: App Review on, its routes answered in memory.
    var buildReview = false
    /// `reviewPins=1`: App Review's review pins answered in memory.
    var reviewPins = false
    /// `reviewTeamReply=1`: the team answers the caller's replies on the review pin.
    var reviewTeamReply = false
    /// `openRequests=`: the screens the team asked testers to open.
    var openRequests: [String] = []
    /// `keepSent=1`: each accepted submission's screenshot (already masked) and its screen name are
    /// written to the app's Caches folder, `pintiv-debug-sent/`, so a sample's simulator test can
    /// check what left the device; with the headers it and the last events batch went with (the
    /// `User-Agent` among them), and the events batch answered as the server does. Debug builds with
    /// the stub only.
    var keepSent = false
    /// `threadDelay=`: seconds a pin's thread takes (nil: as every pins route).
    var threadDelay: TimeInterval?
    /// `threadFails=N`: the first N thread loads answer `503`.
    var threadFails = 0
    /// `longComment=1`: the first fixture pin's comment is longer than the preview.
    var longComment = false
    /// `anchoredPins=1`: the fixture pins are anchored to what shows at their spot.
    var anchoredPins = false

    init(_ text: String) {
        for pair in text.split(separator: ";") {
            // Empty values are kept (`scheme=` leaves the scheme out).
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "replies":
                replies = Array(parts[1].split(separator: ",").compactMap { Int($0) }
                    .filter { $0 == 0 || (100...599).contains($0) }.prefix(20))
            case "replyDelay":
                if let seconds = TimeInterval(parts[1]), seconds.isFinite { replyDelay = min(30, max(0, seconds)) }
            case "submissions":
                let statuses = parts[1].split(separator: ",").compactMap { Int($0) }.filter { (100...599).contains($0) }
                if !statuses.isEmpty { submissions = Array(statuses.prefix(20)) }
            case "methods":
                methods = parts[1].split(separator: ",").map(String.init).filter { !$0.isEmpty }
            case "scheme":
                scheme = parts[1].isEmpty ? nil : String(parts[1].prefix(63))
            case "delay":
                if let seconds = TimeInterval(parts[1]), seconds.isFinite { delay = min(30, max(0, seconds)) }
            case "offline":
                offline = parts[1] == "1"
            case "signedIn":
                signedIn = parts[1] == "1"
            case "entry":
                chooses = parts[1] == "choose"
            case "behavior":
                behavior = String(parts[1].prefix(20))
            case "display":
                let values = parts[1].split(separator: ",")
                if values.count == 2, let tint = Double(values[0]), tint.isFinite {
                    display = (min(1, max(0, tint)), values[1] == "1")
                } else {
                    display = nil
                }
            case "pins":
                pins = parts[1] == "1"
            case "keepSent":
                keepSent = parts[1] == "1"
            case "pinsOff":
                pinsOff = parts[1] == "1"
            case "features":
                let names = ["drawing", "similar", "myFeedback", "screenshotPrompt", "shake"]
                for entry in parts[1].split(separator: ",").prefix(10) {
                    let pieces = entry.split(separator: ":").map(String.init)
                    let level = pieces.count == 2 && pieces[1] == "testers" ? "testers" : "everyone"
                    if pieces.first == "all" {
                        for name in names { features[name] = level }
                    } else if let name = pieces.first, names.contains(name) {
                        features[name] = level
                    }
                }
            case "poweredBy":
                poweredBy = parts[1] != "0"
            case "brandTheme":
                brandTheme = String(parts[1].prefix(20))
            case "accent":
                accent = parts[1].isEmpty ? nil : String(parts[1].prefix(20))
            case "accentDark":
                accentDark = parts[1].isEmpty ? nil : String(parts[1].prefix(20))
            case "similarFails":
                similarFails = parts[1] == "1"
            case "myFeedbackOff":
                myFeedbackOff = parts[1] == "1"
            case "myFeedbackEmpty":
                myFeedbackEmpty = parts[1] == "1"
            case "myFeedbackExtras":
                myFeedbackExtras = parts[1] == "1"
            case "board":
                board = parts[1].isEmpty ? nil : String(parts[1].prefix(2048))
            case "tourTips":
                tourTips = parts[1] != "0"
            case "tourWhereToFind":
                tourWhereToFind = parts[1] != "0"
            case "browse":
                pinsBrowse = ["own", "everyone"].contains(parts[1]) ? String(parts[1]) : "off"
            case "tourText":
                tourText = parts[1].isEmpty ? nil : String(parts[1].prefix(200))
            case "moderation":
                moderation = parts[1] == "1"
            case "names":
                names = parts[1] == "1"
            case "threadDelay":
                if let seconds = TimeInterval(parts[1]), seconds.isFinite { threadDelay = min(30, max(0, seconds)) }
            case "threadFails":
                threadFails = min(10, max(0, Int(parts[1]) ?? 0))
            case "longComment":
                longComment = parts[1] == "1"
            case "anchoredPins":
                anchoredPins = parts[1] == "1"
            case "ownPin":
                ownPin = parts[1] == "1" || parts[1] == "2"
                ownPinOpen = parts[1] == "2"
            case "answers":
                answers = parts[1] == "1"
            case "fixedIn":
                fixedIn = parts[1].isEmpty ? nil : String(parts[1].prefix(64))
            case "appUpdates":
                appUpdatesEmail = parts[1].isEmpty ? nil : String(parts[1].prefix(320))
            case "fixAskLegacy":
                fixAskLegacy = parts[1] == "1"
            case "fixAsk":
                fixAsk = parts[1] == "1"
            case "sandboxSamples":
                sandboxSamples = parts[1] == "1"
            case "appName":
                appName = parts[1].isEmpty ? nil : String(parts[1].prefix(200))
            case "hiding":
                screenshotHiding = parts[1].isEmpty ? nil : String(parts[1].prefix(40))
            case "buildReview":
                buildReview = parts[1] == "1"
            case "reviewPins":
                reviewPins = parts[1] == "1"
            case "reviewTeamReply":
                reviewTeamReply = parts[1] == "1"
            case "openRequests":
                openRequests = parts[1].split(separator: ",").map(String.init).filter(BuildReviewKey.isValid).prefix(10)
                    .map { $0 }
            default:
                continue
            }
        }
    }
}

/// Answers the SDK's requests in process, from the script. Records nothing but counts.
final class StubTransport: HTTPTransporting, @unchecked Sendable {
    static let sessionToken = "pses_" + String(repeating: "s", count: 43)
    /// `appUpdates=`: a made-up identity token (`{"alg":"none"}`, `{"sub":"stub-person"}`, no
    /// signature anyone checks), so the stub network has an identified person.
    static let identityToken = "eyJhbGciOiJub25lIn0.eyJzdWIiOiJzdHViLXBlcnNvbiJ9.c3R1Yg"

    private let script: StubScript
    private let lock = NSLock()
    private var submissionCount = 0
    /// Thread loads answered so far (`threadFails`).
    private var threadLoads = 0
    private var idempotencyKeys: [String] = []
    private let pinsStub: StubPins
    private let featuresStub: StubFeatures
    private let buildReviewStub = StubBuildReview()
    private let reviewPinsStub = StubReviewPins()
    private let fixAskStub: StubFixAsks

    init(script: StubScript) {
        self.script = script
        let archive = StubArchive()
        let pinsStub = StubPins(names: script.names, ownPin: script.ownPin, ownPinOpen: script.ownPinOpen,
                                archive: archive, answers: script.answers, fixedIn: script.fixedIn,
                                longComment: script.longComment, anchored: script.anchoredPins)
        pinsStub.moderation = script.moderation
        self.pinsStub = pinsStub
        archive.preview = { [weak pinsStub] id in pinsStub?.ownPreview(id) }
        fixAskStub = StubFixAsks(legacy: script.fixAskLegacy)
        featuresStub = StubFeatures(similarFails: script.similarFails, myFeedbackOff: script.myFeedbackOff,
                                    myFeedbackExtras: script.myFeedbackExtras, archive: archive)
        featuresStub.myFeedbackEmpty = script.myFeedbackEmpty
    }

    /// How many replies were posted (for `replies=`).
    private var replyCount = 0

    /// The idempotency keys seen, in order (for the stub's own checks).
    var keysForDebug: [String] { lock.pintivLocked { idempotencyKeys } }

    func send(_ request: APIRequest) async -> Result<HTTPResponse, TransportFailure> {
        let json = ["Content-Type": "application/json"]
        switch (request.method, request.path) {
        case (.get, "/v1/sdk/config"):
            var signIn: [String: Any] = ["methods": script.methods]
            if let scheme = script.scheme { signIn["callbackScheme"] = scheme }
            var config: [String: Any] = [
                "enabled": true, "excludedScreenIds": [String](), "cacheSeconds": 600, "signIn": signIn,
                "upload": ["maxBytes": 5_242_880, "allowedTypes": ["image/jpeg", "image/png"]],
            ]
            if let display = script.display {
                config["display"] = ["tint": display.tint, "border": display.border]
            }
            // `entry` is always sent, as the server does: capture unless the chooser is on.
            config["entry"] = ["mode": "capture", "options": [Any]()]
            if script.chooses {
                var options: [[String: Any]] = [["kind": "capture", "behavior": script.behavior]]
                if let board = script.board { options.append(["kind": "link", "url": board, "icon": "ideas"]) }
                config["entry"] = ["mode": "choose", "options": options]
            }
            var features: [String: Any] = script.features
            if script.pins { features["pins"] = "everyone" }
            if !features.isEmpty { config["features"] = features }
            if script.pins || !script.features.isEmpty { config["statuses"] = StubPins.statuses }
            if script.brandTheme != nil || script.accent != nil || script.accentDark != nil {
                config["branding"] = ["theme": script.brandTheme ?? "auto", "accentColor": script.accent ?? NSNull(),
                                      "accentColorDark": script.accentDark ?? NSNull(), "logoUrl": NSNull(),
                                      "poweredBy": script.poweredBy] as [String: Any]
            } else if !script.poweredBy {
                config["branding"] = ["poweredBy": false]
            }
            config["pinsBrowse"] = ["builds": script.pinsBrowse, "testers": script.pinsBrowse]
            if let hiding = script.screenshotHiding { config["screenshotHiding"] = hiding }
            config["sandboxSamples"] = script.sandboxSamples
            if script.fixAsk, let ask = fixAskStub.due() { config["fixAsk"] = ask }
            if let appName = script.appName { config["appName"] = appName }
            // As the server: capture only for a tester build named in full.
            let namesTesterBuild = ["debug", "testflight", "internal"].contains(request.headers[BuildKind.headerName] ?? "")
                && request.headers[AppBuild.versionHeader] != nil && request.headers[AppBuild.buildHeader] != nil
            let capture = script.buildReview && namesTesterBuild
            config["reviewBuild"] = ["capture": capture, "maxImageEdge": 1600, "maxScreensPerBuild": 400,
                                     "openRequests": capture ? script.openRequests : [String]()] as [String: Any]
            // As the server: the person's updates only in an answer to their identity token.
            if let email = script.appUpdatesEmail, request.headers["Authorization"] != nil {
                config["updates"] = ["via": "app", "email": email]
            }
            if script.tourTips != nil || script.tourWhereToFind != nil || script.tourText != nil {
                var tour: [String: Any] = [:]
                if let tips = script.tourTips { tour["tips"] = tips }
                if let whereToFind = script.tourWhereToFind { tour["whereToFind"] = whereToFind }
                if let text = script.tourText { tour["whereToFindText"] = text }
                config["tour"] = tour
            }
            let body = (try? JSONSerialization.data(withJSONObject: config)) ?? Data()
            return .success(HTTPResponse(status: 200, headers: json, body: body))
        case (.post, "/v1/sdk/review-build/screens"), (.post, "/v1/sdk/review-build/taps"):
            if StubConnectivity.shared.isOffline { return .failure(.network) }
            guard script.buildReview else {
                return .success(HTTPResponse(status: 403, headers: json,
                                             body: Data(#"{"error":{"code":"review_builds_off","message":"stub"}}"#.utf8)))
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            return .success(buildReviewStub.answer(request))
        case (.post, let path) where script.fixAsk && path.hasPrefix("/v1/sdk/fix-asks/"):
            try? await Task.sleep(nanoseconds: 200_000_000)
            if StubConnectivity.shared.isOffline { return .failure(.network) }
            return .success(fixAskStub.answer(request))
        case (.post, "/v1/submissions") where StubConnectivity.shared.isOffline,
             (_, _) where StubConnectivity.shared.isOffline && StubFeatures.handles(request),
             (_, _) where StubConnectivity.shared.isOffline
                && (request.path.hasPrefix("/v1/sdk/hidden-people") || request.path.hasSuffix("/report")):
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .failure(.network)
        case (_, _) where (script.pins || !script.features.isEmpty) && StubArchive.handles(request):
            try? await Task.sleep(nanoseconds: 150_000_000)
            if script.pinsOff, script.features.isEmpty { return .success(StubPins.featureOff) }
            return .success(featuresStub.archive.answer(request))
        case (_, _) where !script.features.isEmpty && StubFeatures.handles(request):
            try? await Task.sleep(nanoseconds: 150_000_000)
            return .success(featuresStub.answer(request))
        case (.get, "/v1/sdk/review-build/pins"):
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard script.buildReview, script.reviewPins else {
                return .success(HTTPResponse(status: 403, headers: json,
                                             body: Data(#"{"error":{"code":"review_builds_off","message":"stub"}}"#.utf8)))
            }
            return .success(reviewPinsStub.pins(request))
        case (.post, let path) where script.buildReview && script.reviewPins && reviewPinsStub.isReply(path):
            try? await Task.sleep(nanoseconds: 300_000_000)
            // As the server today: a reply on someone else's item needs pins (or similar) on.
            guard script.pins || script.features["similar"] != nil else { return .success(StubPins.featureOff) }
            return .success(reviewPinsStub.reply(request, teamAnswers: script.reviewTeamReply))
        case (_, let path) where script.buildReview && script.reviewPins && reviewPinsStub.isReaction(path):
            try? await Task.sleep(nanoseconds: 150_000_000)
            // As a reply: someone else's item needs pins (or similar) on.
            guard script.pins || script.features["similar"] != nil else { return .success(StubPins.featureOff) }
            return .success(reviewPinsStub.react(request))
        case (_, let path) where script.pins && path.hasPrefix("/v1/sdk/hidden-people"):
            try? await Task.sleep(nanoseconds: 150_000_000)
            if script.pinsOff { return .success(StubPins.featureOff) }
            return .success(pinsStub.hiddenPeople(request))
        case (_, let path) where script.pins && (path == "/v1/sdk/pins" || path.hasPrefix("/v1/sdk/feedback/")):
            let isThread = request.method == .get && path.hasSuffix("/thread")
            let seconds = isThread ? (script.threadDelay ?? 0.15) : 0.15
            try? await Task.sleep(nanoseconds: PintivNumber.nanoseconds(seconds))
            if script.pinsOff { return .success(StubPins.featureOff) }
            if isThread {
                let fails: Bool = lock.pintivLocked {
                    threadLoads += 1
                    return threadLoads <= script.threadFails
                }
                if fails {
                    return .success(HTTPResponse(status: 503, headers: json,
                                                 body: Data(#"{"error":{"code":"internal","message":"stub"}}"#.utf8)))
                }
            }
            // `replies=` and `replyDelay=`: a reply that takes its time, or fails (a server error, or
            // no network), before the pins stub takes it.
            if request.method == .post, request.path.hasSuffix("/replies"), !script.replies.isEmpty || script.replyDelay > 0 {
                if script.replyDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(script.replyDelay * 1_000_000_000)) }
                let status: Int = lock.pintivLocked {
                    defer { replyCount += 1 }
                    return script.replies.isEmpty ? 201 : script.replies[min(replyCount, script.replies.count - 1)]
                }
                if status == 0 { return .failure(.network) }
                if status != 201 {
                    return .success(HTTPResponse(status: status, headers: json,
                                                 body: Data(#"{"error":{"code":"internal","message":"stub"}}"#.utf8)))
                }
            }
            return .success(pinsStub.answer(request))
        case (.post, "/v1/submissions"):
            let status: Int = lock.pintivLocked {
                let index = min(submissionCount, script.submissions.count - 1)
                submissionCount += 1
                if let key = request.headers["Idempotency-Key"] { idempotencyKeys.append(key) }
                return script.submissions[max(0, index)]
            }
            if script.delay > 0 { try? await Task.sleep(nanoseconds: PintivNumber.nanoseconds(script.delay)) }
            // As the server: the submission's ID is its pin's (a just-sent pin opens its thread by it).
            let pinId = script.pins && (200..<300).contains(status) ? pinsStub.remember(request) : nil
            if script.keepSent, (200..<300).contains(status) { StubSentSubmissions.keep(request) }
            let body = (200..<300).contains(status) ? #"{"id":"\#(pinId ?? "sub_stub")"}"#
                : #"{"error":{"code":"internal","message":"stub"}}"#
            return .success(HTTPResponse(status: status, headers: json, body: Data(body.utf8)))
        case (.post, "/v1/sdk/events") where script.keepSent:
            // As the server: every event accepted. The batch's headers are kept.
            let accepted = StubSentSubmissions.keepEvents(request)
            return .success(HTTPResponse(status: 202, headers: json,
                                         body: Data(#"{"accepted":\#(accepted),"dropped":0}"#.utf8)))
        case (.post, "/v1/auth/email/start"):
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .success(HTTPResponse(status: 202, headers: json, body: Data(#"{"status":"sent"}"#.utf8)))
        case (.post, "/v1/auth/email/verify"):
            try? await Task.sleep(nanoseconds: 300_000_000)
            return .success(HTTPResponse(status: 200, headers: json, body: Data("""
            {"sessionToken":"\(Self.sessionToken)","customer":{"method":"email","email":"someone@example.com"}}
            """.utf8)))
        case (.get, "/v1/auth/session"):
            return .success(HTTPResponse(status: 401, headers: json, body: Data(#"{"error":{"code":"invalid_session","message":"stub"}}"#.utf8)))
        default:
            return .success(HTTPResponse(status: 404, headers: json, body: Data(#"{"error":{"code":"not_found","message":"stub"}}"#.utf8)))
        }
    }
}

/// A Keychain stand-in that keeps everything in memory (debug stub only).
/// The stub's secure store: in memory (a session lasts one run), except the outbox's hashing
/// key, kept in the app's user defaults (debug builds only) so a report the stub saved in one run
/// is still the same user's in the next.
final class StubSecureStore: SecureStoring, @unchecked Sendable {
    private let memory = InMemorySecureStoreForDebug()
    private static let defaultsKey = "pintivDebugStubOutboxKey"

    /// The defaults are written on this queue, never on the caller's thread: the network calls
    /// the secure store holding a lock of its own, and a write runs the app's observers of the
    /// defaults. Reads wait for the writes queued before them.
    private static let queue: DispatchQueue = {
        let queue = DispatchQueue(label: "pintiv.debug-stub-secure-store", qos: .utility)
        queue.setSpecific(key: onQueue, value: true)
        return queue
    }()
    /// Set on `queue`: an app observer run by one of its writes may read again from there.
    private static let onQueue = DispatchSpecificKey<Bool>()

    func read(account: String) -> String? {
        guard account == PintivNetwork.outboxKeyAccountForDebug else { return memory.read(account: account) }
        let read = { UserDefaults.standard.string(forKey: Self.defaultsKey) }
        // Already on the queue (an observer of a write it made): read at once, never wait for itself.
        return DispatchQueue.getSpecific(key: Self.onQueue) == true ? read() : Self.queue.sync(execute: read)
    }

    func write(_ value: String, account: String) -> Bool {
        guard account == PintivNetwork.outboxKeyAccountForDebug else { return memory.write(value, account: account) }
        Self.queue.async { UserDefaults.standard.set(value, forKey: Self.defaultsKey) }
        return true
    }

    func delete(account: String) -> Bool {
        guard account == PintivNetwork.outboxKeyAccountForDebug else { return memory.delete(account: account) }
        Self.queue.async { UserDefaults.standard.removeObject(forKey: Self.defaultsKey) }
        return true
    }

    func deleteAll(prefix: String) {
        memory.deleteAll(prefix: prefix)
    }
}

final class InMemorySecureStoreForDebug: SecureStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]

    func read(account: String) -> String? { lock.pintivLocked { items[account] } }

    func write(_ value: String, account: String) -> Bool {
        lock.pintivLocked { items[account] = value }
        return true
    }

    func delete(account: String) -> Bool {
        lock.pintivLocked { items[account] = nil }
        return true
    }

    func deleteAll(prefix: String) {
        lock.pintivLocked { items = items.filter { !$0.key.hasPrefix(prefix) } }
    }
}
/// The pins routes, answered in memory for the debug stub (`pins=1`): five fixture pins on every
/// screen, and the pins sent from this run as `mine`. Bounded: 20 screens, 50 own pins, 100
/// replies a thread. Filters as the spec says a server does.
final class StubPins: @unchecked Sendable {
    struct Pin {
        var id: String
        var screen: String
        var number: Int
        var x: Double
        var y: Double
        var statusId: String?
        var type: FeedbackType?
        var version: String
        var createdAt: Date
        var mine: Bool
        var upvotes: Int
        var upvoted: Bool
        var comment: String
        var author: PinAuthor
        /// `names=1`: the identified author's name, as the server would show it.
        var identifiedName: String? = nil
        var anchor: PinAnchor?
        var replies: [PinReply]
        /// The reactions' counts (`thumbs_up` among them, apart from `upvotes`), and the caller's own.
        var reactionCounts: [PinReactionKey: Int] = [:]
        var reacted: Set<PinReactionKey> = []
        /// The comment's own images (a submission's `image` parts), as links on the stub's host.
        var images: [PinImage] = []
        /// `answers=1`: the team replied since the person last opened it (cleared by the thread's fetch).
        var newReply = false
        /// `answers=1`: the status is the project's fixed one, shipped in `fixedIn`.
        var fixed = false
        var fixedIn: String?
        /// The team's replies the person hasn't seen (`isNew` on the next thread answer only).
        var unseenReplyIds: Set<String> = []
    }

    static let statuses: [[String: Any]] = [
        ["id": "open", "name": "Open", "color": "#2504FD", "group": "open"],
        ["id": "planned", "name": "Planned", "color": "#1E9E5A", "group": "planned"],
        ["id": "fixed", "name": "Fixed", "color": "#8A8A8E", "group": "done"],
    ]
    static let maxScreens = 20
    static let maxMine = 50
    /// Where the stub's image links point (the device itself; nothing is served there).
    static let imageHost = "127.0.0.1"

    private let lock = NSLock()
    /// Every screen's pins (fixtures first, then own ones), by screen name.
    private var screens: [String: [Pin]] = [:]
    /// The replies made per `Idempotency-Key` (a retry under one gets the reply made then).
    private var repliesByKey: [String: PinReply] = [:]
    private var screenOrder: [String] = []
    private var mineOrder: [String] = []
    private var rememberedKeys: Set<String> = []
    /// Each remembered submission's pin, by its key (a resend under it answers the same ID).
    private var rememberedIds: [String: String] = [:]
    private let now: () -> Date
    private let currentVersion: String
    /// `names=1`: the fixtures' comments are by someone the app identified.
    private let names: Bool
    /// The identified author of the fixtures (`names=1`): the spec's own example.
    static let identifiedName = "Sam R."

    /// `ownPin=1`: the first fixture pin on each screen is the person's own.
    private let ownPin: Bool
    /// `ownPin=2`: that pin has no team reply.
    private let ownPinOpen: Bool
    /// The person's archive: their archived pins are left out of the list.
    private let archive: StubArchive?
    /// `answers=1`: the answers-and-trust fixtures (`answersFixtures`).
    private let answers: Bool
    /// `fixedIn=`: the Fixed fixture's version (`none`: none); nil: the one after the running app's.
    private let fixedInScript: String?
    /// `longComment=1`: the first fixture's comment is longer than the list's preview.
    private let longComment: Bool
    /// `anchoredPins=1`: the fixtures are anchored to what the app shows at their spot.
    private let anchored: Bool
    /// The anchors read for each new screen's fixtures (`anchoredPins=1`), with the lock held.
    private var pendingAnchors: [String: [PinAnchor?]] = [:]
    /// The fixture pins' spots (0 to 1 of the screen).
    static let fixtureSpots: [(Double, Double)] = [(0.26, 0.22), (0.72, 0.34), (0.42, 0.56), (0.78, 0.71), (0.50, 0.93)]
    /// The first fixture's comment with `longComment=1`: its first 140 code points end mid-word.
    static let longFixtureComment = "Hidden answers should stay hidden until I tap them. So when choosing to reveal it "
        + "unlocks the whole set at once, which spoils the next thirteen questions before I get to them."

    init(now: @escaping () -> Date = Date.init,
         currentVersion: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0",
         names: Bool = false, ownPin: Bool = false, ownPinOpen: Bool = false, archive: StubArchive? = nil,
         answers: Bool = false, fixedIn: String? = nil, longComment: Bool = false, anchored: Bool = false) {
        self.longComment = longComment
        self.anchored = anchored
        self.answers = answers
        self.fixedInScript = fixedIn
        self.names = names
        self.ownPin = ownPin
        self.ownPinOpen = ownPinOpen
        self.archive = archive
        self.now = now
        self.currentVersion = currentVersion.isEmpty ? "1.0" : String(currentVersion.prefix(64))
    }

    // MARK: Answers

    func answer(_ request: APIRequest) -> HTTPResponse {
        let parts = request.path.split(separator: "/").map(String.init)
        switch (request.method, parts.count) {
        case (.get, 3) where request.path == "/v1/sdk/pins":
            return list(request.query)
        case (.get, 5) where parts[4] == "thread":
            // The thread's answer marks the team's unseen replies New, then they are seen, as the
            // server does (this answer still says New).
            return lock.pintivLocked { () -> [String: Any]? in
                guard let pin = pinLocked(parts[3]), visibleLocked(pin) else { return nil }
                if pin.newReply || !pin.unseenReplyIds.isEmpty {
                    _ = updateLocked(pin.id) { Self.markSeen(&$0); $0.unseenReplyIds = [] }
                }
                return threadJSON(pin)
            }.map { Self.ok($0) } ?? Self.notFound
        case (.post, 5) where parts[4] == "replies":
            return reply(id: parts[3], request: request)
        case (.put, 5) where parts[4] == "upvote", (.delete, 5) where parts[4] == "upvote":
            return upvote(id: parts[3], on: request.method == .put)
        case (.put, 6) where parts[4] == "reactions", (.delete, 6) where parts[4] == "reactions":
            // An old key or any one emoji, as the server.
            guard let key = PinReactionKey(rawValue: parts[5]) else { return Self.badRequest }
            return react(id: parts[3], key: key, on: request.method == .put)
        case (.put, 5) where moderation && parts[4] == "report", (.delete, 5) where moderation && parts[4] == "report":
            return report(id: parts[3], on: request.method == .put)
        case (.delete, 4):
            return deleteOwn(id: parts[3])
        case (.patch, 4):
            return editOwn(id: parts[3], request: request)
        case (.delete, 6) where parts[4] == "replies":
            return deleteOwnReply(id: parts[3], replyId: parts[5])
        case (.put, 8) where parts[4] == "replies" && parts[6] == "reactions",
             (.delete, 8) where parts[4] == "replies" && parts[6] == "reactions":
            // Emoji only, as the server: the old keys are refused.
            guard let key = PinReactionKey(emoji: parts[7]) else { return Self.badRequest }
            return reactReply(id: parts[3], replyId: parts[5], key: key, on: request.method == .put)
        default:
            return Self.notFound
        }
    }

    /// A `since` date-time, with or without milliseconds.
    private static func sinceDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private func list(_ query: [APIRequest.QueryItem]) -> HTTPResponse {
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        func values(_ name: String) -> Set<String> {
            Set((value(name) ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty })
        }
        guard let screen = value("screen"), !screen.isEmpty else { return Self.badRequest }
        // `anchoredPins=1`: read from the app's window before the lock is taken (on the main thread).
        let anchors = anchored && lock.pintivLocked({ screens[screen] == nil })
            ? Self.fixtureSpots.map { Self.liveAnchor(x: $0.0, y: $0.1) } : nil
        if let anchors { lock.pintivLocked { pendingAnchors[screen] = anchors } }
        let mineOnly = value("scope") == "mine"
        let versions = values("versions"), statuses = values("status"), types = values("type")
        let current = now()
        // As the server: a date-time (what this SDK sends), or the words `all`, `7d` and `30d`
        // (what SDK 0.7.0 and earlier send); anything else is refused.
        var since: Date?
        if let raw = value("since"), raw != "all" {
            let days = ["7d": 7.0, "30d": 30.0][raw]
            guard let start = days.map({ current.addingTimeInterval(-$0 * 86_400) }) ?? Self.sinceDate(raw) else {
                return Self.badRequest
            }
            since = start
        }
        let (all, shown): ([Pin], [Pin]) = lock.pintivLocked {
            let pins = pinsLocked(screen: screen)
            let shown = pins.filter { pin in
                !(pin.mine && archive?.isArchived(pin.id) == true) && visibleLocked(pin)
                    && (!mineOnly || pin.mine)
                    && (versions.isEmpty || versions.contains(pin.version))
                    && (statuses.isEmpty || pin.statusId.map(statuses.contains) == true)
                    && (types.isEmpty || pin.type.map { types.contains($0.rawValue) } == true)
                    && (since.map { pin.createdAt >= $0 } ?? true)
            }
            return (pins, shown)
        }
        var seen = Set<String>()
        let seenVersions = all.sorted { $0.createdAt > $1.createdAt }.map(\.version).filter { seen.insert($0).inserted }
        return Self.ok(["pins": shown.map(pinJSON), "versions": seenVersions])
    }

    private func reply(id: String, request: APIRequest) -> HTTPResponse {
        guard let body = request.body else { return Self.badRequest }
        var text: String?
        var images: [PinImage] = []
        if let boundary = Self.boundary(request) {
            // `multipart/form-data`: one `text` part and up to 3 `image` parts.
            let parts = Multipart.parse(body, boundary: boundary)
            text = parts.first { $0.name == "text" }.map { String(decoding: $0.data, as: UTF8.self) }
            let imageParts = parts.filter { $0.name == "image" }
            guard imageParts.count <= APIRequests.maxImages else { return Self.tooManyImages }
            for part in imageParts {
                guard part.data.count <= APIRequests.maxImageBytes else { return Self.imageTooLarge }
                guard ImageSignature.contentType(of: part.data) != nil else { return Self.unsupported }
                images.append(Self.image(for: part.data))
            }
        } else {
            text = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["text"] as? String
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.unicodeScalars.count <= PinThread.maxReplyLength else { return Self.badRequest }
        // A retry under the same `Idempotency-Key`: the reply made then, once, as the server answers.
        let key = request.headers["Idempotency-Key"]
        if let key, let made = lock.pintivLocked({ repliesByKey[key] }) {
            return HTTPResponse(status: 201, headers: ["Content-Type": "application/json", "Idempotent-Replayed": "true"],
                                body: (try? JSONSerialization.data(withJSONObject: replyJSON(made))) ?? Data())
        }
        let reply = PinReply(id: UUID().uuidString.lowercased(), author: .you, text: text, createdAt: now(), images: images)
        let found: Bool = lock.pintivLocked {
            if let key, repliesByKey.count < 200 { repliesByKey[key] = reply }
            return updateLocked(id) { pin in
                pin.replies.append(reply)
                if pin.replies.count > PinThread.maxReplies { pin.replies.removeFirst(pin.replies.count - PinThread.maxReplies) }
            }
        }
        return found ? Self.ok(replyJSON(reply), status: 201) : Self.notFound
    }

    private func upvote(id: String, on: Bool) -> HTTPResponse {
        let state: UpvoteState? = lock.pintivLocked {
            var state: UpvoteState?
            _ = updateLocked(id) { pin in
                if pin.upvoted != on {
                    pin.upvoted = on
                    pin.upvotes = max(0, pin.upvotes + (on ? 1 : -1))
                }
                state = UpvoteState(upvotes: pin.upvotes, upvoted: pin.upvoted)
            }
            return state
        }
        guard let state else { return Self.notFound }
        return Self.ok(["upvotes": state.upvotes, "upvoted": state.upvoted])
    }

    /// A reaction on or off (idempotent); `thumbs_up` is an ordinary reaction, never the upvote.
    private func react(id: String, key: PinReactionKey, on: Bool) -> HTTPResponse {
        let pin: Pin? = lock.pintivLocked {
            var changed: Pin?
            _ = updateLocked(id) { pin in
                if pin.reacted.contains(key) != on {
                    if on { pin.reacted.insert(key) } else { pin.reacted.remove(key) }
                    pin.reactionCounts[key] = max(0, (pin.reactionCounts[key] ?? 0) + (on ? 1 : -1))
                }
                changed = pin
            }
            return changed
        }
        guard let pin else { return Self.notFound }
        return Self.ok(["reactions": reactionsJSON(pin), "upvotes": pin.upvotes, "upvoted": pin.upvoted])
    }

    /// A reaction on a reply on or off (idempotent); `404` for a reply not in the pin's thread.
    private func reactReply(id: String, replyId: String, key: PinReactionKey, on: Bool) -> HTTPResponse {
        let reply: PinReply? = lock.pintivLocked {
            var changed: PinReply?
            _ = updateLocked(id) { pin in
                guard let index = pin.replies.firstIndex(where: { $0.id == replyId }) else { return }
                var reactions = pin.replies[index].reactions
                if reactions.isEmpty { reactions = PinReactionKey.allCases.map { PinReaction(key: $0) } }
                // Any other emoji, as the server takes it.
                if on, !reactions.contains(where: { $0.key == key }) { reactions.append(PinReaction(key: key)) }
                if let at = reactions.firstIndex(where: { $0.key == key }), reactions[at].reacted != on {
                    reactions[at].reacted = on
                    reactions[at].count = max(0, reactions[at].count + (on ? 1 : -1))
                }
                pin.replies[index].reactions = reactions
                changed = pin.replies[index]
            }
            return changed
        }
        guard let reply else { return Self.notFound }
        return Self.ok(["reactions": Self.replyReactionsJSON(reply)])
    }

    // MARK: The person's own feedback

    /// The preview of one of the person's own pins (for the archive), nil for anyone else's.
    func ownPreview(_ id: String) -> String? {
        lock.pintivLocked { pinLocked(id) }.flatMap { $0.mine ? DeviceInfo.prefix($0.comment, scalars: PinSummary.maxPreviewLength) : nil }
    }

    /// `DELETE /v1/sdk/feedback/{id}`: the person's own pin goes; anyone else's is `404`.
    private func deleteOwn(id: String) -> HTTPResponse {
        let deleted: Bool = lock.pintivLocked {
            for (screen, pins) in screens {
                guard let pin = pins.first(where: { $0.id == id }) else { continue }
                guard pin.mine else { return false }
                screens[screen] = pins.filter { $0.id != id }
                mineOrder.removeAll { $0 == id }
                return true
            }
            return false
        }
        return deleted ? HTTPResponse(status: 204, headers: [:], body: Data()) : Self.notFound
    }

    /// `DELETE /v1/sdk/feedback/{id}/replies/{replyId}`: the person's own reply goes, unless a
    /// team reply follows it (`409 edit_closed`).
    private func deleteOwnReply(id: String, replyId: String) -> HTTPResponse {
        var deleted = false
        var closed = false
        lock.pintivLocked {
            _ = updateLocked(id) { pin in
                guard let index = pin.replies.firstIndex(where: { $0.id == replyId && $0.author == .you }) else { return }
                guard !pin.replies[(index + 1)...].contains(where: { $0.author == .team }) else {
                    closed = true
                    return
                }
                pin.replies.remove(at: index)
                deleted = true
            }
        }
        if closed { return Self.editClosed }
        return deleted ? HTTPResponse(status: 204, headers: [:], body: Data()) : Self.notFound
    }

    /// `PATCH /v1/sdk/feedback/{id}`: the person's own comment takes the text while no team reply
    /// is on it (`409 edit_closed` after one); anyone else's is `404`.
    private func editOwn(id: String, request: APIRequest) -> HTTPResponse {
        guard let body = request.body,
              let text = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.unicodeScalars.count <= PinThread.maxCommentLength else { return Self.badRequest }
        let editedAt = now()
        var answer = Self.notFound
        lock.pintivLocked {
            _ = updateLocked(id) { pin in
                guard pin.mine else { return }
                guard !pin.replies.contains(where: { $0.author == .team }) else {
                    answer = Self.editClosed
                    return
                }
                pin.comment = text
                answer = Self.ok(["id": pin.id, "comment": text, "editedAt": Self.dates.string(from: editedAt)])
            }
        }
        return answer
    }

    // MARK: Submissions with a pin

    /// Keeps a submission sent with a pin as one of `mine` on its screen (once per idempotency key).
    /// Its `image` parts (up to 3, any other part ignored) come back on its thread; `type` may be
    /// missing or null.
    @discardableResult
    func remember(_ request: APIRequest) -> String? {
        guard let boundary = Self.boundary(request), let body = request.body else { return nil }
        let parts = Multipart.parse(body, boundary: boundary)
        let images = parts.filter { $0.name == "image" && ImageSignature.contentType(of: $0.data) != nil }
            .prefix(APIRequests.maxImages).map { Self.image(for: $0.data) }
        guard let metaPart = parts.first(where: { $0.name == "meta" }),
              let meta = (try? JSONSerialization.jsonObject(with: metaPart.data)) as? [String: Any],
              let annotation = meta["annotation"] as? [String: Any],
              let x = (annotation["x"] as? NSNumber)?.doubleValue, let y = (annotation["y"] as? NSNumber)?.doubleValue,
              let screen = meta["screenId"] as? String, !screen.isEmpty else { return nil }
        let key = request.headers["Idempotency-Key"] ?? UUID().uuidString
        let comment = DeviceInfo.prefix(meta["comment"] as? String ?? "", scalars: 5000)
        let version = (meta["appVersion"] as? String).map { String($0.prefix(64)) } ?? currentVersion
        return lock.pintivLocked { () -> String? in
            guard !rememberedKeys.contains(key) else { return rememberedIds[key] }
            rememberedKeys.insert(key)
            var pins = pinsLocked(screen: screen)
            let pin = Pin(id: UUID().uuidString.lowercased(), screen: screen, number: (pins.map(\.number).max() ?? 0) + 1,
                          x: min(1, max(0, x)), y: min(1, max(0, y)), statusId: "open",
                          type: (meta["type"] as? String).flatMap(FeedbackType.init(rawValue:)), version: version,
                          createdAt: now(), mine: true, upvotes: 0, upvoted: false, comment: comment, author: .you,
                          anchor: PinAnchor.parse(meta["anchor"]), replies: [], images: Array(images))
            pins.append(pin)
            screens[screen] = pins
            mineOrder.append(pin.id)
            rememberedIds[key] = pin.id
            if mineOrder.count > Self.maxMine {
                let dropped = mineOrder.removeFirst()
                for (name, list) in screens { screens[name] = list.filter { $0.id != dropped } }
                rememberedIds = rememberedIds.filter { $0.value != dropped }
            }
            return pin.id
        }
    }

    // MARK: Store (call with the lock held)

    private func pinsLocked(screen: String) -> [Pin] {
        if let pins = screens[screen] { return pins }
        let pins = answers ? answersFixtures(screen: screen, fixtures(screen: screen)) : fixtures(screen: screen)
        screens[screen] = pins
        screenOrder.append(screen)
        if screenOrder.count > Self.maxScreens {
            let dropped = screenOrder.removeFirst()
            screens[dropped] = nil
        }
        return pins
    }

    // MARK: Reports and hidden people (`moderation=1`)

    /// `moderation=1`: the report and hide routes are answered; without it they `404`, as a
    /// server older than them does.
    var moderation = false
    /// The pins the caller reported (gone for them until Undo).
    private var reported: Set<String> = []
    /// The people the caller hid, the most recent first: the entry's ID, who (a named person by
    /// their name, anyone else by their pin), their byline and when.
    private var hidden: [(id: String, person: String, name: String, initial: String, at: Date)] = []

    /// Who wrote `pin`, for hiding: a named person is one person on every pin; an unnamed one is
    /// their pin's own.
    private static func person(_ pin: Pin) -> String { pin.identifiedName.map { "name:\($0)" } ?? "pin:\(pin.id)" }

    /// Whether the caller sees `pin`: not reported, its author not hidden.
    private func visibleLocked(_ pin: Pin) -> Bool {
        guard moderation, !pin.mine else { return true }
        return !reported.contains(pin.id) && !hidden.contains { $0.person == Self.person(pin) }
    }

    private func report(id: String, on: Bool) -> HTTPResponse {
        lock.pintivLocked { () -> HTTPResponse in
            guard let pin = pinLocked(id) else { return Self.notFound }
            guard !pin.mine else { return Self.ownFeedback }
            if on { reported.insert(id) } else { reported.remove(id) }
            return Self.ok(on ? ["reported": true, "reason": "abusive"] : ["reported": false])
        }
    }

    /// `GET`, `POST` and `DELETE /v1/sdk/hidden-people…` (with `moderation=1`).
    func hiddenPeople(_ request: APIRequest) -> HTTPResponse {
        guard moderation else { return Self.notFound }
        let formatter = ISO8601DateFormatter()
        func entry(_ item: (id: String, person: String, name: String, initial: String, at: Date)) -> [String: Any] {
            ["id": item.id, "byline": ["kind": item.person.hasPrefix("name:") ? "identified" : "tester",
                                       "name": item.name, "initial": item.initial],
             "hiddenAt": formatter.string(from: item.at)]
        }
        return lock.pintivLocked { () -> HTTPResponse in
            switch request.method {
            case .get:
                return Self.ok(["people": hidden.map(entry)])
            case .post:
                let object = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                guard let id = object?["feedbackId"] as? String, let pin = pinLocked(id) else { return Self.notFound }
                guard !pin.mine else { return Self.ownFeedback }
                let person = Self.person(pin)
                if let existing = hidden.first(where: { $0.person == person }) { return Self.ok(entry(existing)) }
                let name = pin.identifiedName ?? "App user"
                let item = (id: UUID().uuidString.lowercased(), person: person, name: name,
                            initial: String(name.prefix(1)), at: now())
                hidden.insert(item, at: 0)
                var answer = Self.ok(entry(item))
                answer.status = 201
                return answer
            case .delete:
                let id = request.path.split(separator: "/").last.map(String.init) ?? ""
                guard let index = hidden.firstIndex(where: { $0.id == id }) else { return Self.notFound }
                hidden.remove(at: index)
                return HTTPResponse(status: 204, headers: [:], body: Data())
            default:
                return Self.notFound
            }
        }
    }

    static let ownFeedback = HTTPResponse(status: 403, headers: ["Content-Type": "application/json"],
                                          body: Data(#"{"error":{"code":"own_feedback","message":"stub"}}"#.utf8))

    private func pinLocked(_ id: String) -> Pin? {
        for pins in screens.values { if let pin = pins.first(where: { $0.id == id }) { return pin } }
        return nil
    }

    private func updateLocked(_ id: String, _ change: (inout Pin) -> Void) -> Bool {
        for (screen, pins) in screens {
            guard let index = pins.firstIndex(where: { $0.id == id }) else { continue }
            var list = pins
            change(&list[index])
            screens[screen] = list
            return true
        }
        return false
    }

    // MARK: Fixtures

    /// Up to three versions older than `version` (`2.4.1` → `2.4.0`, `2.3.9`, `2.3.8`).
    static func olderVersions(than version: String) -> [String] {
        var parts = version.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count == version.split(separator: ".").count else { return ["0.9", "0.8", "0.7"] }
        var older: [String] = []
        while older.count < 3, let index = parts.lastIndex(where: { $0 > 0 }) {
            parts[index] -= 1
            for later in parts.indices where later > index { parts[later] = 9 }
            older.append(parts.map(String.init).joined(separator: "."))
        }
        return older.isEmpty ? ["0.9", "0.8", "0.7"] : older
    }

    /// A stable UUID for a screen's fixture pin or reply.
    static func fixtureId(screen: String, index: Int) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in screen.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return String(format: "%08x-0000-4000-8000-%012lx", hash, index)
    }

    private func fixtures(screen: String) -> [Pin] {
        let older = Self.olderVersions(than: currentVersion)
        // `anchoredPins=1` (the scroll's evidence): every fixture on the running version, so all five show.
        let versions = anchored ? Array(repeating: currentVersion, count: 5)
            : [currentVersion, currentVersion] + older + Array(repeating: older.last ?? currentVersion, count: 3)
        let day: TimeInterval = 86_400
        let current = now()
        let samples: [(Double, Double, String, FeedbackType, Double, Int, String)] = [
            (0.26, 0.22, "open", .problem, 1, 3, "The heading on this screen is cut off when the text is large."),
            (0.72, 0.34, "planned", .idea, 3, 7, "It would help to have a way to sort this list."),
            (0.42, 0.56, "fixed", .problem, 12, 1, "This button didn't respond on the first tap."),
            (0.78, 0.71, "open", .idea, 45, 0, "A short hint here would make the next step clearer."),
            (0.50, 0.93, "planned", .problem, 100, 2, "The spacing at the bottom of the screen looks uneven."),
        ]
        return withAnswers(samples.enumerated().map { index, sample in
            let (x, y, status, type, age, upvotes, fixtureComment) = sample
            let comment = longComment && index == 0 ? Self.longFixtureComment : fixtureComment
            var replies: [PinReply] = []
            if index % 2 == 0 {
                replies.append(PinReply(id: Self.fixtureId(screen: screen, index: 100 + index), author: .tester,
                                        text: "I see this too.", createdAt: current.addingTimeInterval(-age * day + 3600)))
            }
            if index < 3 {
                replies.append(PinReply(id: Self.fixtureId(screen: screen, index: 200 + index), author: .team,
                                        text: "Thanks, we're looking into it.",
                                        createdAt: current.addingTimeInterval(-age * day + 7200)))
            }
            let own = ownPin && index == 0
            if own && ownPinOpen {
                // The person's own, with nothing from the team yet: one reply of theirs.
                replies = [
                    PinReply(id: Self.fixtureId(screen: screen, index: 300), author: .you,
                             text: "It happens every time on the second try.", createdAt: current.addingTimeInterval(-1800)),
                ]
            } else if own {
                // The person's own: the team's reply, then one of theirs.
                replies = [
                    PinReply(id: Self.fixtureId(screen: screen, index: 200), author: .team,
                             text: "Thanks! We're looking into it.", createdAt: current.addingTimeInterval(-3600)),
                    PinReply(id: Self.fixtureId(screen: screen, index: 300), author: .you,
                             text: "It happens every time on the second try.", createdAt: current.addingTimeInterval(-1800)),
                ]
            }
            return Pin(id: Self.fixtureId(screen: screen, index: index + 1), screen: screen, number: index + 1, x: x, y: y,
                       statusId: status, type: type, version: versions[index], createdAt: current.addingTimeInterval(-age * day),
                       mine: own, upvotes: upvotes, upvoted: false, comment: comment, author: own ? .you : .tester,
                       identifiedName: names ? Self.identifiedName : nil, anchor: anchored ? pendingAnchors[screen].flatMap { $0.indices.contains(index) ? $0[index] : nil } : nil,
                       replies: replies, reactionCounts: [.eyes: index % 3, .heart: (index + 1) % 4, .tada: index == 1 ? 2 : 0])
        })
    }

    /// The anchor a pin dropped at `x`, `y` (0 to 1) of the app's window would get now (`anchoredPins=1`).
    /// Read on the main thread (the stub answers off it).
    private static func liveAnchor(x: Double, y: Double) -> PinAnchor? {
        let work = { () -> PinAnchor? in
            MainActor.assumeIsolated {
                let windows = PintivCapture.preferredScene()?.windows ?? []
                guard let window = windows.first(where: {
                    !($0 is PintivOverlayWindow) && !$0.isHidden && $0.windowLevel == .normal && !$0.pintivExcludedFromCapture
                }) else { return nil }
                return PinAnchorCapture.capture(atNormalized: CGPoint(x: x, y: y), in: window)
            }
        }
        return Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }

    // MARK: JSON

    private static let dates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private func pinJSON(_ pin: Pin) -> [String: Any] {
        var object: [String: Any] = [
            "id": pin.id, "number": pin.number, "x": pin.x, "y": pin.y,
            "statusId": pin.statusId ?? NSNull(), "type": pin.type?.rawValue ?? NSNull(), "version": pin.version,
            "upvotes": pin.upvotes, "replies": pin.replies.count, "mine": pin.mine, "upvoted": pin.upvoted,
            // As the server: the comment's first 140 code points, cut wherever that falls.
            "preview": DeviceInfo.prefix(pin.comment, scalars: PinSummary.serverPreviewLength),
            "reactions": reactionsJSON(pin), "editedAt": NSNull(), "byline": Self.bylineJSON(pin),
            "createdAt": Self.dates.string(from: pin.createdAt),
        ]
        if let anchor = pin.anchor { object["anchor"] = anchor.jsonObject() }
        object.merge(Self.answersJSON(pin)) { _, new in new }
        Self.addAnswers(pin, summary: &object)
        if pin.mine, !pin.unseenReplyIds.isEmpty { object["newReply"] = true }
        return object
    }

    /// The comment's `byline`, as the server shows it to the caller.
    static func bylineJSON(_ pin: Pin) -> [String: Any] {
        if let name = pin.identifiedName, pin.author == .tester {
            return ["kind": "identified", "name": name, "initial": String(name.prefix(1)).uppercased()]
        }
        return bylineJSON(pin.author, reply: false)
    }

    /// The `byline` of a role: "You", "App user" (a reply's: "Another app user") or "The team".
    static func bylineJSON(_ author: PinAuthor, reply: Bool) -> [String: Any] {
        switch author {
        case .you: return ["kind": "you", "name": "You", "initial": "Y"]
        case .team: return ["kind": "team", "name": "The team", "initial": "T"]
        case .tester: return ["kind": "tester", "name": reply ? "Another app user" : "App user", "initial": "A"]
        }
    }

    private func threadJSON(_ pin: Pin) -> [String: Any] {
        var object: [String: Any] = [
            "id": pin.id, "author": pin.author.rawValue, "comment": pin.comment,
            "statusId": pin.statusId ?? NSNull(), "type": pin.type?.rawValue ?? NSNull(), "version": pin.version,
            "createdAt": Self.dates.string(from: pin.createdAt), "upvotes": pin.upvotes, "upvoted": pin.upvoted,
            "reactions": reactionsJSON(pin), "editedAt": NSNull(),
            "replies": pin.replies.map(replyJSON), "byline": Self.bylineJSON(pin),
        ]
        Self.addAnswers(pin, thread: &object)
        // Images reach their author only.
        if pin.author == .you { object["images"] = pin.images.map(Self.imageJSON) }
        object.merge(Self.answersJSON(pin)) { _, new in new }
        object["replies"] = pin.replies.map { reply -> [String: Any] in
            var json = replyJSON(reply)
            if pin.mine, pin.unseenReplyIds.contains(reply.id) { json["isNew"] = true }
            return json
        }
        return object
    }

    // MARK: Answers and trust

    /// `fixed` and `fixedIn` (the latter only while fixed), as the server sends them.
    private static func answersJSON(_ pin: Pin) -> [String: Any] {
        ["fixed": pin.fixed, "fixedIn": pin.fixed ? (pin.fixedIn ?? NSNull()) as Any : NSNull()]
    }

    /// The fixtures' answers: the third pin (Fixed) is fixed in the version after the running
    /// one (`fixedIn` in the script: that version, or `none` for none), the second carries two 🔥
    /// (any emoji), and the person's own pin (`ownPin=1`) has the team's reply unseen (New once).
    private func withAnswers(_ pins: [Pin]) -> [Pin] {
        pins.enumerated().map { index, pin in
            var pin = pin
            if index == 2 {
                pin.fixed = true
                pin.fixedIn = fixedInScript.map { $0 == "none" ? nil : $0 } ?? Self.nextVersion(after: currentVersion)
            }
            if index == 1 { pin.reactionCounts[QuickReactions.fire] = 2 }
            if pin.mine { pin.unseenReplyIds = Set(pin.replies.filter { $0.author == .team }.map(\.id)) }
            return pin
        }
    }

    /// The version after `version` (`6.0.3` → `6.0.4`; one without numbers → `99.0`).
    static func nextVersion(after version: String) -> String {
        var parts = version.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count == version.split(separator: ".").count else { return "99.0" }
        parts[parts.count - 1] += 1
        return parts.map(String.init).joined(separator: ".")
    }

    private func replyJSON(_ reply: PinReply) -> [String: Any] {
        var object: [String: Any] = ["id": reply.id, "author": reply.author.rawValue, "text": reply.text,
                                     "createdAt": Self.dates.string(from: reply.createdAt ?? now()), "editedAt": NSNull(),
                                     "byline": Self.bylineJSON(reply.author, reply: true),
                                     "reactions": Self.replyReactionsJSON(reply)]
        if reply.isNew { object["isNew"] = true }
        if reply.author == .you { object["images"] = reply.images.map(Self.imageJSON) }
        return object
    }

    /// The five reactions, in the spec's order (`thumbs_up` an ordinary one), then any other emoji
    /// given, by emoji (sorted, so the answer is stable).
    private func reactionsJSON(_ pin: Pin) -> [[String: Any]] {
        let five: [[String: Any]] = PinReactionKey.allCases.map { key in
            let count = pin.reactionCounts[key] ?? 0
            let reacted = pin.reacted.contains(key)
            return ["reaction": key.rawValue, "emoji": key.emoji, "count": count, "reacted": reacted]
        }
        let others = pin.reactionCounts.filter { !$0.key.isLegacy && $0.value > 0 }.keys.sorted { $0.emoji < $1.emoji }
        return five + others.map { key in
            ["emoji": key.emoji, "count": pin.reactionCounts[key] ?? 0, "reacted": pin.reacted.contains(key)]
        }
    }

    /// A reply's reactions as the server sends them: only those given, by emoji.
    private static func replyReactionsJSON(_ reply: PinReply) -> [[String: Any]] {
        reply.reactions.filter { $0.count > 0 }.map { reaction in
            ["emoji": reaction.emoji, "count": reaction.count, "reacted": reaction.reacted]
        }
    }

    private static func imageJSON(_ image: PinImage) -> [String: Any] {
        ["id": image.id, "url": image.url.absoluteString, "width": image.width, "height": image.height]
    }

    /// A stub link for an uploaded image, with its size read from its header (nothing decoded):
    /// at most 2,048 pixels on its long side, as the server would store it.
    static func image(for data: Data) -> PinImage {
        let id = UUID().uuidString.lowercased()
        var width = 1536, height = 2048
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           pixelWidth > 0, pixelHeight > 0 {
            let scale = min(1, 2048 / Double(max(pixelWidth, pixelHeight)))
            width = max(1, min(2048, Int((Double(pixelWidth) * scale).rounded())))
            height = max(1, min(2048, Int((Double(pixelHeight) * scale).rounded())))
        }
        let url = URL(string: "http://\(imageHost)/v1/sdk/me/images/\(id)?token=stub") ?? URL(fileURLWithPath: "/")
        return PinImage(id: id, url: url, width: width, height: height)
    }

    /// A multipart request's boundary (nil for any other body).
    static func boundary(_ request: APIRequest) -> String? {
        guard let contentType = request.headers["Content-Type"], contentType.hasPrefix("multipart/form-data"),
              let range = contentType.range(of: "boundary=") else { return nil }
        return String(contentType[range.upperBound...])
    }

    private static let json = ["Content-Type": "application/json"]

    private static func ok(_ object: [String: Any], status: Int = 200) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: json, body: body)
    }

    private static let notFound = HTTPResponse(status: 404, headers: json,
                                               body: Data(#"{"error":{"code":"not_found","message":"stub"}}"#.utf8))
    /// The pins routes' answer when the server doesn't serve pins to this build (`pinsOff=1`).
    static let featureOff = HTTPResponse(status: 403, headers: json,
                                         body: Data(#"{"error":{"code":"feature_off","message":"stub"}}"#.utf8))
    private static let tooManyImages = HTTPResponse(status: 400, headers: json,
                                                    body: Data(#"{"error":{"code":"too_many_images","message":"stub"}}"#.utf8))
    private static let imageTooLarge = HTTPResponse(status: 413, headers: json,
                                                    body: Data(#"{"error":{"code":"image_too_large","message":"stub"}}"#.utf8))
    private static let unsupported = HTTPResponse(status: 415, headers: json,
                                                  body: Data(#"{"error":{"code":"unsupported_media_type","message":"stub"}}"#.utf8))
    /// `409 edit_closed`: the team has acted on the feedback.
    private static let editClosed = HTTPResponse(status: 409, headers: json,
                                                 body: Data(#"{"error":{"code":"edit_closed","message":"stub"}}"#.utf8))
    private static let badRequest = HTTPResponse(status: 400, headers: json,
                                                 body: Data(#"{"error":{"code":"invalid_request","message":"stub"}}"#.utf8))
}

// MARK: Answers and trust (`answers=1`)

extension StubPins {
    /// The version the fixed fixture shipped in.
    static let answersFixedIn = "6.0.4"
    /// Where the busy spot's four pins sit (they overlap at any phone size), and how far apart.
    static let answersBusySpot = (x: 0.22, y: 0.70, step: 0.012)

    /// `answers=1`: the first fixture is the person's own with a new team reply (the dot; its
    /// thread's team reply `isNew`), the third (Fixed) is `fixed` in 6.0.4, and four more pins
    /// (6 to 9) sit at one spot so they group in a bubble.
    func answersFixtures(screen: String, _ base: [Pin]) -> [Pin] {
        var pins = base
        let current = now()
        if pins.indices.contains(0) {
            pins[0].mine = true
            pins[0].author = .you
            pins[0].newReply = true
            pins[0].replies = [
                PinReply(id: Self.fixtureId(screen: screen, index: 200), author: .team, text: "Thanks! We're looking into it.",
                         createdAt: current.addingTimeInterval(-3600), isNew: true),
            ]
        }
        if pins.indices.contains(2) {
            pins[2].fixed = true
            pins[2].fixedIn = Self.answersFixedIn
        }
        let spot = Self.answersBusySpot
        let offsets: [(Double, Double)] = [(-1, -0.5), (1, -0.5), (-0.5, 0.5), (0.5, 0.5)]
        let comments = ["The total jumps when I change the amount.", "This field cleared itself after a tap.",
                        "I couldn't tell which option is picked.", "The label here is hard to read."]
        for (index, offset) in offsets.enumerated() {
            let number = base.count + index + 1
            pins.append(Pin(id: Self.fixtureId(screen: screen, index: 400 + index), screen: screen, number: number,
                            x: spot.x + offset.0 * spot.step, y: spot.y + offset.1 * spot.step, statusId: "open",
                            type: .problem, version: currentVersion,
                            createdAt: current.addingTimeInterval(-Double(index + 1) * 3600), mine: false,
                            upvotes: index, upvoted: false, comment: comments[index], author: .tester,
                            identifiedName: names ? Self.identifiedName : nil, anchor: nil, replies: []))
        }
        return pins
    }

    /// The thread's fetch marks a new reply seen.
    static func markSeen(_ pin: inout Pin) {
        pin.newReply = false
        for index in pin.replies.indices { pin.replies[index].isNew = false }
    }

    /// The list's `newReply`, `fixed` and `fixedIn`, when set.
    static func addAnswers(_ pin: Pin, summary object: inout [String: Any]) {
        if pin.mine, pin.newReply { object["newReply"] = true }
        addFixed(pin, &object)
    }

    /// The thread's `fixed` and `fixedIn`, when set.
    static func addAnswers(_ pin: Pin, thread object: inout [String: Any]) {
        addFixed(pin, &object)
    }

    private static func addFixed(_ pin: Pin, _ object: inout [String: Any]) {
        guard pin.fixed else { return }
        object["fixed"] = true
        if let fixedIn = pin.fixedIn { object["fixedIn"] = fixedIn }
    }
}

/// `reviewPins=1`: App Review's review pins, in memory, as the server answers them (one pin of
/// the team's on every screen; the caller's replies kept for this launch).
final class StubReviewPins: @unchecked Sendable {
    static let pinId = "6f1d2c3b-4a5e-4f60-8a7b-9c0d1e2f3a4b"
    private let lock = NSLock()
    private var replies: [[String: Any]] = []
    /// Each message's reactions as `SdkReactions` (emoji, count, reacted), in the order first
    /// given: the pin's under its ID, a reply's under the reply's.
    private var reactions: [String: [[String: Any]]] = [:]

    private static let json = ["Content-Type": "application/json"]

    func isReply(_ path: String) -> Bool { path == "/v1/sdk/feedback/\(Self.pinId)/replies" }

    /// `.../feedback/{pin}/reactions/{reaction}` or `.../replies/{replyId}/reactions/{emoji}`.
    func isReaction(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 6, parts[3] == Self.pinId else { return false }
        return (parts.count == 6 && parts[4] == "reactions")
            || (parts.count == 8 && parts[4] == "replies" && parts[6] == "reactions")
    }

    /// A reaction on the pin or one of its replies on or off (idempotent): the message's
    /// reactions after it, as the server answers a review pin (the ordinary list; no votes).
    func react(_ request: APIRequest) -> HTTPResponse {
        guard Self.namesTesterBuild(request), request.method == .put || request.method == .delete else {
            return Self.error(404, "not_found")
        }
        let parts = request.path.split(separator: "/").map(String.init)
        let raw = parts[parts.count - 1].removingPercentEncoding ?? parts[parts.count - 1]
        // The pin's route takes a key or an emoji; a reply's, an emoji only.
        guard let key = (parts.count == 6 ? PinReactionKey(rawValue: raw) : nil) ?? PinReactionKey(emoji: raw) else {
            return Self.error(400, "reaction_invalid")
        }
        let target = parts.count == 6 ? Self.pinId : parts[5]
        let on = request.method == .put
        let list: [[String: Any]]? = lock.pintivLocked {
            guard target == Self.pinId || replies.contains(where: { $0["id"] as? String == target }) else { return nil }
            var list = reactions[target] ?? []
            let at = list.firstIndex { ($0["emoji"] as? String).flatMap(PinReactionKey.init(emoji:)) == key }
            let reacted = at.map { list[$0]["reacted"] as? Bool ?? false } ?? false
            if reacted != on {
                let count = max(0, (at.map { list[$0]["count"] as? Int ?? 0 } ?? 0) + (on ? 1 : -1))
                if let at {
                    if count == 0 { list.remove(at: at) } else { list[at] = ["emoji": key.emoji, "count": count, "reacted": on] }
                } else if count > 0 {
                    list.append(["emoji": key.emoji, "count": count, "reacted": on])
                }
            }
            reactions[target] = list
            return list
        }
        guard let list else { return Self.error(404, "not_found") }
        var answer: [String: Any] = ["reactions": list]
        if target == Self.pinId {
            answer["upvotes"] = 0
            answer["upvoted"] = false
        }
        let data = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
        return HTTPResponse(status: 200, headers: Self.json, body: data)
    }

    /// The request names a tester build in full, as the server needs.
    private static func namesTesterBuild(_ request: APIRequest) -> Bool {
        ["debug", "testflight", "internal"].contains(request.headers[BuildKind.headerName] ?? "")
            && request.headers[InstallReport.platformHeader] == "ios"
            && request.headers[AppBuild.versionHeader] != nil && request.headers[AppBuild.buildHeader] != nil
    }

    private static func error(_ status: Int, _ code: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: json, body: Data(#"{"error":{"code":"\#(code)","message":"stub"}}"#.utf8))
    }

    func pins(_ request: APIRequest) -> HTTPResponse {
        guard Self.namesTesterBuild(request) else { return Self.error(403, "not_a_tester_build") }
        guard request.query.contains(where: { $0.name == "screen" && BuildReviewKey.isValid($0.value) }) else {
            return Self.error(400, "invalid_request")
        }
        let (kept, pinReactions): ([[String: Any]], [[String: Any]]) = lock.pintivLocked {
            (replies.map { reply in
                var reply = reply
                reply["reactions"] = reactions[reply["id"] as? String ?? ""] ?? []
                return reply
            }, reactions[Self.pinId] ?? [])
        }
        let pin: [String: Any] = [
            "id": Self.pinId, "x": 0.58, "y": 0.27, "author": "team",
            "byline": ["name": "Alex K.", "initials": "AK"],
            "comment": "Does the total include your coupon now? Tell us here if it doesn\u{2019}t.",
            "createdAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-20)),
            "replyCount": kept.count, "replies": kept, "reactions": pinReactions,
        ]
        let body = (try? JSONSerialization.data(withJSONObject: ["pins": [pin]])) ?? Data()
        return HTTPResponse(status: 200, headers: Self.json, body: body)
    }

    func reply(_ request: APIRequest, teamAnswers: Bool = false) -> HTTPResponse {
        // As the server: the pin only for the build it is in (the same headers), else 404.
        guard Self.namesTesterBuild(request) else { return Self.error(404, "not_found") }
        guard request.headers["Content-Type"] == "application/json", let body = request.body,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let text = object["text"] as? String, !text.isEmpty else { return Self.error(400, "invalid_request") }
        let reply: [String: Any] = [
            "id": UUID().uuidString.lowercased(), "author": "you",
            "byline": ["kind": "you", "name": "You", "initial": "Y"], "text": text,
            "createdAt": ISO8601DateFormatter().string(from: Date()), "editedAt": NSNull(), "images": [Any](),
        ]
        // The team's answer, as the server serves it: `author` `team`, its byline of kind `team`
        // and `teamByline` (the member's name and initials).
        let answer: [String: Any]? = teamAnswers ? [
            "id": UUID().uuidString.lowercased(), "author": "team",
            "byline": ["kind": "team", "name": "Alex K.", "initial": "A"],
            "teamByline": ["name": "Alex K.", "initials": "AK"], "text": "Great, thanks for checking!",
            "createdAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(1)), "editedAt": NSNull(),
            "images": [Any](),
        ] : nil
        lock.pintivLocked {
            replies.append(reply)
            if let answer { replies.append(answer) }
            if replies.count > 20 { replies.removeFirst(replies.count - 20) }
        }
        let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        return HTTPResponse(status: 201, headers: Self.json, body: data)
    }
}

/// `keepSent=1`: the last accepted submission's screenshot (masked, as sent) and screen name, in
/// Caches (`pintiv-debug-sent/screenshot.jpg`, and `meta.json` with only `screenId`, the pin's
/// anchor `target` (identities, never text), the meta's `target` (`screen` for a whole-screen
/// comment) and the meta's field names), and what the last events batch went with
/// (`events.json`). Each also has the request's headers as `URLSession` would send them
/// (`StubSentHeaders`): the `User-Agent` a wrapper's requests name it in.
/// Debug stub only.
enum StubSentSubmissions {
    static var folder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("pintiv-debug-sent", isDirectory: true)
    }

    static func keep(_ request: APIRequest) {
        guard let folder, let type = request.headers["Content-Type"], let range = type.range(of: "boundary="),
              let body = request.body else { return }
        let parts = Multipart.parse(body, boundary: String(type[range.upperBound...]))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let meta = parts.first(where: { $0.name == "meta" })
            .flatMap { try? JSONSerialization.jsonObject(with: $0.data) as? [String: Any] }
        var kept: [String: Any] = [:]
        if let screen = meta?["screenId"] as? String { kept["screenId"] = screen }
        if let target = (meta?["anchor"] as? [String: Any])?["target"] as? String { kept["anchorTarget"] = target }
        // A comment on the whole screen: `target: screen`, no annotation.
        if let target = meta?["target"] as? String { kept["target"] = target }
        kept["metaKeys"] = (meta?.keys).map { Array($0).sorted() } ?? []
        kept.merge(StubSentHeaders.kept(request)) { _, new in new }
        if let data = try? JSONSerialization.data(withJSONObject: kept) {
            try? data.write(to: folder.appendingPathComponent("meta.json"), options: .atomic)
        }
        let image = folder.appendingPathComponent("screenshot.jpg")
        if let screenshot = parts.first(where: { $0.name == "screenshot" }) {
            try? screenshot.data.write(to: image, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: image)
        }
    }

    /// The last events batch's headers and how many events it had, in `events.json` (never the
    /// events themselves). Returns the count.
    @discardableResult
    static func keepEvents(_ request: APIRequest) -> Int {
        let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let count = min((body?["events"] as? [Any])?.count ?? 0, 50)
        guard let folder else { return count }
        var kept = StubSentHeaders.kept(request)
        kept["events"] = count
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: kept) {
            try? data.write(to: folder.appendingPathComponent("events.json"), options: .atomic)
        }
        return count
    }
}

/// The headers a request goes with, as `URLSession` would send them (`APIRequest.urlRequest`: the
/// wrapper's `User-Agent` is set there, not in `headers`), for `keepSent=1`: every name, and the values
/// of the ones that name the SDK only (never the key, the install ID or a token). Debug stub only.
enum StubSentHeaders {
    static let keptValues = ["User-Agent", "X-Pintiv-Platform", "X-Pintiv-Sdk-Version", "X-Pintiv-Native-Sdk-Version",
                             "X-Pintiv-Os"]

    /// `userAgent`, `headers` (the kept values) and `headerNames` (every name, sorted).
    static func kept(_ request: APIRequest, wrapper: PintivWrapper? = PintivWrapper.current) -> [String: Any] {
        let sent = request.urlRequest(base: request.base ?? .staging, wrapper: wrapper)?.allHTTPHeaderFields ?? [:]
        var values: [String: String] = [:]
        for name in keptValues {
            if let value = sent.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value {
                values[name] = value
            }
        }
        var kept: [String: Any] = ["headers": values, "headerNames": sent.keys.sorted()]
        if let agent = values["User-Agent"] { kept["userAgent"] = agent }
        return kept
    }
}

/// `buildReview=1`: the two capture routes, in memory, as the server answers them.
final class StubBuildReview: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Set<String> = []
    private var taps = 0

    /// Where each stored image goes (Caches, so the system may clear it; masked images only).
    static var folder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("pintiv-debug-build-review", isDirectory: true)
    }

    func answer(_ request: APIRequest) -> HTTPResponse {
        let json = ["Content-Type": "application/json"]
        if request.path.hasSuffix("/taps") {
            let object = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let count = (object?["taps"] as? [Any])?.count ?? 0
            lock.pintivLocked { taps += count }
            return HTTPResponse(status: 200, headers: json, body: Data(#"{"recorded":\#(count)}"#.utf8))
        }
        guard let type = request.headers["Content-Type"], let range = type.range(of: "boundary="), let body = request.body else {
            return HTTPResponse(status: 400, headers: json, body: Data(#"{"error":{"code":"invalid_request","message":"stub"}}"#.utf8))
        }
        let parts = Multipart.parse(body, boundary: String(type[range.upperBound...]))
        guard let meta = parts.first(where: { $0.name == "meta" }),
              let object = try? JSONSerialization.jsonObject(with: meta.data) as? [String: Any],
              let key = object["screenKey"] as? String else {
            return HTTPResponse(status: 400, headers: json, body: Data(#"{"error":{"code":"invalid_request","message":"stub"}}"#.utf8))
        }
        let image = parts.first(where: { $0.name == "image" })?.data
        let status: String = lock.pintivLocked {
            if stored.contains(key) { return "exists" }
            guard image != nil else { return "image_needed" }
            stored.insert(key)
            return "stored"
        }
        if status == "stored", let image, let folder = Self.folder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = String(key.map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(80))
            try? image.write(to: folder.appendingPathComponent(name + ".jpg"), options: [.atomic])
        }
        return HTTPResponse(status: status == "stored" ? 201 : 200, headers: json,
                            body: Data(#"{"status":"\#(status)"}"#.utf8))
    }
}
/// "Is this fixed for you?" in memory (debug stub only): one ask, served until it was shown or
/// answered in this run; its routes answer as the server does.
final class StubFixAsks: @unchecked Sendable {
    static let askId = "6f1c0d2e-0000-4000-8000-000000000365"
    /// My feedback's third fixture (its thumbnail drawn in memory with `myFeedbackExtras=1`).
    static let reportId = "mine_3"
    private let lock = NSLock()
    private var shown = false
    private var answer: String?
    /// `fixAskLegacy=1`: an older server's ask, without the report's details.
    let legacy: Bool
    static let dates = ISO8601DateFormatter()

    init(legacy: Bool = false) {
        self.legacy = legacy
    }

    /// The config's `fixAsk`, while one is due.
    func due() -> [String: Any]? {
        lock.pintivLocked {
            guard !shown, answer == nil else { return nil }
            let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
            var ask: [String: Any] = ["id": Self.askId, "reportId": Self.reportId,
                                      "comment": "The timer digits blur during saccades.",
                                      "shippedInVersion": version, "askNumber": 1,
                                      "rules": ["skipInPinMode": true, "minSessionSeconds": 5] as [String: Any]]
            // The report's details, as a newer server sends them (`fixAskLegacy=1` leaves them out).
            guard !legacy else { return ask }
            let now = Date()
            ask["reportedAt"] = Self.dates.string(from: now.addingTimeInterval(-6 * 86_400))
            ask["reportedVersion"] = "0.0.9"
            ask["screenName"] = NSNull()
            ask["thumbnail"] = ["url": "https://\(DebugThumbnails.host)/v1/sdk/fix-asks/\(Self.askId)/thumbnail?token=stub",
                                "width": 74, "height": 160,
                                "expiresAt": Self.dates.string(from: now.addingTimeInterval(600))] as [String: Any]
            return ask
        }
    }

    func answer(_ request: APIRequest) -> HTTPResponse {
        let json = ["Content-Type": "application/json"]
        let path = request.path
        guard path.hasPrefix("/v1/sdk/fix-asks/\(Self.askId)/") else {
            return HTTPResponse(status: 404, headers: json, body: Data(#"{"error":{"code":"not_found","message":"stub"}}"#.utf8))
        }
        if path.hasSuffix("/shown") {
            lock.pintivLocked { shown = true }
            return HTTPResponse(status: 200, headers: json, body: Data(#"{"id":"\#(Self.askId)","askNumber":1}"#.utf8))
        }
        let sent: String
        if let type = request.headers["Content-Type"], type.hasPrefix("multipart/form-data"),
           let boundary = type.components(separatedBy: "boundary=").last, let body = request.body {
            let parts = Multipart.parse(body, boundary: boundary)
            sent = parts.first(where: { $0.name == "answer" }).map { String(decoding: $0.data, as: UTF8.self) } ?? ""
        } else {
            let object = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            sent = object?["answer"] as? String ?? ""
        }
        let first: String = lock.pintivLocked {
            if answer == nil { answer = sent }
            return answer ?? sent
        }
        let state = first == "not_now" ? "not_now" : "answered"
        return HTTPResponse(status: 200, headers: json,
                            body: Data(#"{"id":"\#(Self.askId)","state":"\#(state)","answer":"\#(first)"}"#.utf8))
    }
}
#endif
