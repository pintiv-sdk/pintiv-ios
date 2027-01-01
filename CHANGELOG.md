# Changelog

All notable changes to the pintiv iOS SDK. Versions follow [Semantic Versioning](https://semver.org);
before 1.0.0, a minor version may change the public API.

## [Unreleased]

## [0.11.0] - 2026-12-31

### Added

- Someone else's feedback: its thread's ⋯ offers Report ("What’s wrong with it?", four reasons; then
  "Reported. You won’t see it again." with Undo) and Hide ("Hide everything from Sam?": their pins,
  comments and reactions go for the person, who can bring them back from My feedback › Hidden
  people with Show again). Never on the person's own feedback or the team's replies. A server
  without these routes keeps ⋯ as before (Close), with nothing said. New events, the web SDK's for
  the same steps with its properties: `reportStarted`, `feedbackReported` (`target`, `reason`),
  `reportUndone`, `reportFailed` (`target`: `feedback`), `hidePersonStarted`, `personHidden`,
  `personHideFailed`, `hiddenPeopleShown` and `hiddenPeopleOpened` (`count`), `personShownAgain`
  and `personShowAgainFailed`; and iOS's own `reportHideMenuShown`, `myFeedbackLeaveFeedbackShown`
  and `myFeedbackLeaveFeedbackTapped` (no properties).
- My feedback with nothing sent yet has one button, Leave feedback, which opens feedback.
- The where-to-find tip by pintiv's floating button: when the app shows the floating button and has
  neither a tour anchor nor the project's words, the tip ("Something to change? Tap here and point
  at it.", with "Got it") sits just above the button from the third visit, once. Counted as the
  anchored tip (`tourTipShown`, `tourTipDone` with `tip: where_to_find`); a tap on the button
  counts it done.
- `edgeMarkerClicked` (no properties): a tap on "↑ n above" or "↓ n below" in pin mode, which goes
  to the next pin out of sight that way.

### Changed

- pintiv turns with the app: the screenshot, the comment sheet, its buttons and the keyboard turn
  together (the overlay no longer holds the orientation the screenshot was taken in). With a comment
  open, its screenshot stays, fitted to the new size; in pin mode with nothing open, a new
  screenshot is taken once the turn ends. After each turn and keyboard change the keyboard never
  stays over the sheet. Sideways, × and the filter stand in the side margins beside the cutout.
- "Continue your comment?" always continues, on any screen: the comment comes back on its own
  screenshot and is sent with the screen and pin it was written on. "Go back to the screen where
  you wrote it to continue" is gone.
- The three first-time tips are gone (where to tap, "Drag the pin to move it." and the one after
  the first send, with "Skip tips"): pin mode already says "Tap anywhere". The project config's
  older `tips` setting is ignored, and `tourSkipped` is never sent. `Pintiv.tour.resetPinModeTips()`
  and `Pintiv.tour.show()` are deprecated and do nothing. The where-to-find tip is the one tip left,
  and it shows once per install, whichever kind showed (anchored, the project's words or by the
  floating button). Its bubble takes the approved look: 14 pt corners, 15 pt text, "Got it" in
  14 pt semibold.
- Edge markers ("↑ 2 above", "↓ 1 below") are 34 pt tall with 14 pt semibold text that grows with
  the text size up to xLarge, take taps on a 44 pt tall area, and VoiceOver says what a tap does
  ("Goes to the next one and opens its thread.").
- Archive left the person's own feedback: no Archive in the thread's ⋯ and no Archived list in My
  feedback (Delete covers it). What someone archived on an earlier version shows in My feedback
  again. `feedbackArchived` and `feedbackRestored` stay in `PintivEvent` but iOS no longer sends
  them.
- The person's own upvote box is always there and reads other people's upvotes; it isn't a button
  (a tap does nothing, VoiceOver reads "4 upvotes" as text) and never shows as upvoted.
- My feedback: "1 new reply" (was "1 new reply from the team"), "What you send from this app shows
  here, with any replies.", and the title in semibold.
- The notice after a screenshot follows its approved look: a 52 × 72 thumbnail of the top of the
  screen, 14 pt text under the title, a smaller Send and a drawn ×; its words, its 6 seconds and
  pintiv's own masked capture are unchanged.

### Fixed

- With the phone sideways and the keyboard up, a new pin is shown whole above the comment sheet:
  the screen moves up only as far as the room above the sheet allows, and the pin's top never goes
  past the screen's top edge, × or the filter button. Where there isn't room for the whole pin, its
  top stays in view and the sheet's edge covers only its tip. Upright, nothing changes.
- "Comment on the whole screen", "Sent. Tap anywhere for another." and the pins' stepper step
  aside for a pin just sent under them, as they do for the other pins, where there is room beside
  it (a phone turned sideways): the pin someone just sent stays in sight.

## [0.10.0] - 2026-12-28

### Added

- The question after a release: "Not yet"'s reply shows, under "Attach this screen", a small picture
  of the exact, masked image that will be sent, "This is what the team gets" and "Hide something",
  which opens the image large in the hide tool. Covered parts are painted into the image on the
  phone (off the main thread) before it's sent, and the uncovered image isn't kept. Turned off, the
  picture goes and no image is sent. New events: `reporterAskPreviewShown`, `reporterAskHideOpened`
  and `reporterAskHideUsed`.
- The notice that a reply wasn't sent after its thread closed has Open: the thread opens with the
  typed words in its field, in place when its pin is on the screen in pin mode, otherwise from My
  feedback (offline too). For several, "2 replies weren't sent. They're kept in their threads to
  send again." and Open goes to My feedback. New event: `replyNotSentOpenTapped`.

- Scrolling in pin mode reaches Flutter screens (with pintiv's Flutter package, whose lists aren't
  scroll views): a drag on a Flutter view goes to the package, which scrolls the list under the
  finger with the app's own physics (bounce, fling, a page view's snap), and nothing in the app is
  tapped. Pins ride along with their widgets frame by frame, "↑ N above" and "↓ N below" count live,
  the hint hides while the finger is down, and once the list settles a new masked screenshot is
  taken, as with a native list. The stepper and the markers bring a pin in a Flutter list to the
  middle the same way. `pinModeScrolled` counts the scroll, with the axis the list moved along. A
  package that doesn't say in time whether anything scrolls (half a second) or when it settled (4
  seconds) is let go: pin mode never waits on it. (Wrapper SPI: `PintivContentScrolling`.)

### Changed

- The question after a release fits ideas as well as problems: "The team changed this in X. Does it
  work for you?", "Yes, it works", "Not yet", "What's missing?" and "Thanks! The team will see that
  it works." The card has no Not now button: ✕ or a tap outside still puts it off, with the same
  timing and event. What's sent and the event names are unchanged.

- A change made in pintiv's dashboard now reaches an app that is open within about a second, with
  nothing opened: the floating button, its tip and anything of pintiv's on screen take it then, as
  they do with the settings fetched on a return to the foreground. While the app is in the foreground
  with pintiv configured and on, and once settings already fetched say the server allows it
  (`configChanges.enabled`), the SDK keeps one request waiting on `GET /v1/sdk/config/changes`
  (held by the server up to about 25 seconds, dropped after 60); when the settings' version moves, it
  asks for them again with `If-None-Match` (a `304` keeps the ones in use). Nothing new at launch,
  and nothing in the background: going to the background cancels the request at once. After a
  failure it waits a random time up to a backoff from 1 second doubling to 60; a `429`, a `401` or
  `403`, or the server's switch off stop it until settings fetched later allow it again, and the
  SDK's own fetches (at each open, when the floating button first shows, on each return to the
  foreground) bring changes as before. No public API change.
- Screenshot privacy in an app built with pintiv's Flutter package: a Flutter view the package can't
  answer for at a capture (its finder finds no view then, say a second engine's) is covered whole at
  every level, "Hide nothing" included, as one that doesn't answer in time. The package says it is in
  the app when it registers. Without the package, the rule is as before (covered at the other levels).
- A pin on a widget of a Flutter view that the package says isn't on screen (a row scrolled under an
  app bar that doesn't scroll, still inside the view) goes to the "above" or "below" marker instead
  of showing over the bar.

### Fixed

- Pin mode feels solid and smooth:
  - The comment sheet opens as one piece. It is laid out whole before its first frame (the field
    no longer wipes in cut short, and the buttons never draw above the sheet). It rises at once, in
    the keyboard's own curve and with the screen behind it, to where the keyboard will be (the
    keyboard last seen at that screen size, else the system keyboard's usual height), so the keyboard
    arrives under it and nothing moves twice. With no software keyboard it settles on the bottom
    edge after a moment. A sheet that opens with a kept draft has the draft's height from its first
    frame. With Reduce Motion it fades in where it sits.
  - After Send, the new pin is drawn on its item in every frame while the sheet falls and the
    screen slides back. It no longer shows on the next row's item first.
  - A keyboard that comes late (a busy or slow phone) never takes the comment sheet down and up
    again: the sheet waits for it, up to 4 s, and only rises the rest of the way when it comes; its
    field and buttons stay in it all along. "Continue your comment?", the tour's tip and the Sent
    notice are in their places before they show (the card fades in there), never carried across
    the screen from its top left corner as pin mode opens.
  - "Drag the pin to move it." sits beside the pin it's about, never on it: over the pin and its
    outline, or under them when there's no room above, between the top buttons and the comment
    sheet, its pointer at the pin. It fades in there once the sheet has risen. With no room beside
    the pin (a small phone, the largest text, landscape) it isn't shown, and it isn't counted as
    seen until it has been on the screen.
  - Turning the phone while a comment is written (or a reply typed, or the filters open) moves
    nothing: the sheet, its words, the pin and the keyboard stay where they are, and the screen
    behind doesn't jump. pintiv's screen keeps the screenshot's orientation, and the keyboard's
    changes during the turn are read once it is over.
  - Picking up a pin no longer moves the screen under the finger. The screen holds still until the
    pin is let go, then settles. It still moves up when the pin is dragged toward the sheet, to
    reach what the sheet covers. The magnifier shows the screen from its first frame (never a black
    disk).
  - Going to a thread (next, previous, a swipe on the card, "above" and "below", a tap on its pin)
    is one motion. Before anything moves, the card's height, its side of the pin and where the pin
    must sit for the whole card to fit are decided, and the app scrolls once, to there (not at all
    when the card already fits where the pin is). The open card stays on screen, solid, while the
    app moves, and the next one fades in over it at its final place, side and size, the app never
    showing through either: no empty moment, no pop, no second scroll, and it never flips to the
    other side. A thread opened again a moment after it closed shows whole at once. Content that comes later grows the
    card away from its pin, animated. A card that can't fit whole scrolls inside. A pin already in
    full view isn't scrolled to, so a sideways row no longer moves for it. The counter changes
    once, at the start of the jump.
  - Pins and the element outline stop at a bar the app draws over its list, such as a fixed header
    with a search field, a filter row or a bottom bar. A pin whose item scrolled under the bar isn't
    drawn and counts in "above" or "below". A pin partly under it is cut at the bar's edge.
  - "↑ N above" sits in the top row, centered between × and the filter button. Both markers wait
    until the comment sheet has closed, then fade in.
  - "Tap anywhere to leave feedback" shows once each time pin mode opens, and fades in and out.
    "Comment on the whole screen" keeps its place when the Sent notice goes (the notice makes way
    for it).
- An App Review thread open when a new accent color arrived kept the old one until it was opened
  again; it now takes the new colors at once, keeping what's typed.
- A reply is never posted twice: each reply (on feedback, in My feedback and on App Review's pins)
  and each answer to "Is this fixed for you?" sends an `Idempotency-Key`, made at the first Send
  and sent again by "Try again" for the same words, so a retry whose first answer was lost gets
  the reply the server already made.
- A typed reply or edit is no longer lost when its thread closes (a tap outside the card, the
  stepper, another pin, a swipe, leaving the app): it is kept per item while feedback is open and
  shows again when the thread reopens. A sideways swipe no longer steps to another pin while a
  field has the keyboard.
- A reply, edit or delete already sent is no longer cut short when its thread or feedback closes:
  it finishes, in the app's background time when it leaves the front. Its words stay on the device
  (in memory) until the server has them. A failure that comes after the thread closed is said at
  the bottom of the screen ("Your reply wasn't sent. It's kept in its thread to send again.", "Your
  edit wasn't saved. It's kept in its thread to save again." or "Couldn't delete. Open it to try
  again."), and the thread shows the words and "Try again" when it reopens.
- A comment shown as "Sent" during its 5 seconds of Undo is now written to the device at the tap
  (as a report the outbox sends at a later launch if the app ends meanwhile), and Undo deletes it.
  pintiv's own error guard keeps it as a saved report instead of deleting it. A switch of API host
  during those seconds still deletes it, as every report saved for another host is deleted.
- Your own reaction now has an outline you can see with every brand color, light and dark. The
  outline is the same as the upvoted box's: on a dark card it's the accent, moved toward white just
  far enough to read at 4.5:1 against the card, so a near-black or deep violet accent no longer disappears. In
  light mode a very light accent that barely shows on the card gets the dark ink outline instead, on
  your own reaction and on the upvoted box alike. This applies to the thread and to pin mode's
  threads.
- The comment sheet opens at its real height every time: the next comment no longer starts with
  the last one's measurements (its field's height after a long comment, the Updates chip's place),
  and the sheet is measured at its own width before it is drawn, never shown at a guessed height
  first. One keyboard request per open.
- A `reset()` never removes an install ID made while it removes the other API hosts' IDs: a host
  used again during the reset (by an observer of the app's settings, say) kept using an ID stored
  nowhere, and the next launch would have made another, splitting that person's feedback in two.
- The Kotlin Multiplatform bridge answers `setHoldsPrompts:`, so pintiv's Kotlin Multiplatform SDK
  can set `Pintiv.holdsPrompts`. No new public Swift API.

## [0.9.1] - 2026-12-25

The fixes from an outside review of the SDK, and buttons that stay visible with any brand color.
Turning pintiv off stops feedback that is already open and every upload, a comment refused after
feedback closed says so on screen, and a rare freeze and a busy retry loop are gone. New on the
device: a saved report may keep why it waits (`waitReason`, in its file in
`Application Support/pintiv/outbox`). No new public API (`submitFailed` now sets the existing
`PintivEventProperties.reason`), no new permission, Info.plist key or background mode, and no change
to the data types the privacy manifest declares; still iOS 15.1 or later.

**Off means off:**

- Turning pintiv off (`Pintiv.isEnabled = false`) now closes feedback that is already open and any
  intro tour tip on screen. A comment being written, or one still in its Undo seconds, stays on the
  device unsent and is offered back the next time feedback opens.
- With pintiv off, nothing is uploaded, checked right before each request goes: feedback and saved
  feedback (retries included), replies, edits, reactions, upvotes, similar-feedback lookups, App
  Review, sign-in, "Is this fixed for you?" (its settings and saved answers) and pintiv's own error
  reports.
- App Review images waiting on the device are deleted when pintiv is turned off, in an App Store
  build, and after 7 days even if App Review never runs again.
- Docs: `isEnabled` is kept in memory and is true again at every launch: set it before `configure`
  at each launch.

**Comments that aren't lost:**

- A comment the server refuses after feedback has closed now says so in the pill that floats over
  the app, not only to VoiceOver.
- An expired or invalid identity token no longer loses the comment: it is saved on the device for
  that person and sent as soon as the app calls `identify(token:)` with a new token for the same
  person. When a pintiv sign-in session has ended, the comment is sent again at once, signed out of
  pintiv.
- A refused comment is kept even if a newer comment was already started: it is offered once the
  newer one is sent or discarded (in the same launch), and only to the person who wrote it (one sent
  while nobody was identified is never offered to someone identified later).
- `submitFailed` now says why, in `properties.reason`: `unauthorized`, `refused`, `tooLarge`,
  `unsupported`, `disabled`, `network` or `server`.
- When `identify(token:)` names another person or nobody, or `configure` gets another project key
  or host, a comment still in its Undo seconds is kept for the person who wrote it (as `reset()`
  does) and feedback closes: no comment field is left open with nowhere to save.
- Opening feedback before `identify(token:)` no longer deletes the identified person's kept comment:
  it stays on the device until that person is identified again, and is deleted only when someone
  else is.
- A kept comment with a lot of drawing comes back after the app is ended: the drawing is stored
  thinned, as it is uploaded, and no draft file the SDK can't read back is written.

**Saved feedback:**

- Saved feedback that can't go no longer makes the SDK try again about once a second. The retry
  timer waits only for a moment still to come, and only for feedback the current person and project
  can send, and moves earlier when feedback with a sooner wait is saved.
- A timeout, DNS or TLS failure, or an unreachable API gets a timed retry with a growing wait (30 s,
  doubling, at most an hour), even when the phone was online all along.
- A saved comment too large for a slow connection no longer holds back the newer ones, and each
  upload's time limit grows with its size, up to 5 minutes.
- Saved feedback is deleted only when pintiv's own API refuses it for good. A 404, 405, redirect,
  proxy answer, 5xx or a 403 without pintiv's code keeps it to try later, up to the usual 7 days,
  and no longer turns feedback off for the project.

**Fixed:**

- An app that watches its settings (`UserDefaults.didChangeNotification`) and calls `reset()`,
  `open()` or turns on the floating button from there no longer freezes: pintiv writes its settings
  only after releasing its own locks.
- A view whose opacity isn't a number (NaN or infinite) can no longer crash the app while "Where
  users may get stuck" counts; other sizes, positions and waits are converted the same safe way.
- Turning the phone while writing a comment keeps the comment field, ×, the pin and the buttons in
  sight, on iPhone and iPad: the keyboard's overlap is worked out again once the turn ends and
  capped, and a keyboard turned against the frozen screenshot goes down.
- A long comment put back by "Continue your comment?" or Undo shows at its full height (up to 5
  lines) at once.
- "Continue your comment?" no longer shows the screen's name. Debug builds log one hint when a
  screen has no name and falls back to a SwiftUI hosting controller's class name; the README and
  the install guide say SwiftUI apps name each screen with `Pintiv.screen`.
- An App Store, ad hoc or enterprise install never counts as a tester build: TestFlight needs the
  sandbox receipt and no embedded provisioning profile, the staging host counts as internal only in
  a Debug build or a TestFlight install, and an App Store install on the staging host logs a
  warning.
- App Review checks the screen's name, the screen on top and the exclusion again after taking an
  image, and takes none while a screen is coming or going.
- "What's sent" says what was really hidden at the screenshot's privacy level, and mentions what the
  pin points at and the app's own details when those are sent.
- With a white, pale or near-black brand color, a button filled with it (Send, Save, Keep it, "Show N
  pins", sign-in's buttons, Done, the "Is this fixed for you?" buttons, Continue) gets a thin edge
  when the color can hardly be seen on the surface under it, so it keeps its shape: dark on a light
  surface, a soft white on a dark one. Avatars in that color keep a visible circle in a neutral gray.
  Status colors don't follow the brand color.
- The sample pins, the pin on the screenshot's review and What's sent, and the pick-a-screen pin
  take a brand color changed in the dashboard at once, like every other pin.
- In React Native and other wrapper apps, a pin on a sheet points only at views on that sheet: a
  view or a list the screen behind it also has is never used instead.
- Apps built with pintiv's Kotlin Multiplatform SDK get `answer` (the answer to "Is this fixed
  for you?") on `reporterAskAnswered` on iPhone, as Android apps already do: the bridge to Kotlin hands
  over every event property.

## [0.9.0] - 2026-12-25

Scrolling in pin mode, pins that send, open and delete at once, and prompts that wait for a good
moment (`holdsPrompts`, and "Is this fixed for you?" waiting by itself), with private areas staying
masked under a sheet and a Flutter view that can't be read covered whole. New public API:
`Pintiv.holdsPrompts`, `PintivEvent.pinModeScrolled` and `PintivEventProperties.axis`. Removed:
`PintivEvent.pinModeLeftToScroll`, with the drag that left pin mode. New on the device: the keys of
feedback deleted from a pin just sent before it landed (`Application Support/pintiv/outbox.withdrawn`);
the README's "Privacy" section lists it, and says that pin mode captures the screen again after each
scroll, each capture masked in memory. No new permission, Info.plist key or background mode, and no
change to the data types the privacy manifest declares; still iOS 15.1 or later.

**Scrolling in pin mode:**

- In pin mode, a drag scrolls the app under it, pin mode staying on, instead of leaving
  pin mode for "Go to the screen". Whatever scrolls under the finger scrolls as it would without
  pintiv: lists, pages, horizontal carousels (UIKit and SwiftUI scroll views, React Native's). A drag
  is a finger that moves past the touch slop: a tap still drops a pin, and a drag never does. The
  tint stays, × and the pins' controls stay, and the pins move with what they point at, frame by
  frame; a pin that leaves the screen joins "↑ n above" or "↓ n below", which count live. The hint
  hides from the touch until the scroll has settled (after any fling); then the screen freezes
  again where it is, with a new screenshot masked in memory as before, so the next pin and its
  screenshot are of what shows now. While a pin waits for its comment (its sheet open, or lifted to
  drop again), a drag doesn't scroll; nor with drawings or areas hidden on the frozen screen.
  VoiceOver's three-finger scroll scrolls the app the same way, in place of the "Scroll the app
  first" action.
- The stepper counts the pins in screen order, top to bottom (a pin on another screen,
  or on a sheet not on show, isn't counted). ‹ and › scroll the app so that pin sits near the
  middle of the screen (or as near as the content lets it), smoothly, or at once with Reduce Motion,
  then open its thread. "↑ n above" and "↓ n below" do the same for the nearest pin that way.
  When a thread opened this way, or by a tap, would be cut short where its pin sits, and moving the
  pin a little off the middle lets the whole thread fit with the pin still on screen, the app scrolls
  that much more, the thread staying open.
- Fixed: a long thread's Reply field (with Send and its padding) always shows whole at the card's
  bottom, the messages scrolling above it, however the thread opened (the stepper, a marker, a tap)
  and on App Review's review pins too. It used to scroll with the messages and could be cut off.
- Usage counts: `pinModeScrolled` once per scroll of the person's in pin mode, once it has settled,
  with `axis`: `x` (across) or `y` (up and down). The stepper's and the markers' own scrolls aren't
  counted. `pinModeLeftToScroll` is no longer sent.

**Pins that send, open and delete at once:**

- A pin sent in pin mode looks like any of the person's own pins at once, and its upload and quiet
  retries run out of sight (no "Sending…"). A tap on it, during Undo's seconds or the upload, opens
  its thread from its own words, with Edit, Archive (with My feedback on) and Delete; what they do
  waits for it to land. Delete during Undo's seconds is Undo (nothing is sent); during the upload, or
  while it waits on the device, the pin goes at once, the report is never sent again (after a relaunch
  too) and, if it lands anyway, it's deleted on the server.
- When the app scrolls under pin mode, a pin just sent follows its content (Undo and Delete still
  work, and Undo brings the comment back with the screenshot on show now).
- Any pin's thread opens at once from what the pin already has, with no spinner or "Loading"
  (VoiceOver still hears it); the replies and reactions fill in when they come, and the first three
  pins on screen have theirs fetched as pin mode opens. A load that fails shows nothing until the
  person acts on the thread, which tries once more quietly; only a second failure shows "Couldn't load
  this thread." with Try again.

**Prompts that wait for a good moment:**

- `Pintiv.holdsPrompts` (true or false, false by default, for this launch only; it can be set
  before `configure`): while it's true, pintiv shows nothing on its own ("Is this fixed for you?",
  the tour's where-to-find tip, the screenshot banner, the "saved reports sent" pill). What the
  person opens still opens, the button stays, sending and usage counts go on, nothing is deleted,
  and a card already open stays open. Set back to false, a held "Is this fixed for you?" shows a
  second later.
- "Is this fixed for you?" (and the tour's where-to-find tip) waits, with no code in the app, while the app presents a view controller
  over its screen (a sheet, a full-screen cover, an alert, SwiftUI's too, in any of the scene's
  windows) or the person is typing in it; once nothing holds it, it waits one more second, so it
  never opens between two screens. A view controller presented full screen that stays up,
  unchanged, for 3 minutes of active use counts as the app's own screen (an app whose main screen
  is itself presented); `holdsPrompts` is the sure way to hold a paywall. A held ask isn't reported
  shown, so it comes back in a later session.
- Every project settings request carries the identity token and the pintiv sign-in session, when
  there are any, and the check for "Is this fixed for you?" asks again when its copy was fetched for
  someone else (before a sign-in, or stripped after a change of person): a person known only by
  their pintiv sign-in no longer misses their ask.

**Screenshot privacy:**

- Private areas stay masked under a sheet: a mask for a view under an opaque, settled sheet is drawn
  only over the part of the view that can be seen, and not at all when the sheet hides all of it; a
  view under a see-through sheet, a sheet still moving or a sheet's rounded corner keeps its mask there.
- Screenshot privacy with a Flutter view that pintiv's Flutter package doesn't answer for (an app
  built with Flutter without the package): the view is covered whole at Hide sensitive fields and at
  Hide passwords and card details only, even with `pintivMasked = false`, since the SDK can't see the
  password fields Flutter draws. At "Hide nothing" nothing Flutter draws in it is covered (native
  password fields in or over it still are). It is found by its class
  name, with no new dependency: an app without Flutter sees no change.

**Fixed:**

- A pin on a sheet is no longer lost when the screen under the sheet has a view at the same place in
  its view tree: only the sheet's views are looked at for it.
- A view that got its content provider (pintiv's Flutter package's Flutter view, the Capacitor
  plugin's web view) while a screenshot waited for another view's answer, or that its package found
  only then, wasn't asked, and was captured by the SDK's own rules, so at "Hide nothing" nothing in
  it was masked. It is now covered whole at every level, as a view that doesn't answer in time.

## [0.8.0] - 2026-12-24

"Is this fixed for you?", the new comment sheet (images, and "Discard your comment?"), "Sent" with
Undo from the moment of Send while the upload runs out of sight, changes made in pintiv's dashboard
restyling an open app, threads steady from their first frame, pins that stay visible on any brand
color, each sheet keeping its own pins, the full emoji picker on App Review's review pins, 👍 as an
ordinary reaction, and pin anchors that pass pintiv's API rules. New public API: the `PintivEvent`
cases `reporterAskShown`, `reporterAskAnswered`, `reporterAskDismissed`, `commentSheetClosed`,
`discardPromptShown` and `discardPromptAnswered`, and `PintivEventProperties.answer`. New on the
device: answers to "Is this fixed for you?" not sent yet (`Application Support/pintiv/fix-answers`)
and one UserDefaults flag (`pintivSentFeedback`); the README's "Privacy" section lists both and what
the ask reads and sends. No new permission, Info.plist key or background mode, and no change to the
data types the privacy manifest declares (its note on the SDK's UserDefaults keys now names the
flag); still iOS 15.1 or later.

**"Is this fixed for you?":**

- When the team fixed something the person reported and the app runs the version the fix shipped
  in, a card asks "Is this fixed for you?" (once more after Not now, twice at most), with their own
  comment, their screenshot's thumbnail and when they sent it, and "Yes, it's fixed", "Still
  happening" and "Not now" (✕ or a tap outside is Not now). Never while pinning feedback, in a session's first
  5 seconds or over another pintiv screen. The SDK asks the project settings for it in the
  background (3 seconds after the app is active, at most every 15 minutes), only on an install that
  sent feedback or where the app identified a person or a pintiv sign-in is kept, with the identity
  token and the sign-in session.
- "Yes" shows "Thanks! The team will see that it's fixed." for 3 seconds. "Still happening" turns
  the card into a short reply: optional text, and "Attach this screen" on by default, masked in
  memory at the project's Screenshot privacy before it is encoded (never on an excluded screen; a
  screenshot over 2 MB is left out and the answer goes without it). The answer lands in the
  feedback's thread.
- An answer that can't go now (no connection, the server couldn't take it, or it refused the
  identity token or sign-in with `401`) waits on the device and goes when the connection is back or
  the app is next active: as the same person only, at most 10 answers or 50 MB, for 7 days or 8
  tries. `reset()` deletes the answers and the `pintivSentFeedback` flag.
- Usage counts: `reporterAskShown`, `reporterAskAnswered` (`answer`) and `reporterAskDismissed`;
  counts only, never the comment, the text or the version.
- The card reads the feedback's details from the ask (when it was sent, its app version and screen:
  "You sent this Dec 14 · 3.2.1 · Checkout", and its thumbnail, loaded once with no credentials),
  and My feedback only for what an older server leaves out.
- Dark Mode: the ask, Still happening and the thanks toast take the approved dark colors whenever
  the app's interface style is dark, and change with it while the card is open.

**Sending:**

- The send toast is drawn as the approved design (14 pt text, Undo as a small chip, no ×). Online
  it says "Sent. Tap anywhere for another." with Undo from the moment of Send (feedback without a
  screenshot and comments on the whole screen too, where it said "Sent"), and the upload and
  its retries run out of sight: when the server can't take it now (`408`, `429`, `5xx`, no answer),
  the feedback is kept and retried quietly, with no "Saved…" pill, now or when it goes. Offline at
  Send and a refusal ("Couldn't send…") are as before.
- Feedback without a screenshot closes when the upload starts, as before; its "Sent. Tap anywhere
  for another." toast now stays 3 seconds in a window of its own that touches go through, and a
  refusal is shown there.
- "↓ n below" keeps 8 pt above the send toast, the archive toast and the saved pill, and the saved
  pill keeps clear of the pins' stepper and "Comment on the whole screen".

**The comment sheet:**

- The box people type feedback into is now a sheet rounded at the top, its surface reaching behind
  the keyboard so the keyboard shows the sheet (light or dark), never the app. The field is on top
  (16 pt text); Screenshot, Images (its count in a badge), Draw and Updates sit under it as round
  buttons, with × and Send on the right (Send dims until there's text). × closes the sheet and the
  keyboard. While pinning feedback, a comment with something in it (text, an image or a drawing) is
  kept: pinned feedback stays on and the next tap drops the pin again with it (`pinRedropped` with `via`:
  `close_button`, a new value in the spec, as on Android); with nothing in it, the pin goes and pinned
  feedback is as it opens. Without a screenshot, × closes feedback and keeps a comment with text for the
  next time. The words while the pin waits to drop again are now "Your comment is kept. Tap where to
  pin it." (they were "Tap where it's wrong. Your text is kept."), and the grabber's spoken hint
  "Tap where to pin it again.". What's sent, the outbox, Undo and the "Sent" toast are unchanged.
- The comment sheet's images: 56 pt thumbnails between the field and the buttons, each with its
  remove × ("Remove image 1", its badge `#1C1C1E`, as designed); no "+" tile (the Images button adds
  images). The sheet grows upward with them; on a short screen the thumbnails give way first, then
  "Sounds like", and the field and buttons stay. On a short screen, "Sounds like" is counted as shown
  (`similarShown`) only once it has room to show.
- Swiping the comment sheet down with something in the comment asks "Discard your comment?" (the
  comment quoted): Keep it does what × does; Discard drops the pin and the comment, and pinned feedback
  is as it opens. With nothing in the comment, the swipe drops both at once.
- New events, in pintiv's usage counts only: `commentSheetClosed`, when the comment sheet closes by
  its × or a swipe down, defined as on Android (`via`: `close_button` or `swipe_down`, and `kept` and
  `pinModeOn`, yes or no); `discardPromptShown`; and `discardPromptAnswered` (its answer, `keep` or
  `discard`). New cases `PintivEvent.commentSheetClosed`, `.discardPromptShown` and
  `.discardPromptAnswered`; `commentSheetClosed` gives your event handler only `via`, which
  `PintivEventProperties` already has.
- **Fixed:** while pinning feedback, the filter button stays live while a comment is open or its pin waits, and
  a tap on × or the filter button never drops or moves a pin (it used to move the waiting pin onto
  the filter button). Filters opens over a comment and keeps its pin, sheet and text.
- **Fixed:** the keyboard comes up for the comment field even when the field can't take it at once
  (on a busy or slow device, or while the sheet is still rising): the field asks again when it joins
  its window, when it lays out and a few times in the first second, and stops once it has the
  keyboard, the keyboard is sent down or another field starts editing. No public API change.

**Pins and threads:**

- **Fixed:** an opened pin's thread is complete and steady from its first frame. Its date shows at
  once (from the pin list's `createdAt`), and until the full comment is in, a preview the server may
  have cut ends at its last whole word with "…", never mid-word. The add-reaction button (or its
  empty place, while the reactions row has it), the reactions the pin list gave, the upvote box and
  the reply field are there from the first layout, so the text never re-wraps when the thread loads
  or a reaction comes or goes; Send waits for the thread, and a failed load keeps the field. A
  reaction or upvote given while the thread loads keeps the server's answer to it. The thread opened
  from My feedback has the item's date and upvotes at once too. A comment's own images still come
  with the thread (the pin list doesn't say whether a comment has any), fading in under the text.
- **Fixed:** the upvote box's chevron and count read at 4.5:1 or better on its fill, upvoted or not,
  in light and dark, with any accent. Upvoted in dark mode it is a white chevron and count on the
  accent (darkened only as far as white needs, for a light accent), with an edge that shows on the
  dark card. No public API change.
- **Changed:** 👍 is an ordinary reaction on the feedback too, as on a reply. Picked in a pin's
  thread (the quick reactions, the full emoji picker or its chip) it goes to the reactions route,
  shows as a 👍 chip counted apart from the upvotes, and sends `reactionAdded` or `reactionRemoved`;
  it never upvotes. Only the upvote box upvotes: `pinUpvoted` and `pinUnupvoted` carry `from` `box`
  alone, never `picker`. 👍 given on the web or by the team shows as a chip. No public API change.
- **Fixed:** pins no longer disappear when the brand color is white or very light. A pin color with
  under 3:1 contrast with white (WCAG 2.2's non-text contrast) now draws in dark ink `#040838`
  everything that was white on a pin: the dropped pin's border and the hole in it (on the screen and
  on the review's screenshot), the ring and number or initials on your pins, sent pins, avatar pins,
  sample pins and clusters, and the above and below markers' text, which also get a 2 pt ring in
  it. Other colors keep white. The pin's color and its edge are then always opposites, so one of
  them stands out on any screen. Each appearance follows its own accent (Appearance and branding's
  light and dark colors). Pins and markers no longer draw in the theme's `onPrimary`.
- **Changed:** the floating pintiv button (and the pin while you choose a screen) has a 2 pt ring,
  inside its 56 pt, and its mark in the pin's edge color, in every color: white on a dark or strong
  color (pintiv's blue included), dark ink on a light one. The outline around the element under a
  new pin is the accent's dashed line between two 2 pt rings in the edge color. The tour's outline
  and the magnifier's ring get a thin line in the edge color beside the accent, and others' pins
  turn the rule around on a light color (a dark disc with the color as its ring and number). No
  public API change.
- **Fixed:** while pinning feedback on a sheet, the "↑ above" and "↓ below" markers and the pin count no longer
  include pins from the screen under the sheet or from other sheets: only pins anchored on the sheet
  on top show there. An unnamed SwiftUI sheet or full-screen cover is now keyed by its content's
  view type (`PresentationHostingController<ReviewsSheet>`), and an unnamed React Native `Modal` by
  its content's outermost `testID`, instead of the class name every such sheet shared, so each
  keeps its own pins with no app change. Pins left before under the shared key show only on a sheet
  where their view, found by its accessibility identifier, is. A sheet named with `Pintiv.screen`
  keeps its name. No public API change.
- **Fixed:** pinned feedback's "When" filter asked for pins with `since=7d`, `30d` or `all`, which
  pintiv's API refused before its fix for them, so pinned feedback could show no pins. It now sends
  `since` as an ISO 8601 date-time in UTC, to the millisecond (now minus 7 or 30 days, by the SDK's
  network clock), as the spec describes and the Android SDK does, and leaves it out for all time. No public API change.
- **Fixed:** a pin's anchor (what it points at in the app) now always passes pintiv's API rules, as
  Android's does, so pins on table, collection and SwiftUI List rows keep their anchor. A row is
  recorded as `<CellClass>:s<section>[<row>]`; an identifier inside a row as `id:<identifier>`
  after the row's path; an accessibility identifier (or React Native `testID`) with white space,
  `@`, 7 or more digits in a row or other characters isn't used (an ancestor's, or the view's path,
  is); a path deeper than 24 levels names the deepest ancestor that fits instead of being cut with
  `*`; a scroll offset under 0 (at rest under a navigation bar) is sent as 0; and a scroll view with
  no content size sends no scroll data. How pins look is unchanged.
- **Fixed:** a pin deep in a scrolling list whose path would be cut back to the list or above it now
  anchors to the list itself (when it can be named) and keeps moving with its content. A pin whose
  spot the screen can't scroll to (its scroll view already at its top or bottom, or the spot outside
  its content) shows where it was dropped instead of an edge marker pointing nowhere.
- **Fixed:** a pin dropped inside a plain scroll view (not a table or collection) now finds the view
  it was dropped on after the screen scrolls. UIKit adds views of its own under every scroll view
  (the scroll indicators, and on iOS 26 and later the scroll edge effect) and moves them when the
  screen scrolls, and a pin's path counted them. Paths now count the app's own views only. Pins left
  with 0.7.0 and earlier still find their view: each way of reading the old path is tried, by class,
  and while the content keeps its size the one under the pin's scroll position wins.

**Changes made in pintiv's dashboard:**

- **Changed:** a change made in pintiv's dashboard shows in an open app the next time the SDK asks
  for the project's settings (below), with no relaunch. When the project's settings change anything
  pintiv shows (the theme and accent colors, "Powered by pintiv", the buttons' settings, statuses,
  the tour, features), the floating button, its tip and anything of pintiv's that's open (pinned
  feedback, its pins and threads, the comment sheet) take it then, colors in a 0.2 s crossfade (none with
  Reduce Motion). A feature turned off closes cleanly, never while someone is writing: it waits
  until they send or close. The settings are asked for when the floating button first shows in a
  launch (after it shows the last theme kept), on every return to the foreground after an open or
  with the floating button on (no longer only for a copy a minute old), and at each open, whatever
  their `cacheSeconds`: one request at a time, at least 5 seconds apart (30 for the background
  fetches), 60 an hour at most. A server that sends an `ETag` gets `If-None-Match`, and its `304`
  keeps the copy. The theme kept for the next launch is always the newest answer. No public API
  change.
- A brand color that arrives while pintiv shows recolors the pins and their edges together: the
  dropped pin and the magnifier, your pins and others', clusters, sent pins, the above and below
  markers, the outline around the element under a new pin and the floating button, as well as the
  comment sheet's surface behind the keyboard and "Discard your comment?"'s Keep it. No public API
  change.

**App Review and Sample feedback:**

- App Review's review pins take any emoji, as pinned feedback's other threads do. The smiley on a review
  pin and on each reply opens the quick reactions (👍 ❤️ 😂 🎉 🔥 👏) and +, which opens the full
  emoji picker (search, Frequently used, every emoji by group, the skin tone, light and dark).
  Reactions other than the five it offered before, given on the web or by the team, now show as
  chips and can be taken back, and a refused one goes back as it was. Opening the full picker sends
  `emojiPickerOpened`; `reactionAdded` and `reactionRemoved` are as before. No public API change.
- **Fixed:** in dark mode, the Team label on a review pin's comment and on the team's replies is
  readable: light purple `#BDB4FF` on `#2A2456` (7.5:1), as the "Whole screen" chip, instead of the
  light-mode accent on its dark tint. Light mode is unchanged. No public API change.
- Sample feedback: the team's avatar on the third sample's reply and on the sample reply is the
  app's initial in white on green (`#2F6B5A`) in light and dark, as on Android, instead of the
  accent. While a comment is written, the sample pins stay where they are instead of hiding, but
  take no taps and VoiceOver skips them; an open sample card closes, the "Samples · sandbox key
  only" label hides, and a sample pin under the person's own pin steps aside until the pin moves
  off it. Still drawn on the device only. No public API change.

**Cross-platform packages and error reports:**

- The bridge pintiv's Kotlin Multiplatform SDK (`com.pintiv:pintiv-kmp`) calls through: internal,
  with no new public API. It names that SDK in every request (`pintiv-kmp/<version>
  pintiv-ios/<version>`) and has Compose Multiplatform views painted over in screenshots until the
  Kotlin SDK says what's inside them. A native app's behavior is unchanged.
- Error reports (`POST /v1/sdk/diagnostics`) say whether each was a `crash` or a `warning`
  (`severity`), so App Review's "SDK errors in this build" counts them apart. Every error pintiv's
  guard catches turns feedback off for the launch and is a `crash`; the SDK sends no warnings yet.
- Under pintiv's React Native, Flutter, Capacitor or Kotlin Multiplatform SDK, an error report names
  that SDK and its version (`platform`, `sdkVersion`) instead of `ios` and this SDK's, as the API
  asks.
- A wrapper SDK's version is taken only when pintiv's events route takes it (the API's
  `SdkEventsVersion`: up to four dotted numbers, then an optional `-` or `+` suffix; 32 characters
  at most), as on Android. Any other is dropped and the requests keep this SDK's own version, so no
  events batch is refused for it. Internal, with no new public API.

**Capture and docs:**

- **Fixed:** when the first way of drawing the screen failed, the SDK's backup could show a frame
  older than its masks while the screen moved (mid-scroll or mid-animation), so the edge of private
  content could show beside its gray box. Capture no longer uses that backup (`drawHierarchy`
  without screen updates): it now falls back straight to the next one (`layer.render`), which draws
  what the masks describe.
- Docs: the kept draft's screenshot follows the app's Screenshot privacy setting (at "Hide nothing",
  only password and one-time-code fields are masked in it); the guide no longer says it is never
  unmasked. No behavior change.

## [0.7.0] - 2026-12-19

Answers and trust while pinning feedback (the reply dot, fixed pins, pin bubbles, What's sent,
comments on the whole screen, long-press reactions with every emoji, and new haptics), nudge the
pin, Continue your comment and "Sounds like…", the team's replies and reactions on App Review's
review pins, a presented sheet as its own screen while pinning feedback, feedback saved offline that
says "Saved" from the start, the kind of build on each feedback sent, and additions to the hook
pintiv's cross-platform packages build on. New public API: the new `PintivEvent` cases below and
`PintivEventProperties.size`. Two new things kept on the device: an unsent comment, for 24 hours
(`Application Support/pintiv/draft`), and the emoji picker's last picks and skin tone
(UserDefaults); the README's "Privacy" section lists both. No new permission, Info.plist key or
background mode, and no change to what the privacy manifest declares (its note on the SDK's
UserDefaults keys now names the emoji picker's); still iOS 15.1 or later.

**Answers and trust while pinning feedback:**

- A red dot on the person's own pin when the team replied since they last opened it. Opening the
  thread marks the team's new replies "New" and the dot goes; My feedback shows the same.
- A fixed item's pin is a green check instead of its number. Its thread's status says "Fixed in
  {version}" (or "Fixed"), and when the running app is older: "You're on {current}. Update the app
  to get the fix."
- Pins whose circles would overlap group into one bubble with the count. A tap spreads them around
  the spot, a tap on one opens its thread, a tap outside groups them again; redone after rotation
  and scrolling.
- What's sent: the comment field's Screenshot opens a sheet with the exact image that will be sent
  (masked, with the pin), a switch to send text only, and Done.
- Comment on the whole screen: a button at the bottom of pinned feedback (the first element
  VoiceOver reads) opens the comment field with no pin, a dashed outline around the screen and a
  "Whole screen" chip; it sends `meta.target: screen` with no pin.
- Long-press any comment or reply for six quick reactions (👍 ❤️ 😂 🎉 🔥 👏) and + for every emoji:
  the web SDK's picker (search, Frequently used, every emoji by category, the skin tone) in a sheet
  that swipes down to close. The add-reaction icon still works. Reactions can now be any single
  emoji. The picker's emoji data comes from emojibase-data 18.0.0 (MIT; see NOTICE), built into the
  SDK: the picker loads nothing. Its last picks and skin tone are kept in UserDefaults; `reset()`
  removes them.
- Dark mode: the "Comment on the whole screen" button and the "Whole screen" chip have their own
  dark colors.
- While a bubble of pins is spread out, "Tap anywhere to leave feedback" makes way.
- Haptics: a light tap when the pin drops (was medium), a success notification when it sends, and
  nothing on a drawing's Undo (was a light tap). Still off with `configure(..., haptics: false)`,
  and UIKit follows the system's haptics setting.
- New events: `replyDotShown`, `newReplyOpened`, `fixedPinOpened`, `updateNudgeShown`,
  `clusterExpanded` (with `size`), `screenshotPreviewOpened`, `screenshotTurnedOff` (with `from`:
  `preview`), `wholeScreenStarted` (with `from`: `pill` or `voiceover`) and `wholeScreenSent`;
  `reactionAdded` carries `from`: `long_press` from the quick reactions, and `frequent`, `search` or
  `picker` from the full picker; `emojiPickerOpened` (with `target`) and `emojiSearched` (with
  `count`, never the text) as the web SDK sends them. New property: `PintivEventProperties.size`.
  All of them are in pintiv's own usage counts too, and a reaction's emoji is counted whichever
  emoji it is.

**Nudge the pin, Continue your comment and "Sounds like…":**

- Nudge the pin: while the comment is open, the dropped pin can be held and dragged; the keyboard
  and the text stay, a dashed outline follows the element under the pin, and letting go keeps the
  new spot. VoiceOver's "Move pin" steps it through the nearest elements. New event: `pinNudged`.
- Continue your comment: × (or Esc, a call, the app leaving or being ended) keeps an unsent comment
  for 24 hours, now on disk too (`Application Support/pintiv/draft`: excluded from backup, the
  app's default data protection, the masked screenshot only, written off the main thread). The
  next time pinned feedback opens, "Continue your comment?" offers it back (Continue, or "Go to
  <screen> to continue" on another screen) or Discards it. × no longer asks "Discard this
  feedback?" (`feedbackDiscardAsked` and `feedbackDiscarded` are no longer sent). A project switch,
  `reset()` or `identify(token:)` leaving an identified person drops the draft; a draft read back
  from disk is offered only to the person who wrote it, and it is deleted from the disk once 24
  hours old even if feedback never opens again. New events: `draftOffered`, `draftDiscarded`
  (`draftRestored` now means Continue).
- "Sounds like…": similar feedback is asked for from 3 words (was 12 characters), still after a
  pause, and shows in a band above the dock's grab handle: "Sounds like", the item's first line,
  "▲ n · Upvote". Upvote now adds the vote instead of sending the comment ("Upvoted instead. Your
  text wasn't sent.", with Undo and no × for 5 seconds; the item's pin shows with a halo
  meanwhile). New events: `upvotedInstead`, `upvotedInsteadUndone`.
- The dock takes a new height at once while the keyboard is up (a line showing, as "Sounds
  like…"): before, it eased in and the field dipped under the keyboard for a moment.

**App Review: the team's replies and reactions on review pins.** In a tester build's pinned
feedback, a review pin's thread shows the team's replies in order with the testers' (the member's
initials and name with the Team label), and the pin and each reply take reactions as other threads
do (the add-reaction icon, the picker of five, the chips with their counts). No new public API; the
existing `reactionAdded` and `reactionRemoved` events are sent.

**A presented sheet is its own screen while pinning feedback.** A page sheet, full-screen cover or
React Native `Modal` shows only its own pins: a `Pintiv.screen` name counts for a sheet only when
given while it's on top, else the sheet is keyed by the class name of the view controller on top
of it, and the name of the screen under it comes back once it's gone. The screenshot no longer
draws the masks of views an opaque, settled sheet wholly covers over the sheet; anything partly
covered, see-through or moving keeps its mask. No new public API.

**Offline, Send says "Saved" from the start.** With no connection when the person taps Send, the
dock shows the saved state at once ("Saved on your device. We'll send it when you're back
online.") and never "Sent" first. A send that gets no answer, or a server error once its retries are
spent, ends in the saved state, never in an error; a send that goes through still says "Sent".

**Saved feedback whose key is refused stops.** Feedback saved on the device is tried again only on
the host and with the project key it was saved with (as before). When that host refuses the key
(`401` `invalid_project_key`: revoked or rotated), it is now deleted after 4 tries, with
`submitFailed` sent once, instead of being tried until its 7 days run out.

**The kind of build on each feedback sent.** Each feedback sent (`POST /v1/submissions`, and
feedback saved offline when it is sent again) carries the kind of build in `X-Pintiv-Build`
(`debug`, `testflight`, `internal` or `store`), as App Review's routes and the Android SDK do.

**For pintiv's cross-platform packages.** pintiv's cross-platform packages, its Flutter package
included, build on additions in this release to the hook they share (`@_spi(PintivWrapper)`). It
isn't public API: don't call it from your app, and it may change in any release. Under one of
those packages, what the SDK covers and sends is as the README's "Masking" and "Privacy" sections
say: never text from the app. An app that uses the SDK directly, from Swift, isn't affected.

**In debug builds with the in-app stub,** `keepSent=1` also keeps the headers the last submission
and events batch went with (`User-Agent` and the SDK's `X-Pintiv-*` values, the other names only)
and answers the events batch as the server does. While the stub is on, the app's own network no
longer reaches the configured pintiv host: its usage counts' batches go to the stub, and its other
requests (a config refresh, the tour's config fetch, error reports) fail as offline.

**Size.** The SDK links 582,880 bytes more than 0.6.0 (3,726,850 to 4,309,730 bytes of the
SDK's code and data in a Release app, iOS simulator, arm64, Xcode 27.2). pintiv's size budget
approved 572,924 bytes for this release's changes: 415,688 for answers and trust while pinning
feedback (most of it the full emoji picker and its emoji data), 79,634 for nudge the pin, Continue
your comment and "Sounds like…", 40,537 for the team's replies and reactions on review pins, 25,095
for a presented sheet as its own screen, and 11,970 for the cross-platform packages' list-row pins
and tour anchors. The other 9,956 bytes (saved feedback whose key is refused, the kind of build on
each feedback sent and smaller fixes) are within the size check's 10,000-byte tolerance. pintiv's
size check now starts from this release's size.

**Tests.** Two of the SDK's timing-dependent unit tests wait on their conditions instead of fixed
delays, and the unit tests build in Release too (no change to the SDK's behavior).

## [0.6.0] - 2026-12-18

The hook pintiv's React Native and Capacitor packages build on, Sample feedback pins that stay on
their spots as the screenshot zooms and pans, the screen's corners per screen and per corner while
pinning feedback, and a text cursor that stays visible in dark mode. No new public API, permission,
Info.plist key or background mode, and no change to the privacy manifest; still iOS 15.1 or later. An
app that uses the SDK directly, from Swift, captures, sends and keeps exactly what 0.5.0 did.

**For pintiv's cross-platform packages.** pintiv's React Native package (`@pintiv/react-native`) and
Capacitor plugin (`@pintiv/capacitor`) build on a hook in this release (`@_spi(PintivWrapper)`). It
isn't public API: don't call it from your app, and it may change in any release. Under one of those
packages, what the SDK covers and sends changes as the README's "Masking" and "Privacy" sections
say: never text from the app.

**Sample feedback pins follow the screenshot.** With a sandbox key (`pk_test_`), Sample feedback's
pins stay on the spots they mark when the screenshot is fitted again (a rotation or a resize), zoomed
or panned, on every frame, and an open sample card follows its pin. Before, they stayed where the
screenshot had been. The pins now draw above the "Samples · sandbox key only" label, so none hides under it after a zoom.
Still drawn on the device only: nothing about the samples is saved or sent.

**The screen's corners while pinning feedback, per screen and per corner.** The border pintiv draws
around the screen while someone pins feedback follows the display's own corners, each corner on its
own, as the interface is turned (upside down included). Its table now has every iPhone with
rounded corners from iPhone X through iPhone 18 Pro Max and the two-screen iPhone Duo, and iPhone SE
(2nd and 3rd generation; square corners): every one of them in Xcode 27.2's simulators (iPhone Duo's
outer screen has 8 pt corners on the fold's side and 59 pt on the other, its inner screen 55 pt all
round). On iPhone 18 Pro and 18 Pro Max, the controls beside the
Dynamic Island sit against its narrower island (94.66 pt). A screen the table doesn't know keeps the
smallest radius of its kind, as before.

**The text cursor** in pintiv's fields (comment, reply, edit, sign-in) is the field's own text color,
in light and dark with any accent, instead of the accent, which could all but vanish in dark mode.

**Size.** The SDK links 71,288 bytes more than 0.5.0 (3,655,562 to 3,726,850 bytes of the SDK's code
and data in a Release app, iOS simulator, arm64, Xcode 27.2), within the 76,217 bytes pintiv's size
budget approved for this release's changes: 57,784 for the hook's masks and anchors and the packages'
headers, 11,847 for React Native's pin anchors, and 6,586 for the sample pins and the corners.
pintiv's size check now starts from this release's size.

**Tests.** The SDK's unit tests that failed on iOS 27.2 pass again (no change to the SDK's behavior).

## [0.5.0] - 2026-12-16

The public API tidied before 1.0 (every renamed name below with its replacement; the deprecated
ones still compile and work), pinned feedback and the thread as redesigned, App Review in tester builds
(the screens and taps it saves, and the team's review pins in pinned feedback), Sample feedback with a
sandbox key, password and one-time-code fields covered at every Screenshot privacy level, in web
pages too (with `Pintiv.prepareWebView(_:)` for closed shadow roots), "Where users may get stuck"
(counts only), saved feedback that doesn't get lost, and a size trim. No new permission, Info.plist
key or background mode; still iOS 15.1 or later. The privacy manifest changed: see the upgrade
notes below.

**A size trim.** The SDK links 192,805 bytes smaller than this release's code did before the trim (3,848,295 to
3,655,490 bytes of the SDK's code and data in a Release app, iOS simulator, arm64, Xcode 27.2), with
no change in behavior: the same screens, words, requests and events. Larger than 0.4.0 still, for
everything this release adds. pintiv's own checks now measure it on every change, against a size
budget each growth must be approved for, so it can't grow unnoticed.

**Web pages' password fields inside closed shadow roots.** A new public call,
`Pintiv.prepareWebView(_:)`: call it when you create a `WKWebView`, before it loads a page, and the
password and one-time-code fields its pages put in closed shadow roots are covered at Hide nothing
(and in web views you opted out) from the first load. It adds a small script to the web view's
`WKUserContentController` that runs at the start of each page, in the page's own world, keeps the
closed shadow roots the page makes and answers the SDK's question before each screenshot with
their fields' boxes; it changes nothing on the page and sends nothing. Without the call, the SDK
adds it when feedback first opens in a launch (pages loaded from then on have it), and again before
each screenshot when your app removed it (some web view wrappers do when their settings change). In a
page without it, any custom element with a box and no open shadow root now covers the whole web
view (a `div` with a closed shadow root still can't be seen there). Where the script can't be sure
(over 1,000 closed roots in a page, a declarative shadow root a script inserted, a visible frame
inside a closed root, a field in an animation, a custom element not defined yet), the whole web
view is covered. A form-associated custom element without an open shadow root still covers the whole web view. `webViewCoveredWhole`
has a new `reason`, `no_root_watch`: a page without the script held such a custom element, or a
same-origin frame without it sat in a page with it. A closed shadow root whose host is moved out of
the frame or page that made it (a hidden or removed frame included) covers the whole web view
(`frame`). No new
permission or Info.plist key; still iOS 15.1 or later.

**New names in the SDK's words.** With no connection, Send now says "Saved on your device. We'll
send it when you're back online." (it said "Saved. Sends when you're back online"), and the
chooser's Ideas board option is now "Explore ideas" (it was "Open your ideas board"; a title set in
the dashboard still replaces it). Build review is now called App Review in the README, the API
docs and the debug logs. Only words changed: no event, setting, header, route or folder was renamed
(`buildReviewCaptureSaved` and the other events, `reviewBuild`, `Application Support/pintiv/build-review`
stay as they were). Nothing moves on screen; the longer offline message may take one more line.

Sample feedback shows only on a screen where pinned feedback has nothing else to show: no numbered pins, no
review pins, none of the tester's own pins and no "Your team asked you to open" tip. Until this
screen's pins are known the samples wait; when pins arrive later the samples, their label and an
open sample card go and the pins show. `sandboxSamplesShown` counts once each time pinned feedback opens, only when the
samples actually show.

App Review in pinned feedback (tester builds only, never an App Store install, after feedback was opened
in the launch, while App Review is on, whether or not pins are on): pinned feedback also shows the
team's review pins set to Team and testers on this screen of this build, each a filled pin with
its author's initials; a tap opens its thread (the author's initials, name and Team label, the
testers' replies and the Reply field; no upvote, no reactions). The review pins are asked for with
`GET /v1/sdk/review-build/pins`, naming the screen and the build (`X-Pintiv-Platform`,
`X-Pintiv-App-Version`, `X-Pintiv-App-Build`), and a tester's reply goes like any pin reply (text
only), both with the identity token and sign-in session when there are any. When the team asked this build's
testers to open a screen, pinned feedback shows "Your team asked you to open <screen>" until "Got it",
which hides it for this build (kept in the app's user defaults, at most 20 builds; cleared by
`reset()`). New events: `buildReviewTeamPinOpened`, `buildReviewAskShown` and
`buildReviewAskDismissed`, also in pintiv's anonymous usage counts.

**Web pages' password fields, two more cases.** A page with a form-associated custom element (its
class's `formAssociated` is `true`, as a sign-in component's often is) that has no open shadow root
now has its whole web view covered, at every Screenshot privacy level, Hide nothing included: its
fields may be in a closed shadow root, which no script can see. A plain custom element doesn't do
this. A web view whose page's own scripts are off (`defaultWebpagePreferences.allowsContentJavaScript`
false) stays covered whole, as before: it can declare a closed shadow root in its HTML, which no
script can see. With the page's scripts on, a password field in such a declared closed root still
can't be found (see the README). A new public event, `PintivEvent.webViewCoveredWhole` (with
`reason`: `timeout`, `script_error`, `js_off`, `loading`, `zoom`, `frame` or `closed_root`), counts
each web view the feedback screenshot covered whole for one of those reasons, at most once per web
view per screenshot (moving, animating, a stale answer or a page too large aren't counted); it goes
to your `onEventWithProperties` and to pintiv's usage counts (unless `usageAnalytics` is off), never
with a URL or anything from the page. No new permission or Info.plist key; still iOS 15.1 or later.

App Review (formerly Build review): in tester builds (Debug, TestFlight, or `apiHost: .staging`;
never an App Store install), while the project's setting is on, the SDK saves each screen once
per build, always masked at least at Screenshot privacy's default level (Hide sensitive fields) whatever the project's
level says (secure, password, one-time code and card fields and your marked views always; web
views unless you opted them out), with the keyboard painted over, at most 1,600 pixels on its
longest edge, and the tap that led to the next screen, so the team can click through the
build in pintiv's web app. No new setup line: it starts after feedback was first opened in a
launch, when the project's settings say so for this build. pintiv's server is asked first and gets
an image only when it doesn't have that screen; at most one image a second, never while feedback
is open, never in Low Data Mode, never while `isEnabled` is false, never on excluded screens.
Screens that couldn't be sent wait in `Application Support/pintiv/build-review` (at most 20 or
10 MB, 7 days; deleted on `reset()`). The project's settings request now names the build
(`X-Pintiv-Build`, `X-Pintiv-App-Version`, `X-Pintiv-App-Build`). New events:
`buildReviewCaptureSaved` and `buildReviewCaptureSkipped` (`reason`), also in pintiv's anonymous
usage counts. See "App Review" in the README and "What the SDK keeps on the device".

**Where users may get stuck** (counts only): when the project's plan includes it (`GET /v1/sdk/config`'s
`stuckSignals`), the SDK counts per screen and app version the rage taps (3 or more taps within 1 s
within 40 pt), the taps with no response (on something that looks tappable, where nothing changes within 600 ms), and
the repeated backtracking between the same two screens (3 or more within 60 s), with the sessions
and the top elements (an accessibility identifier as `id:…`, or a view type), and sends them once
a day (`POST /v1/sdk/stuck-signals`), at most once. Never text, screenshots, recordings, positions
or user IDs. Only while `usageAnalytics` and `isEnabled` are on: turning either off deletes the
counts not sent. Nothing runs at launch; it starts with the look for saved feedback (3 s active), and
asks for the project's settings once a day in the background for it. No new public API, permission,
Info.plist key or background mode. See "Where users may get stuck" in the README.

Saved feedback that doesn't get lost or stuck, a `reset()` that keeps people apart without deleting
saved feedback (and does nothing when there is nothing to forget), and resends that leave Low Data Mode alone. No new permission, Info.plist key or background
mode; still iOS 15.1 or later.

The public API, tidied before 1.0: no generic names reach your app, settings are properties, and
there is one event hook. Every change below with its replacement. Code that uses only the
deprecated names still compiles (with a deprecation warning) and works as before; they go at 1.0.

Removed from the public API (package-only now; nothing replaces them, because apps get screenshots
through feedback, never from a capture call):

- `CaptureMode` (with `preferenceOrder` and `fallbackOrder`), `CaptureOptions`, `CaptureResult`
  (with `jpegData`, `width`, `height`, `bytes`, `mode`, `failedModes`, `windowCount`,
  `maskRects`, `mainThreadMilliseconds` and `totalMilliseconds`), `CaptureUnavailableReason` and
  `CaptureOutcome` (with `result`): generic names `import FeedbackUI` brought into your app. They are internal now,
  as `PintivCaptureMode`, `PintivCaptureOptions`, `PintivCaptureResult`,
  `PintivCaptureUnavailableReason` and `PintivCaptureOutcome`.
- `PintivCapture` (`capture(_:in:)`, `capture(_:in:completion:)`, `preferredScene()` and
  `defaultMode`).
- `MaskGeometry` (`outputScale(canvasSize:screenScale:maxLongEdge:)`,
  `pixelSize(canvasSize:scale:)`, `imageRect(forCanvasRect:scale:imagePixelSize:)` and
  `canvasRect(forWindowRect:windowFrameOnCanvas:)`).
- `PintivSettings` (its one member, `isCaptureEnabled`). To keep screenshots off a screen, list it in
  `Pintiv.excludedScreens`: feedback there opens text only. There is no app-wide switch in code any more.
  To turn screenshots off for a whole app, use App settings › Privacy in the dashboard.

pintiv's own sample apps reach capture through an unsupported SPI (`@_spi(PintivInternal)`
`PintivCaptureBench`), which an app must not use: it may change or go in any version.

Still public, unchanged: `import FeedbackUI`, and the masking API it re-exports from
`FeedbackCore` (`pintivMasked`, `pintivExcludedFromCapture` and `.pintivMask()`), now the only
public names in `FeedbackCore`.

Deprecated (still work in 0.x; removed at 1.0):

| Deprecated | Use instead |
| --- | --- |
| `Pintiv.setScreen(_:)` | `Pintiv.screen` (a `String?` property; reads back the name kept) |
| `Pintiv.excludeScreens(_:)` | `Pintiv.excludedScreens` (a `[String]` property; reads back the names kept, each once) |
| `Pintiv.setTheme(_:)` | `Pintiv.theme` (a `PintivTheme` property) |
| `Pintiv.setContext(_:)` | `Pintiv.context` (a `[String: String]` property; reads back the pairs kept) |
| `Pintiv.onEvent(_:)` | `Pintiv.onEventWithProperties(_:)`, the one event hook: the same events, with their properties |
| `PintivTour.show()` (`Pintiv.tour.show()`) | `PintivTour.resetPinModeTips()`: the same call, named for what it does (the tips show again the next time pinned feedback opens) |

New:

- Sample feedback: with a sandbox key (`pk_test_`) and before the app's
  first feedback sent with a sandbox key (the config's `sandboxSamples`), pinned feedback shows three sample pins tagged
  Sample, "Samples · sandbox key only" above the tab bar, and each sample's thread; after Send,
  a 🔥 and a sample reply from "{App name} team" land on the person's own feedback. On screen
  only: no sample, its thread, its 🔥 or its reply is saved or sent (the person's own comment is
  sent as any feedback is). New events `sandboxSamplesShown`, `sandboxSampleOpened`
  (`PintivEventProperties.sample`: 1 to 3) and `sandboxSampleReplyShown`, also in pintiv's
  anonymous usage counts (which sample, never its text; none with `usageAnalytics: false`).
- `Pintiv.screen`, `Pintiv.excludedScreens`, `Pintiv.theme` and `Pintiv.context` can be read, as
  `isEnabled` and `showsFloatingButton` can. They are what the deprecated methods set.
- `configure` trims spaces and line breaks around the project key. An app that passed a key with
  spaces around it starts with fresh local pintiv state after the upgrade (the key is the trimmed
  one now): its cached project settings and sign-in session, and feedback saved offline under the
  untrimmed key may not be sent (it expires at 7 days).
- A Release build configured with a sandbox key (`pk_test_…`) logs a warning once per launch
  (never the key): App Store builds take the project's live key. Debug builds log nothing.
- The docs now cover `PintivTheme.defaultPrimary` (pintiv's blue) and
  `PintivTheme.dynamic(light:dark:)` (a light and a dark `0xRRGGBB` value), both unchanged.
- The doc comments say what `configure` and `screen` do: `configure` starts sending the feedback
  saved offline earlier (when any wait) once the app has been active 3 seconds or feedback opens,
  and the screen's name is sent with the feedback as its screen ID.
- **Pinned feedback's top.** × top left leaves pinned feedback and the filter button sits top right in the same
  style. The Done bar after a Send is gone: × closes, and the toast reads "Sent. Tap anywhere for
  another."
- **The pins are there when pinned feedback opens** (with the project's pins on for the person): your own
  show "Y" (VoiceOver: "Your pin N: …"), others' keep their numbers, and a pin you just sent shows
  "Y" too. While you write a comment, others' pins and the filter button stay on screen and move
  with it; the pins don't open threads under the field, and the filter button waits until the
  comment is sent or closed.
- **The dropped pin has a white center.** The pin you drop (and its magnifier's copy and the pin
  on the screenshot's preview) sits on a white backing with a 2 pt white edge, so it shows on any
  screen.
- **The filters follow the web's.** Show (All or Mine), App version, When, Status and Type, Reset
  and "Show N pins", with the same defaults; ticking both types is no type filter, statuses the
  project no longer has are dropped (12 at most), up to 20 versions are picked (1 to 64
  characters, no comma), and a picked version the list lacks still shows as a row. The filter
  button's badge counts the filters that differ from the defaults; VoiceOver reads "Filters" (with
  the count). Adds `pinsFiltersOpened`; `pinsFiltersApplied` also says which filters differ
  (`filters` in `onEventWithProperties`; yes or no for each in pintiv's usage counts, never a value).
- **The comment field** has a grab handle on top, then Screenshot, Images (up to 3), Draw and
  Updates above the text, each an icon with its word. The ⋯ type menu is gone: the feedback's type
  stays at its default.
- **The hint pill shows with pins on too:** "Tap anywhere to leave feedback" shows until a pin
  drops, drawn under the pins (a pin in its band stays in sight), and makes way for an open thread
  and the archive toast.
- **Draw from the field.** Draw puts the keyboard down and opens the tools: the color button first
  (no ×), then arrow, box, pen, highlight, hide and undo, with Done beside the bar; Done goes back
  to the field with the keyboard, and the drawing goes with the screenshot. The pencil in pinned feedback
  and the tools' × and Next are gone. Others' pins step aside while drawing. `toolboxOpened` and
  `toolboxClosed` now count Draw and Done.
- **Drawing colors.** The color button shows the color in use; tapping it offers red, orange,
  yellow, green, blue, black and white, and "Custom color…" (iOS's color picker). The last color
  stays picked while the app runs. Until the server takes more colors, each mark is sent as the
  nearest of red, yellow, blue and white (the phone shows the real color).
- **Swipe the field down to drop the pin somewhere else.** The keyboard and field slide away, the
  unsent pin lifts off and pinned feedback shows "Tap where it's wrong. Your text is kept."; the next tap
  drops the pin there and the field comes back with the same text, images and drawing. When the
  spot is under the keyboard, the frozen screen slides up so the pin stays above the field. The
  handle does the same (VoiceOver: "Close the comment, keep the text"). Adds `pinRedropped`
  (`via`: `swipe_down`), sent instead of a second `pinPlaced`.
- **The hints** read "1. Navigate to the screen you want / 2. Then tap this icon to drop feedback"
  (after a drag, "1. Scroll or go to the screen you want / …"), in a bubble wide enough that
  neither line wraps.
- **The thread's upvote box.** The upvote is its own box at the right of the feedback (a chevron
  over the count), yours outlined in the brand color; VoiceOver reads "Upvote, N" or "Remove your
  upvote, N". 👍 is no longer a chip on the feedback; 👍 in its reactions still upvotes.
  `pinUpvoted` and `pinUnupvoted` now carry `from` (`box` or `picker`), in My feedback's thread
  too, and an upvote no longer also sends `reactionAdded` or `reactionRemoved`.
- **Reactions under the text.** On the feedback and on each reply, reactions start under the text,
  lined up with it, in a row that wraps; a message with none shows the add-reaction icon at the end
  of its first line. Replies take reactions now (needs a pintiv server with the reply reaction
  routes); `reactionAdded` and `reactionRemoved` say what was reacted to (`target` in `onEventWithProperties`:
  `feedback`, `reply` or `team_reply`; `on` in pintiv's usage counts).
- **Edit your own feedback.** The thread's ⋯ on it is Edit, Archive, Delete. Edit turns the text
  into a field (cursor at the end, the keyboard up) with Cancel and Save, and shows until the team
  replies. If the team acted meanwhile (a reply, or a status the thread doesn't show), Save keeps
  the text and says "The team has replied, so this can't be edited now.", and Edit leaves the menu.
  `commentEdited` is now sent.
- **Archive your own feedback.** The thread's ⋯ on the person's own feedback has Archive (when the
  project's My feedback is on: without it, Archive is left out, as nothing could restore it): it hides
  the feedback for them only (their pin leaves their screen; others still see it), with Undo for 5
  seconds, and My feedback ends with "Archived (n) ›", where Restore puts it back. Adds the events
  `feedbackArchived` and `feedbackRestored` (with `from`), in pintiv's usage counts too; the toast's
  Undo is sent with `from=toast`. Needs a pintiv server with the archive routes.
- **Delete your own feedback and replies.** Last in the menu, Delete (after a confirmation) takes the
  feedback, its pin and its thread away for everyone, before or after a team reply; the person's
  own replies get ⋯ › Delete while no team reply follows them (if the server still refuses, "The
  team has replied, so this can't be changed now." shows under the reply and its ⋯ goes).
  `commentDeleted` is now sent.
- **Screenshot privacy.** Screenshots follow the app's setting in pintiv's dashboard (App
  settings › Privacy › Screenshot privacy), picked up the next time feedback opens, with no app
  update and no code: passwords, card details and what your app marks private (the default), only
  passwords and card details (`pintivMasked` and `.pintivMask()` are ignored), or nothing. An older
  server, or a value this version doesn't know, keeps the default. The level goes with the
  screenshot for pintiv's counts (`screenshotHiding`); it isn't stored.
- **Password and one-time-code fields are always covered.** At every Screenshot privacy level,
  Hide nothing included, secure text fields (`isSecureTextEntry`, SwiftUI's `SecureField`) and
  fields whose `textContentType` is `.password`, `.newPassword` or `.oneTimeCode` are covered on
  the device before the screenshot leaves capture: the feedback's screenshot, pinned feedback and the
  screenshot feedback prompt's thumbnail. At Hide nothing nothing else is covered (card fields, what your
  app marks private and the rest of web views show), and the level sent stays `none`. `pintivMasked = false`
  doesn't unmask them.
- **Web pages' password and one-time-code fields are covered too.** At every Screenshot privacy
  level, Hide nothing included, the SDK asks each web view it doesn't cover whole (every one at
  Hide nothing; one you opted out at the other levels) for its `input type="password"` fields and
  the inputs whose `autocomplete` holds `current-password`, `new-password` or `one-time-code`, in
  the page and its same-origin frames, and covers them like native fields, in the feedback's
  screenshot, pinned feedback and the screenshot feedback prompt's thumbnail. When it can't be sure (no answer
  within about 150 ms, the script fails, JavaScript off, the page loading, a frame from another
  origin, the web view scrolling or moving) it covers the whole web view for that screenshot. The
  script runs in a content world of its own and changes nothing on the page; the levels that
  already cover whole web views don't change.
- **More fields are masked.** Text inputs whose `textContentType` is a password, a new password, a
  one-time code or a card's number, security code, expiration, type or cardholder name are now
  masked like secure fields, so a password shown with a "show password" button stays hidden.
  SwiftUI's `.privacySensitive()` isn't seen; use `.pintivMask()`.
- At Hide nothing, feedback saved offline, or feedback being sent while its send is under way, keeps its
  screenshot (only password and one-time-code fields masked) on the device until it sends.

Upgrade notes:

- `configure(projectKey:apiHost:haptics:usageAnalytics:diagnostics:)` now takes `Bool?` for
  `haptics`, `usageAnalytics` and `diagnostics`, `nil` by default. Calls that pass `true` or `false`
  compile unchanged and set it. Leaving one out keeps what an earlier `configure` in this launch
  said (on until one said `false`), so a second `configure` never turns an opt-out back on.
- `Pintiv.reset()` no longer deletes saved feedback or its hashing key. Each item keeps the identity
  and install ID it was saved under and still sends as its sender: an anonymous one anonymously
  (with its own install ID), an identified one when that user is identified again (or it is
  deleted at 7 days with `userChanged`), a session one with that person's session or signed out
  of pintiv. None is listed to the next person, in My feedback or anywhere else. A send under way
  when `reset()` runs, or a comment still in its Undo seconds, keeps its feedback as saved feedback
  of its sender. `reset()` also forgets every other host's install ID (a host used again gets a
  new one), and signing out of pintiv keeps saved feedback too. To withdraw consent, set
  `isEnabled = false`.
- `Pintiv.reset()` does nothing when nothing was set since the last `reset()` (no identity token,
  no non-empty context, no pintiv sign-in session) and this install sent or saved no feedback
  since then (feedback sent, a pin reply, a reaction, an upvote or a draft started counts), in this
  launch or an earlier one, and feedback isn't open, as for a signed-out app calling it at every launch. Otherwise it separates in full,
  as before: a new install ID, identity, context and session cleared, the draft dropped and
  feedback closed, My feedback cleared and the tour started over. An app with its own accounts
  needn't identify users for this: sending feedback is enough. One bool,
  `dev.pintiv.resetClean`, is kept in the app's UserDefaults for this. The first `reset()` on an
  install (or after upgrading) always separates in full.
- **The privacy manifest changed:** Device ID now has the purposes App Functionality and Analytics
  (the usage counts carry the install ID as `X-Install-Id`), and it declares a second
  required-reason API, the system boot time (`35F9.1`, `CACurrentMediaTime`, to time durations on
  the device; only durations leave it). In App Store Connect, add Analytics to **Device ID**
  (unless the app passes `usageAnalytics: false`). It also declares **Photos or Videos**, linked
  to the user, for App Functionality, not used for tracking: the images a person attaches to a
  comment or a reply (up to 3, from the system's photo picker). In App Store Connect, answer Photos
  or Videos the same way.
- Saved feedback no longer forces `completeUntilFirstUserAuthentication` file protection: it takes
  the app's default data protection (its Data Protection entitlement, or iOS's default). With a
  stricter default (`complete`), it can't be read while the device is locked and waits until it
  is unlocked.

Fixed:

- Opening the thread's ⋯ menu, or anything in it, no longer brings the keyboard up.
- On iOS 26, a pin dropped near the top or bottom edge of a table, collection or scroll view points
  at the content under it, never at UIKit's scroll edge effect (the blur along the visible edges).
- No feedback is lost mid-upload: Send writes it to the outbox just before the upload starts,
  exactly as sent, and removes it once the send ends without needing it (sent, refused or
  cancelled). It is written only when it fits beside the feedback already waiting (it never deletes
  other saved feedback for room); otherwise it goes from memory as before. While it is being sent, it isn't
  listed in My feedback, can't be discarded and no resend sends it. If the app ends mid-upload, a
  later resend sends it under the same `Idempotency-Key`. The send holds iOS background time
  (`beginBackgroundTask`) from when the upload starts until it ends.
- Saved feedback no longer gets stuck when the identity or session changes. Feedback made with no
  identity token is sent anonymously even if someone is identified now (it still isn't listed in
  their My feedback). Feedback made in a pintiv sign-in session is sent with the current session
  when it is that session or a newer one of the same person, otherwise signed out of pintiv (never
  with another person's session); before, it waited forever. Feedback made by an identified user
  waits for that user (`identify(token:)` of the same user now sends it).
- The backoff of saved feedback that failed (30 seconds, doubling to an hour, after a `5xx`, `408`,
  `401` or `429`) is kept in its file, so it holds across launches. Before, it was in
  memory only, and failing feedback was sent again at every launch.

Changed:

- **No sending at launch.** `configure` no longer looks at the folder of feedback saved offline or
  sends it: it only starts a 3-second wait. Saved feedback is looked for once the app has been
  active for 3 seconds (after each launch and each return to the foreground; going to the
  background before then drops the wait) or when feedback opens, whichever comes first, so it
  never competes with the app's own launch work. The network coming back, Low Data Mode ending, an
  `identify` and `isEnabled` turned on again send it only after that first look. The person's
  own Send is never delayed. The Android SDK does the same.
- A `429`, `5xx` or `408` at Send is no longer told as offline: the feedback is kept and tried again
  later, and the pill says "Saved. Sends in a little while." After a `429` it
  isn't tried before the server's `Retry-After` (30 seconds to an hour).
- The fallback author names, used when an older server sends no name, read "App user" and
  "Another app user" (were "A tester" and "Another tester").
- `PintivEvent` adds `pinsFiltersOpened` and `pinRedropped`, and `PintivEventProperties` adds
  `filters` and `target`: a `switch` over `PintivEvent` needs its `default` case, as before.
- The "Saved…" and "sent" pills now sit above the Undo toast, and a pill goes
  when a new Undo toast comes up under it, so they never overlap.
- Resends of saved feedback, the usage counts (`POST /v1/sdk/events`) and the error reports
  (`POST /v1/sdk/diagnostics`) never use a network in Low Data Mode; the person's own Send does.
  Saved feedback goes when the network leaves Low Data Mode or at the next trigger.
- `isEnabled = false` stops saved feedback uploading: no resend runs, and one under way stops before
  its next item. Turning it on again sends what waits.
- `savedReportExpired`'s `reason` adds `unreadable` (saved feedback deleted unread: it can't be
  decoded, its name is one the SDK never makes, or its screenshot or an image is missing or the
  wrong size; a missing screenshot at resend was `refused` before) and `userChanged` (feedback made
  by an identified user still waiting for that user at 7 days; it was `age` before). The reasons
  are now `age`, `limit`, `signOut`, `hostChange`, `refused`, `unreadable` and `userChanged`.
- Saved feedback carries a format `version` (2); older items without it are read as version 1.
- Two `configure` calls at the same time agree on whether the project changed (they run one at a
  time).

## [0.4.0] - 2026-12-10

One call for every Send feedback button, commenting on pins (the dock on the keyboard, threads and
images), the names of people your app signs in, Updates to their email, and a safety net for
pintiv's own errors. No new permission, Info.plist key or background mode; still iOS 15.1 or later.

Upgrade notes:

- **Error reports are on by default.**
  `configure(projectKey:apiHost:haptics:usageAnalytics:diagnostics:)` has the new `diagnostics`
  parameter, `true` by default, so existing calls compile unchanged and send pintiv one report per
  error of pintiv's own per launch. Pass `diagnostics: false` to send none; the safety net stays
  on either way.
- **The privacy manifest has a new entry:** Other Diagnostic Data, not linked to the user, not used
  for tracking, for App Functionality (the error reports). Xcode's privacy report picks it up.
- **App Store Connect:** an app whose App Privacy answers already cover 0.3.1 changes nothing for
  the error reports. The diagnostic data sent with feedback (device model, OS version, locale, app
  version) is linked, so the one answer for **Other Diagnostic Data** stays **linked**, for **App
  Functionality**, not used for tracking ("Privacy manifest" in the README has the facts; the
  answers are the app's call). An app that puts a `name` or an `email` in the identity token
  answers **Name** and **Email Address** as collected, linked to the user, for App Functionality.
- A `switch` over `PintivEvent` with no `default` no longer compiles (new cases); give it a
  `default`.
- SwiftUI apps: call `Pintiv.setScreen(_:)` on each screen, so pins on screens that share a hosting
  controller don't mix.

New:

- Send feedback buttons: `Pintiv.feedback(from:placement:)` is the one call for every Send feedback
  button, and pintiv's dashboard (Settings › General › Send feedback buttons) decides what each
  does, with no app update. "Where are your buttons?": on the screens people comment on (the pin
  drops on the screen they're on, right away) or in a menu, tab bar or settings (pintiv's pin
  follows them to the screen they want); "Ask first": a short sheet before pointing. A button named
  with `placement:` (1 to 40 letters, digits, `_`, `-` or `.`) can be set apart from the default;
  the open's own settings request names it (`X-Pintiv-Placement`), never an extra request. SwiftUI:
  `.pintivFeedbackButton(placement:)`. With an older pintiv server, buttons follow the project's
  older "Send feedback button" setting, as `open()` did.
- Commenting: in pin mode the keyboard opens with the dock (Screenshot, Images, Draw, Updates) and
  a one-line field with Send; a "Sent" toast with Undo; up to 3 images per comment or reply from the
  system photo picker (no photo-library permission; shrunk and re-encoded without metadata);
  threads with reactions and replies under the pin; removing the screenshot asks first.
- Pins show only in pin mode (never while people use the app).
- pintiv's own errors stay inside pintiv: every `Pintiv` call, the floating button, the SwiftUI
  modifiers, shake, the screenshot prompt and every touch and VoiceOver action on pintiv's own screens catch a thrown
  Swift error or an Objective-C exception. After one, what pintiv shows closes and the floating
  button hides (and opens do nothing) until the next launch. Unless the app passes
  `configure(..., diagnostics: false)`, pintiv is told once per error (its type, part and place) per launch
  (`POST /v1/sdk/diagnostics`: the SDK and iOS versions, the error's type and the part of pintiv,
  with the project key alone; never retried or stored). The privacy manifest declares Other
  Diagnostic Data, not linked to the user, for App Functionality.
- Branding: pintiv's screens follow the project's Branding settings, set in the dashboard, with
  nothing to change in the app: the theme (light or dark, whatever the phone or the app uses, or
  match the app, the default) and an accent color for each theme in place of pintiv's blue (pins,
  the floating button, primary buttons, links, selection, the drawing tools, the dock, the Sent
  bar and threads). Text on the accent is white or near-black, whichever reads better. It never touches the
  app's own screens; changes show the next time feedback opens (the SDK keeps the last theme and colors, project settings, never personal data, so the floating button is on brand from launch; a fresh config replaces them and `Pintiv.reset()` clears them).
  A Branding accent color wins over
  `setTheme`'s `primary`.
- The first comment's tip reads "Drag the pin to move it." (the dock has no sheet to pull down).
- The sheet's rows read "Point at the app" and "Open your ideas board" (were "Point out something"
  and "Explore ideas"), as in the dashboard's card. Same actions and events.
- People your app signs in (`identify(token:)`): threads show each author's name as pintiv's server
  gives it ("Sam R.", with a round initial; "A tester", "You" and the team as before), and with an
  `email` in the token, Updates starts on with no pintiv sign-in: a tap shows "Updates go to
  <email>"; a tap on that turns them off for this feedback (the switch shows plain "Updates"), and
  a tap on the switch turns them back on. The config request carries the identity token for this;
  `reset()` forgets it. New events `updatesPopoverShown` and `updatesToggled` (`on`, `via`: `app`
  or `pintiv`), also in pintiv's own usage counts.

Changed:

- `open()` is `feedback()` with no button and no name: the dashboard's default decides.
- `pinHere(from:)` and `pointOut(from:)` are fixed: they keep their behavior whatever the dashboard
  says (use `feedback` to let it decide). Not deprecated.
- The floating button and shake point at the screen the person is on and never ask first (with an
  older pintiv server, they follow the project's older setting, as before).
- `PintivEventProperties` has `placementNamed` (on `opened`, `chooserShown` and `pickScreenShown`:
  whether the open came from a named button; never the name) and the commenting events'
  properties. `PintivEvent` has the commenting events, so a `switch` over it with no `default` no
  longer compiles.
- The anonymous usage counts' `entry` can be `placement` (a named button; never its name).
- SwiftUI apps should call `setScreen` on each screen: without it, every screen in one hosting
  controller shares the view controller's class name, so their pins mix.

## [0.3.1] - 2026-12-09

Offline reports, fresh project settings on every open, and anonymous usage counts. No new
permission, Info.plist key or background mode; still iOS 15.1 or later.

- Offline reports: with no connection, Send saves the report (its screenshot already masked) on
  the device and shows "Saved. Sends when you're back online."; while the comment sheet is open
  offline, a note above Send says so. Saved reports send themselves, oldest first, when the
  connection comes back, when the app comes to the foreground, at `configure` and when feedback
  opens, even after the app was quit, and only for the same user; "2 saved reports sent" confirms
  it. My feedback lists them under "Waiting to send", with Discard. At most 10 reports or 50 MB,
  each kept 7 days at most. See "What the SDK keeps on the device" in the README.
- Fresh settings: `open()`, `pointOut(from:)`, `pinHere(from:)`, shake and the screenshot prompt ask
  for the project's settings on every open and wait up to 600 ms for them, so a change made in the
  dashboard shows the next time feedback opens (3 seconds the first time, as before). Coming back to
  the foreground, once something asked feedback to open in this launch, the app asks again when its
  settings are a minute old or more.
- Anonymous usage counts: the SDK sends pintiv counts of its own feedback flow (the events
  `onEvent` gets, how long each step took and where feedback was left), with the random install
  ID, and never text, screenshots, screen names or user IDs. `configure` takes
  `usageAnalytics: false` to send none. The privacy manifest declares them as Product Interaction
  for Analytics, not linked to the user and not used for tracking.

Changed:

- "Go to the screen"'s scroll hint now says "Scroll or go to the part you want".
- `configure(projectKey:apiHost:haptics:usageAnalytics:)` has the new `usageAnalytics` parameter
  (`true` by default), so existing calls compile unchanged.
- `Pintiv.reset()` also deletes the reports saved offline.
- A Send that finds no connection fires `reportSavedOffline` instead of `submitFailed`. A saved
  report fires `savedReportSent` when it goes (not `submitted`), and `submitFailed` if pintiv
  refuses it later.
- `PintivEvent` has new cases, so a `switch` over it with no `default` no longer compiles. Nothing
  is deprecated or removed.

New events, counts only: `reportSavedOffline`, `savedReportSent`, `savedReportDiscarded` and
`savedReportExpired`. `PintivEventProperties` adds `waitSeconds` (how long a sent report waited)
and `reason` (why a saved report was deleted unsent: `age`, `limit`, `signOut`, `hostChange` or
`refused`).

## [0.3.0] - 2026-12-08

Pins on the screen, drawing, similar feedback, My feedback, new ways to open feedback, an intro
tour and haptics. Each feature follows the project's In-app features settings in the pintiv
dashboard; new projects start with drawing, My feedback and the screenshot prompt on. Still iOS
15.1 or later, with no new permission or Info.plist key.

- Pins: pin mode shows the pins already left on the screen (named with `setScreen(_:)`), with a
  ‹ n of N › stepper. Tapping a pin opens its thread: the comment, its status, upvotes and
  replies. A dropped pin remembers the view it points at (its accessibility identifier or its
  place in the view tree, never its text), so it stays on it as the screen scrolls.
- Edge markers ("↑ 2 above", "↓ 1 below") lead to pins scrolled off screen, and Filters narrows
  them: Show (All or Mine), app version, when, status and type.
- Drawing tools in pin mode: arrow, box, pen, highlight and hide, in four colors, with undo. Hide
  is painted black into the screenshot on the device.
- Similar feedback: from 12 characters, the comment sheet shows up to 3 similar items from the
  same screen, which the person can upvote instead of sending.
- My feedback, in the chooser ("Let them choose"): the person's own feedback, with its status,
  the team's replies (a badge for new ones) and "Fixed in" a version.
- The screenshot prompt: after a system screenshot, a banner offers to send feedback for 6
  seconds, with pintiv's own masked capture (Photos is never read).
- Shake to report: shaking the device opens feedback (no motion permission).
- `Pintiv.pointOut(from:)` opens "Go to the screen" straight away, its pin flying from the app's
  button; `Pintiv.pinHere(from:)` opens pin mode on the current screen. Both follow `open()`'s
  rules, and do what `open()` does when the project has pins off.
- "Go to the screen"'s pintiv pin can be dragged to either side, and stays until its ✕: it comes
  back after each send. While it waits, `open()` and `pinHere()` act as a tap on it.
- The comment sheet lowers to a bar (drag its handle down) to show the whole screen and move the
  pin, and asks before discarding a typed comment.
- Drag to scroll: in pin mode, a drag before the pin drops hands the screen back so the person
  can scroll first, then tap the pin.
- The intro tour: a few tips, once per install, where to find Send feedback in the app and how
  pin mode works. `Pintiv.tour.anchor(_:)` (UIKit) or `.pintivTourAnchor()` (SwiftUI) points the
  first tip at the app's own Send feedback button; `Pintiv.tour.show()` shows the pin mode tips
  again. The project's settings can turn the tour off.
- Haptics at a few moments (a pin dropping, feedback sent, …), following the system's setting:
  `configure(projectKey:apiHost:haptics:)` takes `haptics: false` to turn them off.
- "Powered by pintiv" under the chooser, the comment sheet and My feedback, unless the project
  turns it off.

Changed:

- "Go to the screen" no longer ends after 10 minutes without a tap: only its ✕ ends it, and
  `pickScreenCancelled` now fires only then.
- `Pintiv.reset()` also clears My feedback and starts the intro tour over.
- `PintivEvent` has new cases, so a `switch` over it with no `default` no longer compiles. Nothing
  is deprecated or removed.

New events, counts only: `pickScreenHintShown`, `launcherMoved`, `pinsShown`, `pinOpened`,
`pinsStepped`, `pinUpvoted`, `pinUnupvoted`, `pinReplySent`, `pinsScopeChanged`,
`pinsFiltersApplied`, `toolboxOpened`, `toolboxClosed`, `drawToolUsed`, `drawUndone`,
`similarShown`, `similarUpvoted`, `myFeedbackOpened`, `myFeedbackItemOpened`,
`screenshotPromptShown`, `screenshotPromptAccepted`, `screenshotPromptDismissed`, `shakeOpened`,
`poweredByTapped`, `composerLowered`, `composerRestored`, `pinMovedBeforeSend`,
`feedbackDiscardAsked`, `feedbackDiscarded`, `pinModeLeftToScroll`, `tourTipShown`, `tourTipDone`
and `tourSkipped`. `Pintiv.onEventWithProperties(_:)` gets each event with its
`PintivEventProperties` (counts and short labels, such as `entry`: how feedback opened);
`onEvent(_:)` is unchanged.

## [0.2.0] - 2026-12-06

The feedback chooser, driven by the project's settings: no new API, and no change in the app.

- `Pintiv.open()` follows the dashboard's "Send feedback button" setting. "Point at the screen"
  (the default) opens feedback mode on the current screen, as before. "Let them choose" shows a
  sheet first: point out something in the app, or explore the project's ideas board.
- Point out something: pintiv's pin and a hint float over the app, which stays usable, so the
  person can go to the screen they mean and tap the pin there. ✕, or 10 minutes without a tap,
  removes it.
- The ideas board opens in a Safari view (`SFSafariViewController`), with nothing added by pintiv:
  no parameters, cookies or data.
- New events, counts only: `chooserShown`, `chooserCaptureChosen`, `chooserLinkOpened`,
  `chooserDismissed`, `pickScreenShown` and `pickScreenCancelled`.
- The floating button hides while the chooser, the Safari view or the pin is on screen.
- Feedback mode keeps the screenshot's true colors under a light pintiv tint (instead of the
  dim), with a pintiv border around the screen, both from the project's settings and never in the
  sent image; `PintivTheme.screenshotDim` applies when the settings give no valid tint.
- The status bar hides in feedback mode; × and "No screenshot" move into its strip (below the
  camera cutout when it leaves too little room). The controls fade while a finger is down. An
  app whose Info.plist sets `UIViewControllerBasedStatusBarAppearance` to NO keeps its status bar,
  and the controls stay below it.
- A magnifier shows the spot under the pin at 1.6× while the pin is dragged.

## [0.1.0] - 2026-12-06

The first public release.

- `Pintiv.configure(projectKey:apiHost:)`, with `.production` and `.staging` hosts.
- Feedback with a masked screenshot and a pin, or text only: `Pintiv.open()` and the optional
  floating button.
- Masking: secure text inputs and web views by default, `pintivMasked` (UIKit) and
  `.pintivMask()` (SwiftUI), windows left out with `pintivExcludedFromCapture`, and excluded
  screens.
- Identity tokens (`identify(token:)`), context (`setContext(_:)`), `reset()`, themes and events.
- Sign-in for updates on feedback: email codes, and Google and Apple through the app's URL scheme.
- A privacy manifest (`PrivacyInfo.xcprivacy`).
- iOS 15.1 or later; Swift Package Manager; Apache License 2.0.
