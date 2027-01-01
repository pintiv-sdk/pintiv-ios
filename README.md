# pintiv iOS SDK

pintiv lets the people who use your app send visual feedback: they tap "Send feedback", drop a pin
on a screenshot of the app (with private views masked) and write a comment. pintiv delivers it to
your team. With the project's Feedback experience features on, they also see and upvote what others pinned on
the same screen, draw on the screenshot, find similar feedback, and follow their own feedback and
the team's replies.

- iOS 15.1 or later, Swift tools 5.9 (Xcode 26.2 or later).
- Swift Package Manager, from source. No third-party dependencies: the SDK is built from its own
  Swift targets and one small Objective-C target, with Apple's frameworks only.
- Licensed under the [Apache License 2.0](LICENSE).

## Install

The package's URL is `https://github.com/pintiv-sdk/pintiv-ios`. Its product is **Pintiv**; the
module to import is **FeedbackUI**.

### In Xcode

1. **File › Add Package Dependencies…**, and enter `https://github.com/pintiv-sdk/pintiv-ios`.
2. Pick the dependency rule **Up to Next Minor Version** from `0.10.0` (see "Versions" below).
3. Add the **Pintiv** library to your app target.

### In a Package.swift

```swift
dependencies: [
    .package(url: "https://github.com/pintiv-sdk/pintiv-ios", .upToNextMinor(from: "0.10.0")),
],
targets: [
    .target(
        name: "ExampleApp",
        dependencies: [.product(name: "Pintiv", package: "pintiv-ios")]
    ),
]
```

The app target's deployment target must be iOS 15.1 or later.

### Versions

Releases are tagged with [Semantic Versioning](https://semver.org) (`0.10.0`, `0.10.1`, …). Before
1.0.0 a minor release (`0.10.0`) may change the public API, so depend on **Up to Next Minor
Version** (`.upToNextMinor(from:)`): you get patch releases, which never remove or change existing
API (new `PintivEvent` cases can come in any release, so give a `switch` a `default`). From
1.0.0, use **Up to Next Major Version**. Each release's changes are in [CHANGELOG.md](CHANGELOG.md).

## Quick start

```swift
import FeedbackUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Pintiv.configure(projectKey: "pk_test_...")   // light, safe at launch (see "Configure")
        return true
    }
}
```

Then open feedback from your own button, or turn on pintiv's floating button:

```swift
Pintiv.open()                       // from a "Send feedback" button or menu item
Pintiv.showsFloatingButton = true   // or pintiv's own button (off by default)
```

One import, `import FeedbackUI`, gives the whole public API: `Pintiv` and its types, and the
masking API (`pintivMasked`, `pintivExcludedFromCapture`, `.pintivMask()`), which it re-exports from
`FeedbackCore`. Every public name starts with `Pintiv` or `pintiv`, so none clashes with your app's
own. Settings are properties (`isEnabled`, `showsFloatingButton`, `screen`, `excludedScreens`,
`theme`, `context`) and actions are methods. Every member of `Pintiv` can be called from any thread,
never throws and never crashes your app: a failure is dropped (debug builds log it).

## Configure

`Pintiv.configure(projectKey:apiHost:haptics:usageAnalytics:diagnostics:)` stores the key, the host,
the haptics choice, the usage-counts choice and the error-reports choice, and sets up a few light things: a listener for system
screenshots, a hook that notices a shake (your app's own shake handling runs first), the intro
tour's visit count, read and saved off the main thread, and a 3-second timer before the folder of
feedback saved offline is looked at (see "Offline feedback"). `configure` captures nothing, reads no saved
feedback and sends no request, so it is safe to call at launch. Before anyone opens feedback, a request can come only from the intro
tour's settings fetch (see "Intro tour"), from a shake or system screenshot (one that may open
feedback asks for the project's settings, within the bounds under "Open feedback"), from `reset()`
when someone is signed in (it asks pintiv to end the session), from feedback saved offline earlier,
and from the anonymous counts of what pintiv showed or did (a tour tip, the screenshot feedback prompt, saved
feedback sent or deleted; see "What pintiv counts"). A capture can come only from the screenshot
feedback prompt, whose thumbnail is a small masked capture kept in memory and never sent.

A new pintiv project gets a sandbox key (`pk_test_...`) at once. Use it while you integrate;
screenshots sent with a sandbox key are deleted after 7 days. Use the project's live key in
App Store builds: a Release build configured with a sandbox key logs a warning once per launch
(never the key). `configure` trims spaces and line breaks around the key.

`apiHost` is a `PintivAPIHost`, an enum with two values; no other host can be set:

| `apiHost` | Host | For |
| --- | --- | --- |
| `.production` (the default) | `https://api.pintiv.com` | App Store builds |
| `.staging` | `https://staging.api.pintiv.com` | Internal and TestFlight builds |

Each host has its own projects and keys: pass the key of a project on the host you pick. Both
values work the same in Debug and Release builds. `Pintiv.apiHost` reads back the host in use.

To pick the host by build configuration, give your internal configuration a Swift flag:

1. Duplicate the Release configuration (Project › Info › Configurations), for example as
   `Internal`, and archive TestFlight builds with a scheme that uses it.
2. In the app target's Build Settings, add `PINTIV_STAGING` to **Active Compilation Conditions**
   for `Internal` only (or, in its `.xcconfig`,
   `SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) PINTIV_STAGING`).
3. Branch on it:

```swift
#if PINTIV_STAGING
Pintiv.configure(projectKey: stagingProjectKey, apiHost: .staging)
#else
Pintiv.configure(projectKey: productionProjectKey)   // apiHost: .production
#endif
```

The install ID is kept per host, and sign-in sessions per host and project. Switching hosts closes
an open feedback sheet and drops the old host's draft and cached settings.

`haptics`, `usageAnalytics` and `diagnostics` are each a `Bool?`, `nil` by default. Passing `true`
or `false` sets it. Leaving one out keeps what an earlier `configure` in this launch said (on until
one said `false`), so a second `configure` never turns an opt-out back on.

`haptics` is on by default: pintiv plays a few haptics (a pin dropping or landing, a step
between pins, feedback sent or failed, a drawing tool chosen, undo), and iOS plays them only when
the device and the system's haptics setting allow. Pass `haptics: false` to turn them all off.

`usageAnalytics` is on by default: the SDK sends pintiv anonymous counts of its feedback flow
(see "What pintiv counts" under Privacy). Pass `usageAnalytics: false` to send none.

`diagnostics` is on by default: when pintiv hits an error of its own, it tells pintiv (see
"When pintiv itself hits an error" under Privacy). Pass `diagnostics: false` to send none.

### When pintiv itself hits an error

pintiv never breaks your app over an error of its own. Every `Pintiv` call, the floating button,
the `.pintivFeedbackButton` and `.pintivTourAnchor` modifiers, shake, the screenshot feedback prompt and
every touch and VoiceOver action on pintiv's own screens run inside a guard: a Swift error thrown there, or an
Objective-C exception raised there (by UIKit or by pintiv), is caught inside pintiv and never
reaches your code. After one, until the app is launched again, whatever pintiv shows closes (an
unsent comment is dropped), the floating button hides, and `feedback(from:placement:)`, `open()`,
`pointOut(from:)`, `pinHere(from:)`, shake, the screenshot feedback prompt and the intro tour do nothing
(debug builds log why). The settings (`configure`, `screen`, `context`, `identify`, `reset`, …)
still store what they're given, so `reset()` still forgets the user, and feedback saved offline
still send, with no pill on screen. An exception your own `onEventWithProperties` handler (or the
deprecated `onEvent` one) raises is yours: pintiv lets it through unchanged and doesn't report it. Your own Send feedback
buttons stay on screen (they're yours); a tap on one does nothing for the rest of that launch.
Swift can't catch a crash (a trap), which is why the SDK has no force unwrap, `try!`, `as!` or
`fatalError`.

Calling `configure` with another project key, on the same host too, drops the old project's My
feedback list, its thumbnails and any similar feedback shown, and its unsent draft is never offered
to the new one.

## Send feedback buttons

Every Send feedback button in your app makes the same call, `Pintiv.feedback(from:placement:)`. What
each button does is set in pintiv's dashboard (App settings › Buttons & triggers › Feedback buttons),
and the app picks changes up the next time feedback opens, with no app update.

```swift
// A Send feedback button with no name: it follows the dashboard's default.
Pintiv.feedback(from: sendFeedbackButton)

// A named button: the dashboard can set it apart from the default.
Pintiv.feedback(from: settingsRow, placement: "settings")
Pintiv.feedback(from: tabBarItemView, placement: "tab_bar")
```

`placement` is the button's ID in pintiv (its developer ID): 1 to 40 letters, digits, `_`, `-` or
`.`, compared exactly. Without one, or with one outside those rules (ignored, with a warning in debug
builds), the button follows the default. The button's ID and what it opens are set in pintiv: a team
can set a button up there before the app uses it (Buttons & triggers › Set up another button), which
gives its developer ID and the one line to add. Names aren't personal data: never put a user's name,
email or ID in one.

The dashboard asks two questions, for the default and for each named button:

- **Where are your buttons?** "On the screens people comment on": the pin drops on the screen
  they're on, right away. "In a menu, tab bar or settings": pintiv's pin follows them to the screen
  they want, and they tap it there.
- **Ask first:** a short menu first, before pointing; with an ideas board link, it also offers the
  ideas board.

`from` is optional: the pin's flight (or pinned feedback's tint) starts from that view; without it,
the pin fades in at its spot, and pinned feedback spreads from the window's middle. pintiv's floating button and
shake always point at the screen the person is on, and never ask first. `Pintiv.open()` is
`Pintiv.feedback()` with no button and no name. With a pintiv server that predates these settings,
every button does what the project's older setting says ("The feedback buttons' default behavior",
below), as `open()` did.

**SwiftUI:** the `.pintivFeedbackButton(placement:)` modifier makes a view a Send feedback button (a
tap calls `feedback(from:placement:)`, with the view as `from`). Put it on the button's label, not on
a SwiftUI `Button`, whose own action would take the tap:

```swift
Label("Send feedback", systemImage: "bubble.left")
    .pintivFeedbackButton(placement: "settings")
```

## Open feedback

Your Send feedback buttons call `Pintiv.feedback(from:placement:)` (above), and the dashboard decides
what each does. Two other calls are fixed: they keep their behavior whatever the dashboard says. What
comes after (the pin, the comment sheet, sending) is the same.

| Call | What it opens |
| --- | --- |
| `Pintiv.open()` | `Pintiv.feedback()` with no button and no name: the dashboard's default decides. |
| `Pintiv.pointOut(from:)` | Fixed: "Go to the screen" straight away: pintiv's pin and its hint over the app, no sheet. |
| `Pintiv.pinHere(from:)` | Fixed: pinned feedback on the current screen straight away, with "Tap anywhere to leave feedback". |

```swift
Pintiv.pointOut(from: pointOutButton)       // the pin flies from your button
Pintiv.pinHere(from: pinThisScreenButton)   // pinned feedback spreads from your button
```

`from` is optional: without it, the pin fades in, and pinned feedback spreads from the window's middle
with its prompt at the bottom. These, and `feedback(from:placement:)`, do nothing while `isEnabled` is false or feedback is
already open. With pins off for the project (or when its settings can't be had), `pointOut` and
`pinHere` do what `open()` does, as does `pinHere` on an excluded screen.

`open()` takes a masked screenshot in memory and shows it in pintiv's overlay, where the user drops
a pin and writes a comment. When there is no screenshot it opens a text-only sheet instead. It uses
the project's settings, asked for again on every open so a change made in the dashboard shows the
next time feedback opens: it waits up to 600 ms for them, then opens with the ones it has (newer
ones that arrive later are used from the next open). Only when it has none for this project and host
yet does it wait longer, 3 seconds at most; when the project has feedback turned off, nothing opens.
The SDK also asks for them when the floating button first shows in a launch, and on every return to
the foreground once something asked feedback to open in this launch or while the floating button is
on, whatever their age, so a change made in the dashboard also restyles what pintiv shows in an
open app. These requests are bounded: once settings are
cached, none within 5 seconds of the last (30 for the tour's, "Where users may
get stuck"'s and "Is this fixed for you?"'s, which ask only when the copy kept is past its cache
time) and at most 60 an hour; until a first answer arrives, each trigger asks again. Always one at a time, each
dropped after 10 seconds; when one fails, the settings in use are kept.

While pinning feedback, the screenshot keeps its true colors under a light pintiv tint, framed by a pintiv
border, and the status bar hides (it comes back when feedback closes, or goes text-only). × (close)
sits beside the camera cutout, or at the top where there is none. While a finger is down on the
screenshot, the controls fade; while the pin is dragged, a magnifier above the finger shows the
spot at 1.6×. The tint and the border come from the project's settings (when they give no valid
tint, the theme's `screenshotDim` applies) and are drawn on screen only: they are never in the
image that is sent. An app whose Info.plist sets `UIViewControllerBasedStatusBarAppearance` to NO
keeps its status bar, and the controls stay below it.

In the comment sheet, "Remove" under the screenshot's thumbnail sends text only (and drops the pin
and any drawing). Dragging the sheet's handle down lowers it to a bar, so the whole screenshot shows
and the pin can be moved; Continue, a tap on the bar or a drag up brings it back as it was. × with
a comment typed closes at once and keeps the comment for 24 hours: the next time pin mode opens,
"Continue your comment?" offers it back on any screen (Continue brings it back on its own screenshot, and it
is sent with the screen and pin it was written on) or Discards it. While the comment is open, the dropped pin can be dragged to a nearby
element (VoiceOver: "Move pin"), with a dashed outline around the element under it.

**Scroll in pin mode.** While no pin waits for its comment, a drag scrolls the app under pin mode (lists,
pages, carousels) and pin mode stays on: the pins move with their content, a pin that leaves the screen
joins "↑ n above" or "↓ n below", and once the scroll settles the screen freezes again there, with a new
masked screenshot. A tap still drops a pin. The stepper counts the pins top to bottom; ‹ ›, and the
markers, scroll the app so the pin sits near the middle of the screen (a little off it when that lets the
whole thread fit), then open its thread. A long thread's messages scroll inside it, the Reply field staying
whole at its bottom. VoiceOver's three-finger scroll scrolls the app too.

### Offline feedback

With no connection, Send works as usual: the feedback, its screenshot already masked (as Screenshot privacy says: at "Hide nothing" only password and one-time-code fields are masked), is saved on the device, the sheet closes and "Saved on your device. We'll send it when you're back online." shows for 4 seconds; while the
sheet is open offline, a note above Send says so. No connection means no answer at all (no network,
a timeout, a lost connection). When the server answers `408`, `429` or `5xx` once the retries are
spent, the device is online: the person was told "Sent" at Send, so the feedback is saved the same way
and retried quietly, with no message (nor a "sent" pill when it goes). After a `429` it isn't tried again before the server's
`Retry-After` (30 seconds to an hour). A `401` for the identity token (expired or invalid) saves it
the same way, for that person, and it goes when your app gives a new token for the same person
(`identify(token:)`). A `401` for an ended pintiv sign-in session sends it again at once, signed out
of pintiv. Any other refusal is never saved: "Couldn't send. It's kept for the next time you open
feedback." shows in the comment's toast or, once feedback has closed, in the pill at the bottom of
the screen (VoiceOver reads it too); the comment is offered back at the next open, even when a newer
comment was started (then once that one is sent or discarded, in the same launch); and the event
hook gets `submitFailed` with a `reason` (`unauthorized`, `refused`, `tooLarge`, `unsupported`,
`disabled`, `network` or `server`).

No feedback is lost mid-upload. Just before the upload starts, Send writes it to the saved feedback
exactly as it is sent, and removes it once the send ends without needing it (sent, refused
or cancelled). It is written only when it fits beside the feedback already waiting (it never deletes
another to make room); otherwise it is sent from memory as before. While it is being sent, it isn't
listed in My feedback, can't be discarded and no resend sends it. If the app ends mid-upload, a
later resend sends it under the same idempotency key. The send also holds iOS background time
(`beginBackgroundTask`) from when the upload starts until it ends.

Saved feedback sends itself, oldest first and one at a time, each with its own idempotency key
(so none is ever made twice), even after the app was quit. Never at launch: the outbox folder is first
looked at once the app has been active for 3 seconds (after each launch and each return to the
foreground; going to the background before then drops the wait) or when feedback opens, whichever
comes first. From then on it also sends when the network comes back, after an `identify` and when
`isEnabled` is turned on again. The person's own Send is never delayed. Resends never use a network in
Low Data Mode: they go when the network leaves it, or at the next of these. After a `5xx`, `408`,
`401` or `429`, saved feedback waits before it is tried again (30 seconds, doubling up to an hour); the
wait is kept in its file, so it holds across launches. While `isEnabled` is false, no
saved feedback is sent, and a resend under way stops before its next item; turning it on again
sends what waits.

Which identity saved feedback goes with depends on how it was made:

- Made with no identity token: it is sent anonymously, even if someone is identified now (it still
  isn't listed in their My feedback).
- Made by an identified user: it waits for that user (`identify(token:)` of the same user sends
  it). Feedback still waiting at 7 days is deleted.
- Made in a pintiv sign-in session: it is sent with the current session when that is the same
  session or a newer one of the same person; otherwise it is sent signed out of pintiv, never with
  another person's session.

With the app in front, "2 saved reports sent" shows for 4 seconds. My feedback lists it
under "Waiting to send", with Discard. Your app needs no setup: no background mode and nothing in
the app delegate. What saved feedback keeps, and for how long, is under "What the SDK keeps on the
device".

### The feedback buttons' default behavior

What `open()` does first is set per app in pintiv's dashboard (App settings › Buttons & triggers ›
Feedback buttons), and the SDK picks it up with the project's settings, with no app update and no code:

- **Start visual feedback** (the default): pinned feedback opens right away on the current screen, as
  described above.
- **Show feedback options**: a sheet asks first. "Point at the app" opens "Go to the screen".
  "Explore ideas" opens the Ideas board URL set in the dashboard in a Safari view (a link that
  isn't plain https, is over 2,048 characters, or comes with a user name or password, isn't
  offered). With My feedback on, the sheet also lists the person's own feedback (below). Close, a
  tap outside or a swipe down closes the sheet.

**Go to the screen:** pintiv's pin and a two-step hint float over the app, which stays usable
(every touch outside them reaches it), so the person can go to the screen they want and tap the
pin to pin feedback there. After each send or cancel the pin comes back, so they can go on
to another screen; only its ✕ ends it. The pin can be dragged to either side and keeps that place
next time (VoiceOver: "Move to left side" and "Move to right side"). While it waits, `open()` and
`pinHere()` act as a tap on it.

Screens the app excluded still get the text-only sheet when the pin is tapped there. pintiv's
sheets follow Dynamic Type, Dark Mode (or the Theme set in the project's Appearance and branding) and VoiceOver.

The floating button is 56 pt, draggable, and snaps to the nearest edge. It hides while feedback,
the chooser or anything it opened is on screen, on screens the app excluded, while `isEnabled` is
false, and when the project has feedback turned off.

- `Pintiv.isEnabled` (true by default) turns feedback off in the app: while it is false, nothing
  opens, the floating button is hidden, the screenshot feedback prompt and shake do nothing, and no saved
  feedback is sent (so an app can use it when consent is withdrawn). Turning it off also closes
  feedback that is open (a comment being written, or one still in its Undo seconds, is kept on the
  device unsent and offered back the next time feedback opens) and any intro tour tip on screen,
  and stops every upload, each checked right before it goes: feedback, saved feedback, replies,
  edits, reactions, upvotes, similar-feedback lookups, App Review, usage counts and pintiv's own
  error reports. It is kept in memory only and is true again at every launch: an app that keeps a
  consent choice sets `Pintiv.isEnabled` before `configure` at each launch, so pintiv is never on
  in between.
- `Pintiv.excludedScreens` keeps screenshots off the screens it lists (see "Excluding screens").
- `Pintiv.theme` holds the colors of pintiv's UI (every `PintivTheme` color has a default, so pass
  only the ones to change); pintiv uses the system font, so its text follows Dynamic Type.
  `PintivTheme.defaultPrimary` is pintiv's blue (#2504FD), the default `primary`, and
  `PintivTheme.dynamic(light:dark:)` makes a color with a light and a dark value, each as
  `0xRRGGBB`:

  ```swift
  Pintiv.theme = PintivTheme(primary: PintivTheme.dynamic(light: 0x0B6E4F, dark: 0x7FD8BE))
  ```
- Appearance and branding is set in the dashboard; nothing to change in the app. The project's Appearance and branding settings
  (App settings › Appearance and branding) make pintiv's own screens light or dark (or
  leave them on System, the default), and set an accent color for each theme in place of pintiv's blue (it wins over
  `Pintiv.theme`'s `primary`); text on the accent is white or near-black, whichever reads better.
  Changes show the next time feedback opens (the floating button takes them once feedback has
  opened in that launch), and never touch the app's own screens.

## Feedback experience

Each of these follows the project's settings in the pintiv dashboard (App settings › Feedback
tools; the screenshot feedback prompt and shake are in Buttons & triggers), with no
app update and no code. Drawing and My feedback have no switch: they're always on for every project
(My feedback on the plans that include it), whatever was set before. New projects start with the
screenshot feedback prompt on, and with pins, similar feedback and shake off. In the dashboard each
other feature is On or Off.

- **Pins on the screen.** Pinned feedback shows the pins already left on this screen, found by its
  `Pintiv.screen` name (without one, the top view controller's class name), with a ‹ n of N › stepper. Tapping a pin
  opens its thread: the comment, its status, upvotes and replies, with the Reply field to reply.
  Authors show only as "You", "App user", "Another app user" or "The team", and threads never show
  anyone's screenshot. Pins scrolled off screen show as "↑ 2 above" or "↓ 1 below"; the filter
  button narrows them (Show All or Mine, app version, when, status and type). A pin the person drops
  remembers the view it points at (its accessibility identifier, else its place in the view tree),
  so it stays on it as the screen scrolls: give the views people point at stable accessibility
  identifiers with no user data in them. **SwiftUI apps name their screens:** set `Pintiv.screen`
  when each screen appears (for example `.onAppear { Pintiv.screen = "Cart" }`). Without a name,
  every SwiftUI screen shares one hosting controller's class name, so pins left on one screen
  show on all of them; a Debug build logs a hint once per launch when this happens.
- **Drawing.** The comment field's Draw puts the keyboard down and opens the tools: the color button
  first (red, orange, yellow, green, blue, black, white or "Custom color…", iOS's color picker),
  then arrow, box, pen, highlight and hide, with undo, and Done back to the field. Each mark is sent
  as the nearest of red, yellow, blue and white (the colors the server takes). Hide paints the area
  black into the screenshot on the device.
- **Similar feedback ("Sounds like…").** Once the comment is 3 words or more and the person
  pauses, the top similar item from the same screen (found by its `Pintiv.screen` name, or its
  view controller's class name) shows above the dock: "Sounds like", its first line and "▲ n ·
  Upvote". Upvote adds the person's vote to it instead of sending their comment ("Upvoted instead.
  Your text wasn't sent.", with Undo for 5 seconds).
- **My feedback.** With "Show feedback options", the chooser lists the person's own feedback with its
  status, the team's replies (a badge for new ones) and "Fixed in" a version, or "Update the app to
  get it". Each item opens its thread.
- **Screenshot feedback prompt.** After a system screenshot, a banner offers to send feedback for 6 seconds,
  with a small thumbnail of pintiv's own masked capture (kept in memory). Sending uses pintiv's own
  masked capture of the screen: the system screenshot and Photos are never read, and no permission
  is needed.
- **Shake to open feedback.** Shaking the device opens feedback as `open()` does. Your app's own shake
  handling runs first, and the system's shake to undo is left alone. No motion permission.

- **App Review.** In tester builds only (a Debug build, a TestFlight install, or a build
  configured with `apiHost: .staging`; never an App Store install), while the project's setting is
  on (App settings › Privacy's "Save screens from tester builds": on for every new app, off for older apps unless
  turned on, also from App Review's Turn on capture; paid plans), the SDK saves each screen once per
  build and the tap that led to the next screen, so your team can click through the build in
  pintiv's web app. No setup line: it starts after feedback was first opened in a launch, if the
  project's settings say so for this build. Screens are told apart by their `Pintiv.screen` name,
  so SwiftUI apps name each screen (see "Pins on the screen"): without names, App Review saves one
  image for all of a SwiftUI app's screens. Each image is always masked at least at Screenshot privacy's default level, Hide sensitive fields, whatever the project's level says (secure, password, one-time code
  and card fields and your marked views always; web views unless you opted them out, and in a web
  view pintiv's Capacitor plugin answers for, the fields and elements it lists),
  with the keyboard left out and painted over, at most 1,600 pixels on its longest edge. Screens
  you exclude are never saved. pintiv's server is asked first and gets the image only when it
  doesn't have that screen for the build; at most one image a second, once a screen has been on
  show for a second, never while feedback is open, never in Low Data Mode, and nothing while
  `isEnabled` is false.

- **App Review in pinned feedback.** In the same tester builds with App Review on, once feedback was
  opened in the launch (whether or not pins are on), pinned feedback also shows your team's
  review pins set to Team and testers on that screen of that build (a filled pin with the author's
  initials; a tap opens its thread with the Reply field), and, when your team asked this build's
  testers to open a screen, a tip naming it until "Got it" (kept for that build in your app's user
  defaults, at most 20 builds; cleared by `reset()`). Never in an App Store install.

"Powered by pintiv" shows under the chooser, the comment sheet and My feedback unless the
project's Appearance and branding settings turn it off; tapping it opens pintiv's website in Safari.


### "Is this fixed for you?"

When the team fixes something a person reported and accepts the fix (Growth and the trial: Fix
evidence's plans), the person is asked once, in the app, after they run the version the fix shipped
in: a card rises from the bottom with their own comment, their screenshot's thumbnail (with My
feedback on) and "The team changed this in {version}. Does it work for you?" (words that fit ideas
as well as problems), with "Yes, it works" and "Not yet". ✕ or a tap outside it puts it off for now
(asked once more, a day later at the earliest). "Yes" shows "Thanks! The team will see that it works."
for 3 seconds; "Not yet" turns the card into a short reply ("What's missing?", the text is optional)
with "Attach this screen" on, masked as Screenshot privacy says, and sends it to the feedback's
thread. Under "Attach this screen", a small picture of the exact image that will be sent, "This is
what the team gets" and "Hide something", which opens it large in the hide tool: the parts covered
there are painted into the image on the phone before it's sent, and the uncovered image isn't kept.
Turned off, the picture goes and no image is sent; when the screen can't be captured, the switch
goes and the words still send. It never shows while
feedback or pinned feedback is open, in the first 5 seconds after the app comes to the front, or
over another pintiv screen. An answer that can't be sent yet waits on the device and goes later,
like feedback saved offline. Nothing to set up: the server decides when an ask is due, and the app
needs no code. "Privacy" below lists what it reads and sends.

## Intro tour

pintiv shows one tip, once per install, in a dark bubble: where to find Send feedback in your
app (from the third visit). A visit is a launch, or a return after 30 minutes or more away. The
project's settings can turn the tip off, and give the words for "where to find" (for example
"Profile › Send feedback").

Point the tip at your own Send feedback button or row, and it spotlights it:

```swift
Pintiv.tour.anchor(sendFeedbackRow)   // UIKit: held weakly; nil clears it
SendFeedbackRow().pintivTourAnchor()  // SwiftUI (cornerRadius: optional, 12 pt by default)
Pintiv.tour.resetPinModeTips()        // deprecated, does nothing: the first-time tips were retired (Dec 26, 2026)
```

Without an anchor, the tip shows the project's words at the bottom of the screen instead. With
neither an anchor nor the project's words, and pintiv's floating button on show
(`Pintiv.showsFloatingButton`), it sits just above the button: "Something to change? Tap here and
point at it." Whichever kind shows, it shows once. To have
them, from the second visit and until that tip has shown, the SDK fetches the project's settings
in the background a few seconds after the app becomes active: at most once a launch, and once a
day after a fetch that worked. Set the anchor at launch (or have its view on screen by then) and
the SDK skips this fetch.

## Events

- `Pintiv.onEventWithProperties(_:)` sets the one handler for pintiv's events (`PintivEvent`),
  called on the main thread with the event's `PintivEventProperties`: counts (such as `count` for the pins shown), fixed words (such
  as `entry`: `open`, `point_out`, `pin_here`, `shake` or `screenshot_prompt`, how feedback
  opened) and, on `opened`, whether your app turned haptics on (`configure`'s `haptics`). A
  property an event doesn't have is nil.
- `Pintiv.onEvent(_:)`, the older handler with the event alone, is deprecated: it still works in
  0.x (called just before `onEventWithProperties`'s) and goes at 1.0.

Events are counts only: no screenshot, text, user or device data. They are for your own analytics;
pintiv gets them only as the anonymous counts under "What pintiv counts" (none with
`usageAnalytics: false`). New events may be added, so give a `switch` a `default` case.

## Masking

pintiv paints a solid box over private views in every screenshot. Masks are painted into the
bitmap as the screen is drawn, in memory, before the image is shown, kept or sent. If the masks
can't be worked out safely, there is no screenshot and feedback goes text-only. An unmasked
screenshot is never written to disk: only feedback saved offline, or feedback being sent while its send
is under way, keeps its JPEG, masked as Screenshot privacy says, on the device until it is sent (see "Offline feedback"; at "Hide nothing" only password and
one-time-code fields are masked in it, as your team chose), and so does a comment closed before Send,
for up to 24 hours, for "Continue your comment?" (the same masked JPEG, with the person's hidden areas
painted in); in tester builds, App Review keeps
the screens it couldn't send yet, always masked at least at the default level (Hide sensitive fields).

Masked by default:

- secure text inputs (`isSecureTextEntry`: `UITextField`, `UITextView`, or a custom `UITextInput`
  view that reports it), and any text input whose `textContentType` is `.password`,
  `.newPassword`, `.oneTimeCode`, `.creditCardNumber` or another card type (security code,
  expiration, type and the cardholder's name), so a password shown with a "show password" button
  stays hidden. `pintivMasked = false` doesn't unmask them;
- every `WKWebView` (and its subclasses), as one box: the SDK's view walk can't see inside web content. A web
  view that isn't masked whole still has its page's password and one-time-code fields covered
  (see "Screenshot privacy"). The exception is the web view of an app built with pintiv's
  Capacitor plugin (below).
- every Flutter view that pintiv's Flutter package doesn't answer for (an app built with Flutter
  without the package), as one box: the SDK's view walk can't see the password fields Flutter
  draws. It is found by its class name; an app without Flutter sees no change.

**In an app built with pintiv's Capacitor plugin**, the plugin answers for its web view: before
each screenshot, App Review's included, its page lists the boxes of its password, one-time-code and
card fields and of the elements it marks `data-pintiv-mask`, and the SDK covers those instead of
the whole web view. Password, one-time-code and card fields are covered at every Screenshot privacy
level, "Hide nothing" included; the marked elements at Hide sensitive fields and in App Review's
images; the rest of the page shows, as a native screen does. The page can't search closed shadow
roots: a card field or a marked element inside one isn't found and shows (password and one-time-code
fields there are still covered, as "Screenshot privacy" says), so put them in open shadow roots.
Without a usable answer, the whole web view is covered (see "What is never sent"). To keep the web
view covered whole, set `pintivMasked = true` on it (Hide sensitive fields, and App Review's
images).

**In an app built with pintiv's Flutter package**, the package answers for its Flutter views the
same way, through the same hook: before each screenshot, it lists the boxes of their password,
one-time-code and card fields and of the widgets the app marks private. Password and one-time-code
fields are covered at every Screenshot privacy level; card fields it reports as card fields at every
level but "Hide nothing", as native card fields are; marked widgets at Hide sensitive fields. Without
a usable answer, the whole Flutter view is covered, at every level.

**A view one of these packages answers for is covered whole, at every Screenshot privacy level,
"Hide nothing" included, when it gives no complete, settled answer in time** (about 150 ms), and
when it got its package only while the screenshot waited for another view's answer, or its package
found it only then (a Flutter view that appeared late, say), so it wasn't asked: the package is the
only one who knows where its password fields are. In an app with pintiv's Flutter package, a Flutter
view the package can't answer for at a screenshot is covered whole at every level, "Hide nothing"
included. In an app without the package, a Flutter view is covered whole at Hide sensitive fields and
at Hide passwords and card details only, even with `pintivMasked = false`; at "Hide nothing", nothing
Flutter draws in it is covered (native password fields in or over it still are).

SwiftUI's `.privacySensitive()` isn't seen: it leaves nothing in the view tree the SDK can read.
Use `SecureField`, one of the `textContentType`s above or `.pintivMask()` instead.

Mark other views private in UIKit with `pintivMasked`, and in SwiftUI with `.pintivMask()`:

```swift
cardNumberLabel.pintivMasked = true   // UIKit
Text(account.balance).pintivMask()    // SwiftUI
```

`.pintivMask()` puts a transparent marker over the view's layout frame. Apply it before effects that
move content (`.offset`, `.scaleEffect`, `.rotationEffect`), and clip content that draws outside its
frame (`.clipped()`) or mask a larger container.

To show a web view that never displays private data, opt it out:

```swift
helpWebView.pintivMasked = false   // UIKit
HelpPage().pintivMask(false)       // SwiftUI: a view that shows a web view
```

`.pintivMask(false)` unmasks only web views that lie entirely within the view's visible frame and
belong to the same view controller; secure fields and views marked private stay masked. An
opted-out web view's password and one-time-code fields are still covered (see below).

### Screenshot privacy

Your team sets what is masked in pintiv's dashboard (App settings › Privacy › Screenshot privacy), with no app update: the SDK reads it from the project settings it fetches when
feedback opens, so a change applies the next time feedback opens. There's no code to write.

- **Hide sensitive fields** (the default): passwords, card details and what your app marks private; everything above.
- **Hide passwords and card details only:** secure, password, one-time code and card fields, and web
  views (unless opted out, or answered for by pintiv's Capacitor plugin, which covers their password,
  one-time-code and card fields), and Flutter views pintiv's Flutter package doesn't answer for. Views
  your app marks private (`pintivMasked`, `.pintivMask()`) show; a password field inside one is still masked.
- **Hide nothing:** pintiv masks only password and one-time-code fields, native and in web pages; card
  fields, views your app marks private and the rest of web views show (in a web view pintiv's
  Capacitor plugin answers for, its card fields stay covered). Password fields in a Flutter view are
  masked only with pintiv's Flutter package: without it, nothing Flutter draws is covered at this level
  (native password fields in or over the Flutter view still are). A view the Capacitor plugin or the Flutter package answers for, with no complete answer in
  time, is still covered whole. Feedback saved offline (or being sent) then keeps that
  screenshot on the device until it sends, and a comment closed before Send keeps it for up to 24 hours.

Password and one-time-code fields are always covered, at every level, "Hide nothing" included: secure
text inputs (`isSecureTextEntry`, SwiftUI's `SecureField`) and text inputs whose `textContentType`
is `.password`, `.newPassword` or `.oneTimeCode`. `pintivMasked = false` doesn't unmask them.

**Password and one-time-code fields inside web pages are covered too** (an in-app sign-in page, say),
at every level, "Hide nothing" included: before each screenshot the SDK asks each web view it doesn't
cover whole (every one at "Hide nothing", and ones you opted out, or pintiv's Capacitor plugin
answers for, at the other levels) for its
`input type="password"` fields and the inputs whose `autocomplete` holds `current-password`,
`new-password` or `one-time-code`, in the page and its frames from the same origin, and covers them
like native fields. The question is a short script, in a content world of its own that the page's
scripts can't see, that changes nothing on the page. When the SDK can't be sure, it covers the whole web view for that
screenshot instead: the page doesn't answer within about 150 ms (or its answer is stale), the
script fails, JavaScript is off for the web view (`preferences.javaScriptEnabled`, or the page's own
scripts with `allowsContentJavaScript`), the page is loading or
navigated, `pageZoom` isn't 1, it shows a frame from another origin (or one it can't read, or one
drawn transformed), it has a form-associated custom element (a sign-in component, say) without an
open shadow root, whose fields no script can see, a field is inside a running CSS animation, the page is very large (over 200 such fields or 50,000
elements), more than 20 web views are on screen, or the web view (or a scroll area in its page) is
scrolling, zooming or moving.

**Closed shadow roots.** Fields in a closed shadow root can't be seen by a script that comes later,
so the SDK adds a small script, the shadow-root watch, to the web view's `WKUserContentController`:
it runs at the start of each page, in the page's own world, keeps the closed shadow roots the page
makes, and answers with their fields' boxes. It changes nothing on the page and sends nothing. The
SDK adds it when feedback first opens in a launch (to each web view on show; pages loaded from then
on have it) and again before each screenshot if your app removed it. To cover a web view's pages
from their first load, call this when you create the web view, before it loads a page:

```swift
Pintiv.prepareWebView(webView)
```

In a page without the watch (loaded before feedback first opened and without that call), any custom
element with a box and no open shadow root covers the whole web view; a closed shadow root on another
element (a `div`) can't be seen there, so at "Hide nothing" its fields show. With the watch, the whole
web view is still covered where it can't be sure (over 1,000 closed roots, a declarative shadow root
a script inserted, a visible frame inside a closed root, a field in an animation, a custom element
not defined yet), and a closed root
declared in the page's HTML (`<template shadowrootmode="closed">`) is seen only on a custom element
that calls `attachInternals()`. Don't use "Hide nothing" for pages with password fields in closed shadow
roots it can't see. A web view covered whole because its page didn't answer in time, the script
failed, JavaScript is off, the page was loading when asked, `pageZoom`, a frame it can't read (one
inside a closed root included), a closed form component, a declarative shadow root a script
inserted, a custom element not defined yet or a page without the watch is counted (`webViewCoveredWhole`, with its
reason; never a URL or anything from the page); the other causes aren't.

App Review's images (tester builds) are the exception: they are always masked at least at the
default level (Hide sensitive fields), whatever this setting says.

With an older pintiv server, before the first settings arrive, or with a value this version
doesn't know, the SDK masks as the default. People sending feedback can always hide more with the
drawing tools' Hide.

`pintivExcludedFromCapture` on a `UIWindow` leaves the whole window out of every screenshot (pintiv
sets it on its own windows); set it on your own overlays, such as a debug HUD:

```swift
debugWindow.pintivExcludedFromCapture = true
```

### Excluding screens

Name the screen on show with `Pintiv.screen`, and list the screens where pintiv must never take a
screenshot in `Pintiv.excludedScreens`:

```swift
Pintiv.excludedScreens = ["payment", "account.security"]

override func viewDidAppear(_ animated: Bool) {   // UIKit
    super.viewDidAppear(animated)
    Pintiv.screen = "payment"
}

PaymentView().onAppear { Pintiv.screen = "payment" }   // SwiftUI
```

Feedback opened on an excluded screen never takes a screenshot of it: `open()` and `pinHere` go to
the text-only sheet, and so does tapping pintiv's pin there in "Go to the screen" (from `pointOut`
or the chooser's "Point at the app"). The floating button hides there. Setting `excludedScreens` replaces the previous list and keeps at
most 100 names, each once; names are cut to 100 characters, and reading either setting gives what
was kept. Set `screen` to nil when no named screen is on show. The screen name is sent with the
feedback as its screen ID (without a name, the top view controller's class name), so your team can
filter by it, and pins and similar
feedback use it to find what was left on the same screen. The project's settings can list
excluded screens too: feedback opened on one of them is text-only as well.

## Identify the user, and reset

If your app has its own signed-in users, identify them with a token your backend makes:

```swift
Pintiv.identify(token: identityToken)
```

The token is an HS256 JWT signed with one of the project's identity secrets, with the claims `sub`
(the user ID), `iat` and `exp` (at most an hour after `iat`); `nbf`, `orgId`, `orgName`, `name`,
`email` and `tester` are optional. Make it on your backend, never in the app, and give the SDK a
new one before it expires. The SDK keeps it in memory only.

If the token has expired (or is invalid), the server refuses the comment (`401`). It isn't lost and
no error shows: it is saved on the device for that person and sent as soon as your app calls
`identify(token:)` with a new token for the same person (the same `sub`); never with another
person's token, and deleted after 7 days if that person isn't identified again. Feedback opened
before your app calls `identify(token:)` (while it fetches the token, for example) doesn't offer the
person's kept draft and leaves it on the device: it comes back once that person is identified, and
is deleted only when another person is.

**Getting the identity secret.** In pintiv, open App settings › Privacy › User identification
and choose Generate identity secret (owners and admins). pintiv makes the secret (`pis_…`) and shows it
once: copy it to your server (for example as `PINTIV_IDENTITY_SECRET`), never into the app.
A token signed with it must carry `aud` set to your App ID, shown beside the secret (with
`jsonwebtoken` in Node: `jwt.sign({ sub: user.id, name: user.name, email: user.email },
process.env.PINTIV_IDENTITY_SECRET, { algorithm: "HS256", expiresIn: "1h", audience: "<App ID>" })`,
which sets `iat` and `exp` itself); without it the token is refused. To rotate, choose
Generate a new secret: tokens signed with either secret work until you remove the old one, so switch
your server to the new one first, then choose Remove old secret.

With a `name` in the token, other people in the app see it on this person's pins and threads, as
the project's Names shown to other users setting (App settings › Privacy) shapes it ("Sam R." by default), with a round initial; the
person sees their own as "You", and people the app doesn't identify stay "App user". The SDK shows
names exactly as pintiv's server sends them.

With an `email` in the token, the team's replies and status changes go to that email by default:
the comment's Updates switch starts on, a tap on it shows "Updates go to <email>" ("From your
<app> account. Tap to turn off."), and a tap on that turns updates off for this feedback: the
popover closes and the switch shows plain "Updates". A tap on the switch then turns them back on
(and shows the popover again). A tap outside the popover, or typing, closes it. pintiv's own "Get updates on this" sign-in never shows for this person. Without an `email`
claim, or without a token, Updates offers pintiv's sign-in as before. Put an `email` in the token
only when your app has verified it. The SDK sends the token with its settings request so pintiv
can tell it the person is covered; the email is kept in memory only, never logged, and never in an
event.

`Pintiv.context` attaches string keys and values about the app's state (a plan, a feature flag) to
each piece of feedback (setting it replaces the previous context; reading it gives the pairs kept): at most 20 pairs, keys and values up to 100 characters, kept in memory
only. Put no secrets or personal data in it.

Call `Pintiv.reset()` when the user signs out of your app. It clears the identity token, the
context and any unsent draft, and closes feedback; ends the
sign-in session for the project and host in use (on the device, and on pintiv's server) and
deletes any other project's or host's session from the device;
gives the installation a new random install ID for the host in use and forgets every other host's
(a host used again gets a new one), so the next user's feedback can't be linked to this user's; clears My feedback and its thumbnails; forgets where the person's
updates went; and starts the intro tour over. See "What the SDK keeps on the device" for what it
leaves.

`reset()` never deletes feedback saved offline. Each item keeps the identity and install ID it was
saved under and still sends as its sender: one made with no identity token goes anonymously (with
its own install ID); one made by an identified user waits for that user to be identified again,
and is deleted at 7 days if they aren't; one made in a pintiv sign-in session goes with that
person's session, or signed out of pintiv. None is listed to the next person, in My feedback or
anywhere else. A send under way when `reset()` runs, or a comment still in its Undo seconds, keeps
its feedback as saved feedback of its sender. Signing out of pintiv keeps it too. To
withdraw consent, set `isEnabled = false`: nothing is uploaded, saved feedback and pintiv's own
error reports included, and feedback that is open closes. Set it before `configure` at each launch
(it is kept in memory only and starts as true).

When `identify(token:)` names another person or nobody, or `configure` gets another project key or
host, a comment still in its Undo seconds is kept as saved feedback of its sender (as on
`reset()`), and then feedback that is open closes: the comment being written is dropped, never
offered to the next person or project.

`reset()` does nothing only when nothing was set since the last `reset()` (no `identify(token:)`,
no non-empty `context` and no pintiv sign-in) and this install sent or saved no feedback
since then (feedback sent, a pin reply, a reaction, an upvote or a draft started counts), in this
launch or an earlier one, and feedback isn't open. That is a signed-out app calling `reset()` at
every launch: it keeps its install ID and the tour. A small flag in your app's UserDefaults remembers this. The first
`reset()` on an install (or after upgrading the SDK) always separates in full.

**Contact email: deprecated.** A feedback request's `contactEmail` field (an email typed in the app) is
deprecated: this SDK has no call that sets it, and pintiv's server accepts the
field and ignores it: it isn't stored, and your team never sees it. To let your team reply, use an
identity token with an `email` claim, or pintiv's sign-in for feedback updates.

## Sign-in for feedback updates: the callback URL type

In the feedback composer, people can sign in ("Get updates on this") with the methods the project
turns on in pintiv. Email codes need nothing from your app. Google and Apple open in an in-app
browser (`ASWebAuthenticationSession`, an ephemeral session that shares no cookies with Safari) and
come back to the app through the scheme of the project's return URL, for example `com.example.app`
for `com.example.app://pintiv-auth`. The SDK gets the scheme from the project's settings; your app
only registers it as one of its URL types, in its Info.plist:

```xml
<key>CFBundleURLTypes</key>
<array>
    <dict>
        <key>CFBundleURLName</key>
        <string>com.example.app.pintiv-auth</string>
        <key>CFBundleURLSchemes</key>
        <array>
            <string>com.example.app</string>
        </array>
    </dict>
</array>
```

Without the scheme there, only the email code is offered (debug builds log a warning). The return
URL must use a custom scheme: an `https` return URL can't be caught by the in-app browser on
iOS 15.1, so Google and Apple aren't offered for it.

## Privacy

### What is sent

All requests go over HTTPS to the host picked with `apiHost`, with no cookies, no HTTP cache and no
redirects followed. Every request to pintiv's API carries the project key and the installation's
random install ID. Like any request an app makes, each one also carries iOS's standard headers:
the user agent (the app's name and build, and the iOS networking and Darwin versions) and the app's
preferred languages. The one exception is an error report (below): the project key alone, with a
fixed user agent (`pintiv-ios`) and language (`en`). `configure` sends nothing: feedback saved offline earlier
go once the app has been active for 3 seconds or feedback opens, when some wait (below).

In an app built with pintiv's React Native package, Flutter package, Capacitor plugin or Kotlin
Multiplatform SDK, which run this SDK, the package names itself: each request to pintiv's API has the
package's name and version, then this SDK's, as its user agent (`pintiv-react-native/<version>
pintiv-ios/<version>`, `pintiv-flutter/…`, `pintiv-capacitor/…` or `pintiv-kmp/…`), in place of iOS's
(and of the error report's fixed one; the images and thumbnails that load from pintiv's API host keep
iOS's, and Google and Apple sign-in's page opens with the in-app browser's own); the project settings, usage counts and "Where users may get stuck" requests carry the
package as `X-Pintiv-Platform` (`react_native`, `flutter`, `capacitor` or `kmp`) and its version as
`X-Pintiv-Sdk-Version`, with this SDK's version in `X-Pintiv-Native-Sdk-Version` and
`X-Pintiv-Os: ios`; and feedback's SDK version is the package's. Nothing about the person or the
device is added. What else a package can give the SDK is under "What is never sent", and an app
that uses this SDK directly sends none of it.

- **Project settings** (`GET /v1/sdk/config`), once a day for "Where users may get stuck" (after the
  app has been active 3 seconds, only while usage counts and `isEnabled` are on), every time feedback opens (`open()`, `pointOut`,
  `pinHere`, shake and the screenshot feedback prompt), and on a shake or system screenshot that may open
  feedback (not on an excluded screen, while feedback is open, or for the system's shake to undo;
  even when shake or the prompt then turns out to be off); when the floating button first shows in a
  launch; on each return to the foreground after feedback was first asked to open in this launch or
  while the floating button is on, whatever the settings' age; for "Is this fixed for you?"'s check
  (below); and for the intro tour (from the second visit, until its tip has shown, only when the app
  set no tour anchor; at most once a launch, and once a day after a fetch that worked). Bounded as
  under "Open feedback" (once settings are cached, none within 5 seconds of the last and 60 an hour
  at most; one at a time), except that "Is this fixed for you?"'s check asks again at once, at most
  twice, when the settings kept were fetched for someone else (only the 60 an hour bounds it). When the last answer came with an `ETag`, the request carries it as
  `If-None-Match`, and a `304` keeps the settings in use (the `ETag` is kept in memory only).
  Also, within about a second of a change saved in pintiv's dashboard, while the app is in the
  foreground (see the next item), at least 1 second apart and within the 60 an hour.
  Besides the project key and the install ID, its headers are the platform
  (`X-Pintiv-Platform: ios`), the SDK version (`X-Pintiv-Sdk-Version`) and the app's bundle ID
  (`X-Pintiv-App-Id`, left out when it isn't a plain bundle ID), and for App Review the kind of
  build (`X-Pintiv-Build`: `debug`, `testflight`, `internal` or `store`) and the app's version and
  build number (`X-Pintiv-App-Version`, `X-Pintiv-App-Build`). Also the identity token from
  `identify(token:)` and the sign-in session (`X-Pintiv-Session`), when there are any, on every
  project settings request ("Where users may get stuck"'s daily one included), for the person's own
  updates and "Is this fixed for you?"; for an open from a Send feedback button named with `placement:`, that name
  (`X-Pintiv-Placement`) and the screen name (`X-Pintiv-Screen`). Nothing else about the user, and
  nothing about the device or the OS.
- **Changes to the project settings** (`GET /v1/sdk/config/changes?since=<version>`), only while the
  app is in the foreground with pintiv configured and `isEnabled` on, and once settings already
  fetched say the server allows it: one request at a time, held by the server up to about 25 seconds
  and dropped after 60, cancelled at once when the app goes to the background, and after a failure
  asked again after a random wait up to a backoff from 1 second doubling to 60 (a `429`, a `401` or
  `403`, or the server's switch off stop it until settings fetched later allow it). It carries the
  project key, the install ID and the settings' version only (no identity token, no session).
- **App Review**, in tester builds only (never an App Store install) and while the project's
  setting is on: each screen's key (its `Pintiv.screen` name, else its view controller's class
  name) with the build (platform, version, build number, kind), then, only when pintiv's server
  asks for it, the screen's masked JPEG; and the taps that led from one screen to the next (the
  next screen's key and the tapped area as fractions of the screen). With the identity token when
  your app gave one, so testers are counted (never named); never the sign-in session, text read
  from the screen, or device details. Never over a network in Low Data Mode.
- **App Review's review pins**, in the same tester builds with App Review on, in pinned feedback once
  feedback was opened in the launch (whether or not pins are on): the screen's key and the build
  (platform, version and build number), to list the team's review pins on this screen of this
  build (`GET /v1/sdk/review-build/pins`); on one, the text of a reply the tester sends (text
  only: no images, no screenshot) and the reactions they add or take back on the pin or on one of
  its replies (any one emoji), each with the build (platform, version and build number). Like the
  pins requests below, they carry the identity token and the sign-in session when there are any,
  and they go over a network in Low Data Mode too, as the person's own Send does. The review pins
  and the replies on them, the team's included (each with its author's name and initials, as
  pintiv's server sends them), are shown, never stored.
- **Feedback**, when the user sends:
  - the comment, and the feedback type when one was set (the comment field no longer offers a type,
    so it stays at its default);
  - the screen name from `Pintiv.screen` (else the top view controller's class name), or null;
    while a sheet or full-screen cover is presented, the name given while it is on top, else the
    class name of the view controller on top of it;
  - the app version and build, the platform, the OS version, the device model identifier (for
    example `iPhone15,2`), the SDK version and the locale;
  - the context from `Pintiv.context`, when set;
  - the images the person attached, when any (up to 3, picked in the system's photo picker, shrunk
    and re-encoded as JPEGs with no metadata: no EXIF, GPS or maker notes);
  - with a screenshot only: the masked JPEG, the pin's position, the capture's size, orientation,
    scale, safe areas, whether the keyboard was up, and the Screenshot privacy level it was masked
    at (counted by pintiv, not stored);
  - which screenshot: pinned feedback captures the screen when it opens, and again each time the
    app scrolls under it and comes to rest (a drag and its fling, VoiceOver's scroll, or ‹ ›, an edge
    marker or a pin's thread moving the app so a pin shows). Each capture is masked in memory as
    Screenshot privacy says before any image exists, as the first one is (web fields and the views a
    package answers for are asked again for it). While the app moves, pintiv shows the live app under
    its tint and captures nothing; once it rests, the new screenshot replaces the one before, which is
    let go at once. A comment goes with the screenshot that was on show when its pin dropped (one
    brought back by Undo after a scroll, with the screen's new one). Screenshots that no comment is
    sent with never leave the device;
  - with pins on, what the pin points at: the view's accessibility identifier, or else its place
    in the app's view tree (the class names of its view controller and views, and a cell's
    section and row), the point within it, and the nearest scroll view (named the same way), its
    scroll position and its content size. Under pintiv's React Native package, a view without an
    accessibility identifier can be named by its `nativeID`, and a pin can take the nearest identified
    view behind the point; in a view a package answers for (below), the pin points at the element's
    key or identifier and its route (`content:<route>/<id>`) and, when the element is in a list
    that scrolls (pintiv's Flutter package says so), how far that list has scrolled
    (`content:<route>/scroll:/<axis>`, with the view's size). Never the text, labels or values on
    screen. At most 1 KB;
  - for a comment on the whole screen: `target: screen` in place of the pin, with no pin position
    and nothing it points at (no pin, no anchor); the screenshot, unless the person turned it off,
    and the rest go as for any comment;
  - with drawing on, the marks drawn on the screenshot (each mark's kind, color and points). Areas
    hidden with the hide tool are painted black into the image on the device and never sent on
    their own;
  - a random key per draft, so a retried send is never counted twice;
  - the identity token from `identify(token:)` and the sign-in session, when there are any.
- **Feedback saved offline**, later (see "Offline feedback"): the same request body, byte for byte,
  with its own idempotency key and the install ID it was saved with (its build kind header is the
  sending launch's). It goes only to the host it was saved
  for: with no identity token when it was made with none; with the same user's current identity
  token when it was made by an identified user; and with the current sign-in session only when it
  is the session it was made in or a newer one of the same person. Never over a network in Low
  Data Mode.
- **Pins, threads, replies and upvotes**: with pins on, while pinned feedback is open, the screen name and
  the filters chosen (Mine or All, app versions, time range, statuses, type) to list the screen's
  pins. Then, from a pin or from an item in My feedback (even with pins off): the thread the person
  opens (which marks its new replies seen), the text of a reply they send (and its images, up to
  3), their upvotes and reactions (any one emoji; when it was picked from the quick reactions or
  from the picker's Frequently used, search or full list, which of those),
  and, on their own feedback, the new text when they Edit it and Delete,
  and Delete on their own replies; on someone else's, a report with its reason (and its Undo) and
  Hide (that item's ID: the server hides its author for the person), and from My feedback the
  hidden people list and Show again. The images on their own comments and replies load from pintiv's API host, as My feedback's thumbnails do.
- **Similar feedback**, with that feature on, while the person types: the comment typed so far
  (once it is 3 words or more, after a short pause; up to 5,000 characters) and the screen
  name, to find similar feedback on that screen. It is sent before the person taps Send, and even
  if they never do. An upvote from that list is sent as an upvote. Upvote on the "Sounds like…"
  line sends only the upvote, instead of the comment: the comment, its pin and its screenshot
  aren't sent (Undo, for 5 seconds, takes the vote back).
- **My feedback**, with that feature on, when the chooser opens: a request for the person's own
  feedback. Opening an item's thread marks its new replies seen; a separate "seen" mark goes only
  when that thread didn't load. Thumbnails of their own
  screenshots load only from pintiv's API host, with no project key, install ID, token or cookie.
- **"Is this fixed for you?"**, only for a person who sent feedback the team then
  fixed and accepted: once the app has been active 3 seconds (never at launch), at most every 15
  minutes and only on an install that sent feedback or where the app identified a person or a
  pintiv sign-in is kept, the project settings request above, with the identity token and the
  sign-in session when there are any (`X-Pintiv-Session`, on every project settings request), which
  tell pintiv whose fix to ask about.
  The answer may carry one ask: the start of the person's own comment (140 characters at most), the
  report's ID, the version the fix shipped in and the report's details (when it was sent, the app
  version and screen it came from, and a signed link to its thumbnail that expires in minutes), kept
  in memory only. When the card shows, `POST /v1/sdk/fix-asks/{id}/shown` (no body), and the
  thumbnail, loaded once from that link on the API's own host with no key, token, session or
  cookie (never past its expiry, never retried; the link is never logged). Only from an older
  server that leaves a detail out, and with My feedback on, the person's own list (as My feedback
  reads it) for the card's thumbnail and date. The answer (`POST
  /v1/sdk/fix-asks/{id}/answer`, with the app's version): `fixed`, `not_now` (✕ or a tap
  outside the card) or `still_happening` with the text the person typed (optional, at most 1,000
  characters) and, when "Attach this screen" is left on, a JPEG of the screen behind the card
  (at most 1,600 pixels on its long side, without the keyboard; one over 2 MB is left out and the
  answer goes without it), masked in memory as Screenshot privacy says before it is encoded (never on a screen the app or
  the project excludes). It lands in their feedback's thread. The identity token and sign-in session
  go with both, when there are any.
- **The build kind** (the `X-Pintiv-Build` header), on the project settings request, each feedback
  sent, App Review's requests (review pins included), the pins, similar feedback and My feedback
  requests, and "Is this fixed for you?"'s shown and answer requests only:
  `debug`, `testflight`, `internal` (the app uses `.staging`) or `store`,
  so the API can tell test builds from store builds. TestFlight is told by the name of the app's
  receipt file; the file is never read.
- The identity token and the sign-in session, when there are any, go with each feedback sent and
  each pins (review pins included), similar feedback and My feedback request, so pintiv knows whose
  feedback is whose; so does each project settings request. App Review's screens and taps carry the
  identity token alone.
- **Sign-in**, only when the user signs in: the email address and the code they type; for Google
  and Apple, the provider gives pintiv the email address and, when it has one, the person's name.
  `reset()` asks pintiv to end the session for the project and host in use.
- **When pintiv itself hits an error** (`POST /v1/sdk/diagnostics`), only then: one report per
  error (its type, the part of pintiv and the place pintiv caught it) per launch, at most 10 a
  launch, a few seconds after the first time, in the
  background; never over a network in Low Data Mode, never retried (offline, it's dropped) and
  never stored. It holds only: `platform`
  (`ios`; under pintiv's React Native, Flutter, Capacitor or Kotlin Multiplatform SDK, that SDK's
  key: `react_native`, `flutter`, `capacitor` or `kmp`), `sdkVersion` (this SDK's, or under one of
  those SDKs, its own), `osName` (`iOS`) and `osVersion` (`26.5`), `kind` (the error's type, such
  as `NSInvalidArgumentException`, or a Swift error's type name), `where` (the part of pintiv:
  `start`, `open`, `button`, `shortcut`, `sheet`, `identity`, `outbox`, …), `stack` (one frame:
  pintiv's own file name, function and line where it was caught; never your code's, never a path),
  `count` (how many times it happened in the few seconds before the report went; later repeats in
  that launch aren't sent) and `severity` (`crash`: what pintiv was doing failed, and feedback is
  off until the next launch; this SDK sends no `warning` reports yet). No message (an exception's reason can
  hold your app's text), nothing about the app, the screen or the device beyond the iOS version,
  nothing about the person (no install ID, identity token, user ID or text) and no screenshot.
  `diagnostics: false` turns these reports off; pintiv still catches its errors and hides its
  button after one.

**What's sent.** Before sending, the person can open What's sent (the comment field's Screenshot):
it shows the exact image that will be sent, the same masked JPEG with their hidden areas painted
in, and the pin on it (no pin for a comment on the whole screen). They can hide more areas of the
screenshot, or turn it off and send text only: then no screenshot, pin, anchor, drawn marks or
screenshot details are sent (images they attached themselves still are).

**A comment on the whole screen** has no pin and no anchor: nothing says which element or spot it
is about, only `target: screen`.

### What is never sent

- Unmasked pixels: masks are part of the image before any image object exists, for every capture
  (pinned feedback's first one and each one after the app scrolls under it). If drawing or masking
  fails, there is no screenshot (after a scroll, pinned feedback goes on as text only).
- Windows marked `pintivExcludedFromCapture`, pintiv's own UI, and excluded screens.
- The system screenshot that triggers the screenshot feedback prompt: pintiv takes its own masked capture.
- Text, labels or values read from your views: the SDK never reads them (what the user types into
  pintiv is theirs to send). The screenshot shows the screen as it looks, minus the masked and
  hidden areas.
- Files, the photo library, contacts, location, motion data, the pasteboard, the advertising
  identifier or `identifierForVendor`: the SDK uses none of these APIs. Images a person attaches
  come from the system's photo picker, which runs outside your app and hands the SDK only the
  images picked (no photo library permission).
- Anything the SDK reads from your web pages (what a web view shows can be in the screenshot,
  unless it is masked as "Screenshot privacy" says). To cover password and one-time-code fields
  in web views, the SDK asks each web view it doesn't cover whole, before each screenshot, for
  those fields' boxes on screen. For fields inside closed shadow roots it adds the shadow-root
  watch, a short script, to the web view's `WKUserContentController`: when feedback first opens in
  a launch (to each web view in your app's windows then, hidden ones included, up to 20; pages
  loaded from then on have it), before a screenshot of a web view it asks if your app removed it,
  and when your app calls `Pintiv.prepareWebView(_:)`. It runs at the start of each page and
  each of its frames, in the page's own world, keeps the closed shadow roots the page makes (at
  most 1,000 a page) and, when the SDK asks, answers with their fields' boxes only: never a
  field's value, the page's text or its URL. It adds nothing to the page's content: the page's
  scripts can see only the functions it wraps (`attachShadow`, `attachInternals`,
  `setHTMLUnsafe`, `Document.parseHTMLUnsafe` and `document.open`, `write` and `writeln`; for the
  ones that take HTML it only checks whether the HTML declares a shadow root, and keeps none of
  it) and its listeners for its own randomly named events. It stores nothing and sends nothing: the boxes are used on the device to paint the masks. `webViewCoveredWhole`
  counts carry a reason only (below).
- Text from a view a cross-platform package answers for. pintiv's Capacitor plugin answers for
  its app's web view, pintiv's Flutter package for its Flutter views, and pintiv's Kotlin
  Multiplatform SDK for its Compose Multiplatform views (a Compose view with no answer, or with a
  dialog or popup layer inside it, is covered whole), which the SDK's own view
  walk can't see into: before each screenshot, the SDK asks it, through a hook that isn't public
  API, and it gives the SDK only boxes, keys and, for an element in a list that scrolls, that
  list's scroll offset. Masks: boxes to cover, as password and one-time-code fields (covered at
  every Screenshot privacy level), as card fields (covered at every level but Hide nothing; the
  Capacitor plugin sends them as password fields, so in its web view they stay covered at Hide
  nothing too) or as what the app marked private (covered at Hide sensitive fields). Anchors: what
  a pin can point at, an element's key or identifier and its route (a route template such as
  `/users/:id`), with its box. Never text, a field's value or a URL. Under the Flutter package, the
  intro tour also asks it for the box of a tip's anchor while one is on screen (waiting 0.25 s at
  most before each look): that box only places the tip and is never sent. The SDK waits 150 ms at most,
  with the main thread free, and covers the whole view when there's no usable answer: none in time,
  one that is stale, incomplete, still settling or from a newer protocol, a size that isn't the
  view's, a box that isn't a number, more than 500 masks, or a view still moving. A web view's
  password and one-time-code fields are covered too, whatever the answer says. With a usable answer,
  the rest of the page shows in the screenshot, as Masking says ("In an app built with pintiv's
  Capacitor plugin"). Answers are kept in memory only (the last one for each view, at most 20,
  replaced the next time that view is asked; one may stay until the app ends); only the anchor of
  the spot a person pins (with its list's scroll offset, when it has one) leaves the device, with
  their feedback (see "What is sent").
- What is typed in the emoji picker's search: it stays on the device, never kept (the counts carry
  only how many emoji it found). The picker's emoji are built into the SDK: it downloads nothing.
- Sample feedback. With a sandbox key (`pk_test_`), the sample pins, their threads, the 🔥 and the
  sample reply after Send are drawn on the device from text in the SDK (and the app's name): on
  screen only, never saved or sent. The feedback the person sends meanwhile goes as any other
  feedback, with nothing about the samples. Only the counts below (shown, opened, reply shown)
  reach pintiv.
- Events beyond the anonymous counts below ("What pintiv counts"): `onEventWithProperties` hands
  them to your app as they are. pintiv has no tracking or
  advertising code.
- Anything to the Ideas board: with "Show feedback options", its link opens in a Safari view
  (`SFSafariViewController`) exactly as set in the dashboard. pintiv adds no parameters, cookies
  or data. Like any web page, the board's site sees what a browser sends (the IP address, the
  user agent, and its own cookies from earlier visits in this app's Safari views). "Powered by
  pintiv" opens pintiv's website in Safari with fixed campaign tags only, nothing about the app or
  the person.

### What pintiv counts

Unless the app opts out, the SDK sends pintiv anonymous counts of its own feedback flow, so pintiv
can see where people stop and how long each step takes (`POST /v1/sdk/events`, to the `apiHost`
host). The `configure` call itself sends none (counts about saved feedback sent or deleted go
in the next batch), and no counts at all are sent while `isEnabled` is false.

- **The question after a release ("Does it work for you?"):** `reporterAskShown`, `reporterAskAnswered` (with `answer`: `fixed` or
  `still_happening`) and `reporterAskDismissed` (✕ or a tap outside), and in "Not yet"'s reply
  `reporterAskPreviewShown`, `reporterAskHideOpened` and `reporterAskHideUsed`; `replyNotSentOpenTapped`
  for Open on the notice that a reply wasn't sent. Never the image, where the boxes are, the comment,
  what was typed, the report or the version.
- **Which steps:** the events `onEventWithProperties` gives the app (feedback opened, pin placed, comment sheet
  shown, Send tapped, sent, cancelled, feedback saved offline, a tour tip shown, feedback edited
  or deleted, Report and Hide shown, used or failed (with the reason picked; never the comment or who), Hidden
  people and Show again, a web view covered whole, Sample feedback shown or opened and its
  reply shown, and in tester builds App Review's screen saved or skipped, a review pin's thread
  opened and the open-a-screen tip shown or dismissed, a kept comment offered, continued or
  discarded, the comment sheet closed, "Discard your comment?" shown and answered, the pin nudged, Upvote instead and its Undo, the reply dot shown and a new reply
  opened, a fixed pin opened, the update nudge shown, a bubble of pins spread, What's sent opened,
  a comment on the whole screen started and sent, an image attached or removed and the image limit
  reached, a reaction added or removed, the emoji picker opened or searched, pin mode scrolled, …), each with the
  time it happened. While feedback is open, each also says how many milliseconds since it opened,
  how it was opened (`button`, `placement` for a button named with `placement:` (never its name),
  `shake`, `pin_here`, `point_out` or `other`) and whether it has a
  screenshot (`0` or `1` screens); "Go to the screen" showing says how it was opened too. Cancel and
  Discard say the step feedback was left at (`pin`, `comment`, `draw` or `sending`).
  `updatesToggled` says only whether updates are on and how (`app` or `pintiv`), never the email.
  A few events
  carry a count, a yes/no or a fixed value: on `opened`, whether the app turned haptics on; the pins
  shown (and how they were placed); the pin scope (mine or all), the number of filters and which
  of them differ from the defaults (a yes or no for each, never a value); what a reaction was on
  (`feedback`, `reply` or `team_reply`) and where an upvote came from (`box`, the upvote box: 👍 is an ordinary reaction); that a
  pin was dropped again after the field was swiped down (`swipe_down`) or closed with its ×
  (`close_button`); on closing the comment sheet, how (`close_button` or `swipe_down`), whether the
  comment was kept and whether pin mode stays on (yes or no); the answer to "Discard your comment?"
  (`keep` or `discard`); where feedback was archived
  or restored from (`menu`, `toast` or `my_feedback`); which sample was opened (1 to 3); why a web
  view was covered whole (`timeout`, `script_error`, `js_off`, `loading`, `zoom`, `frame`,
  `closed_root` or `no_root_watch`; never a URL or anything from the page); why App Review skipped
  a screen (`lowData`, `excludedScreen`, `captureFailed`, `screenChanged`, `limit` or `refused`;
  never the screen's name); the reaction (its key for the five older ones, else the one emoji
  picked, skin tone included) and where it was picked (`long_press`, `frequent`, `search` or
  `picker`); how many pins a spread bubble held; the axis a pin-mode scroll moved along (`x` or `y`); where a comment on the whole screen started
  (`pill` or `voiceover`), where the screenshot was turned off (`preview`) and how many emoji an
  emoji picker search found (never what was typed); on an image attached, how many were added and how (`picker`), never the image; on a sent comment,
  its length as a range (such as `20-49`), whether it kept its screenshot, how many images it had
  (a count, never an image or anything from it) and whether it had drawing and updates; the
  similar feedback found; the drawing tool; the side "Go to the screen"'s pin moved to, and how many
  saved items were sent while it was open; the tour tip; how long saved feedback waited; why one was
  deleted.
- **The random install ID:** each batch carries the project key, the platform, the SDK version, the
  app's bundle ID and the same random install ID as every other request (a UUID made by the SDK,
  not a device or advertising identifier). pintiv's analytics get only a one-way hash of it with
  the app's ID, so one installation's counts can be grouped without saying whose they are; no IP
  address or location is passed on. `reset()` gives the install a new ID and drops the counts not
  yet sent.
- **Never:** comment or reply text, screenshots, images, screen names, the names of your buttons,
  the context, user IDs, the identity token, email addresses or names, URLs or anything from a web
  page.
- **How:** kept in memory only (at most 100 waiting; past that the oldest go), sent in batches every
  10 seconds while some wait (while feedback is open, at its close unless 50 wait), when feedback
  closes and when the app goes to the background (a short background task: no background mode). A
  batch that fails with no connection, `408`, `429` or `5xx` is tried once more, then dropped (when
  the server asks for a wait over 30 seconds, it is dropped at once and no counts are sent until
  then, an hour at most); any other refusal drops it at once. At most 60 requests an hour. Never
  over a network in Low Data Mode.
- **The opt-out:** `Pintiv.configure(projectKey: key, usageAnalytics: false)` sends none. On by
  default.

### Where users may get stuck

When the project's plan includes "Where users may get stuck" (`GET /v1/sdk/config` says
`stuckSignals: true`), the SDK counts, per screen and app version, where people struggle, and sends
the counts once a day (`POST /v1/sdk/stuck-signals`, to the `apiHost` host). **Counts only: no
screenshot, screen recording, video, text, tap position or user ID.**

- **When:** only while the app's `usageAnalytics` option is on (the default) and `isEnabled` is
  true, and the newest config the SDK has says `stuckSignals: true`. `configure(usageAnalytics:
  false)` or `isEnabled = false` stops it at once and deletes every count not yet sent; a config
  saying `false`, and a refusal of a batch (`403`: consent, an archived or switched-off app, a plan
  without it), do the same until a config says `true` again. Nothing runs at launch: it starts
  once the app has been active for 3 seconds (or feedback opens), when feedback saved offline is
  looked for.
  For it, the SDK asks for the project's settings once a day in the background (the request an
  open makes, with the identity token and sign-in session when there are any, never a button's name; none while `usageAnalytics` or
  `isEnabled` is off), and
  keeps the answer's `stuckSignals` for the next launch.
- **What is counted, per screen:**
  - **rage taps:** 3 or more taps within 1 second (a sliding second) within 40 points of each
    other, one per burst;
  - **taps with no response:** a tap on something that looks tappable (a `UIControl` such as a
    button, an image, or anything in a table or collection view's cell, a SwiftUI `List` row
    included) where nothing changes within 600 ms: no other screen or top view controller, no
    layer of the app's windows shown, hidden, faded, moved, scrolled, resized, turned, recolored,
    redrawn, added or removed, and no request started through `URLSession.shared` (the SDK
    registers a `URLProtocol` that only counts the requests it is asked about and handles none;
    requests through other sessions aren't seen, but usually change the screen). The state is
    compared with the one from the moment the finger went down, before the app (or the control's
    own highlight) changed anything. Left out: text fields and text views (a tap there takes the
    keyboard), and any tap within 1 second and 40 points of another (a double tap, or a rage tap,
    which counts as that);
  - **repeated backtracking:** moving between the same two screens 3 or more times within 60 seconds,
    counted on the screen the moves started from;
  - **sessions:** the sessions that showed the screen, and for the day, the sessions the
    installation had (a session ends after 30 minutes in the background, measured with the
    device's clock so time asleep counts; a new launch is a new session; one spanning midnight
    UTC counts on both days);
  - **elements:** for each screen, its top elements by rage taps and taps with no response (at
    most 5 sent): `id:` and the tapped view's `accessibilityIdentifier` (the nearest one up its
    superviews) when it is an identifier, else its view type (`UIButton`, `UITableViewCell`, …).
    An identifier is used when `id:` and it make a valid element ID: at most 256 characters with
    the `id:`, no 7 digits in a row, at most 24 `/`-separated parts, each of at most 64 of
    `A-Z a-z 0-9 _ . : -` (the first part includes the `id:`; each later one starts with a letter
    or `_`), with an optional index such as `[2]`. Anything else (a space, a `@`, other letters)
    falls back to the type. These are the same names pins on
    iOS use for their target (`id:StartButton`), so the dashboard matches a screen's counts to
    open feedback pinned on the same element of the same screen ("812 rage taps match #146").
    Never a title, label or any text a view shows.
- **Screens:** the `Pintiv.screen` name, else the top view controller's class name (without
  generic parameters). SwiftUI's hosting controllers (`UIHostingController`, its subclasses and
  SwiftUI's own navigation and sheet hosts) aren't counted under their class name, which would be
  one name for every SwiftUI screen: SwiftUI apps set `Pintiv.screen` on each screen. Screens are
  seen when a finger goes down, at a tap's 600 ms check and when the app sets `Pintiv.screen`. A name the API would refuse as text (an email, a number of 5
  digits or more, a token, a sentence of more than 6 words, characters other than letters, digits,
  spaces and `’ ' _ . - / & ( ) + ,`) is skipped, as are screens excluded from screenshots
  (`excludedScreens` and the project's list, kept from the last settings fetched until new ones
  come) and pintiv's own windows. A screen excluded after it was counted isn't sent either. Name screens, never people:
  "Chat with" and a person's name reads as a name, and would be counted under it.
- **SwiftUI:** a SwiftUI `Button` draws inside its hosting view, so its taps count as rage taps
  but not as taps with no response, and its element is the hosting view's type, unless it is
  backed by a UIKit view; in a `List` row, it is checked as the row's cell and named by the
  cell's type.
- **The batch:** for each finished UTC day, app version, project and API host (counts kept for
  another project key or host are never sent with this one, and are deleted): the day, the app's version and build
  (left out when they aren't version strings), the day's sessions, `consent` (`usageAnalytics`
  and `isEnabled`, both true) and up to 100 screens with their counts. The request carries the
  project key, the random install ID (used by the server only for its hourly limit, as a hash;
  never stored with the counts), the platform, the SDK version and the app's bundle ID. pintiv
  adds every installation's counts for a day into one row: no row is about one person or device.
- **How:** counted in memory (a lock and a few additions per tap) and written off the main thread
  every 30 seconds while counts change and when the app goes to the background, to
  `Application Support/pintiv/stuck-signals/counts.json` (excluded from backup, the app's default
  data protection). At most 8 days, 100 screens a day and 20 elements a screen (5 sent); counts
  stop at 100,000. Sent when feedback saved offline is looked for (the app active for 3 seconds, after a launch or
  a return to the foreground) for each day before today (UTC), one request at a time, never over a
  network in Low Data Mode or offline (the day waits). A day older than 7 days is deleted unsent.
- **At most once:** a batch has no ID, so one sent twice would count twice. The day is marked as
  sending on disk before its request goes (an app ended mid-send drops it at the next launch), and
  sent again only after an answer that says nothing was stored, `429` or a `5xx` (after its
  `Retry-After`, or 5 minutes doubling to 6 hours; at most 5 tries). A timeout, a lost connection
  or any other answer drops it: a day's counts may be a little low, never doubled.
- **Cost:** a tap on something that looks tappable costs about 0.5 ms on the main thread on a
  screen of 1,000 views, in a Debug build on the iPhone 17 simulator, for both looks at the app's
  windows' layers (one as the finger goes down, one 600 ms after the tap; at most 4,000 layers
  each, past which a tap is never counted as doing nothing). Other touches cost a dictionary
  update and, when the first finger goes down, a look at the top view controller.
  Nothing at all while it doesn't count.

### What the SDK keeps on the device

The SDK writes files only for feedback saved offline (and the keys of feedback deleted from a pin
just sent), for answers to "Is this fixed for you?" not sent yet, for a comment kept for "Continue your
comment?", for "Where users may get stuck"'s counts not yet sent and, in tester builds with App
Review on, for its screens that couldn't be sent yet.

- **Answers to "Is this fixed for you?" not sent yet** (`Application Support/pintiv/fix-answers`,
  in the same format as feedback saved offline): an answer is written there before it is sent, and
  stays when it found no connection, the server couldn't take it yet, or the identity token had
  expired: the ask's ID, the answer, the text typed with "Still happening", its masked JPEG when one
  was attached, the app's version, when it was answered, the project key, the API host, the install
  ID, one-way hashes (HMAC-SHA256, the saved feedback's key) of the identified user's ID and of the
  sign-in session, how many tries failed and when it may be tried again. Sent only from the same
  install and as the same person (an answer made with nobody identified goes with no identity), when
  the network comes back, the app is next in front for 3 seconds, or its wait after a failed try is
  over. At most 10 answers or 50 MB (the oldest go first), each for 7 days at most. Excluded from
  backups, with your app's default data protection, written and read off the main thread. Deleted
  when sent, when the server refuses it for good, after 8 failed tries, and on `reset()`.
  One flag in UserDefaults, `pintivSentFeedback`, says this install has sent feedback (so an install that never did makes no
  request for the ask); `reset()` removes it.
- **Feedback the person deleted from a pin just sent, before it landed**
  (`Application Support/pintiv/outbox.withdrawn/`): one empty file per such feedback, named by its
  idempotency key, so no resend (after a relaunch too) sends it; for one that landed anyway, the
  file holds its feedback ID until pintiv's server has deleted it. No text, no screenshot. At most 50
  files. Written off the main thread, beside the outbox and with its data protection.
- **Feedback saved offline** (`Application Support/pintiv/outbox` in your app's container), after a
  send that found no connection or that the server couldn't take yet, and, while a send is under
  way, the feedback being sent (removed when the send ends): each item's request as it would
  have been sent (the comment, the JPEG masked as Screenshot privacy says (at "Hide nothing", only password and one-time-code fields masked),
  the images the person attached (up to 3, already re-encoded with no metadata), the pin and what it points at, the drawn marks, the screen name, the context and the device details listed above), its idempotency key, when it was saved, the project
  key, the API host, the install ID it was saved under, the screenshot's size, a random mark of
  the app launch that saved it, one-way hashes (HMAC-SHA256 with the key
  below) of the identified user's ID, of the sign-in session and of the signed-in person (from
  their email address), a format version, how many sends failed, how many times its project key
  was refused, whether a send is under way, and
  when it may be tried again after a failed send. Never a token, and never an
  unmasked screenshot. At most 10 items or 50 MB (past that the oldest goes), each for 7 days at
  most. Excluded from backups, with your app's default data protection (its Data Protection
  entitlement, or iOS's default, until the device is first unlocked; with a stricter default, saved
  feedback can't be read while the device is locked and waits until it is unlocked), written and read
  off the main thread. Each item is deleted when it is sent, when the server refuses it for good
  or refuses its project key 4 times,
  on Discard, after 7 days, when the app sends to another host, when it can't be read (a damaged
  file, or its screenshot or an attached image missing or the wrong size). `reset()` doesn't delete it: each item still
  sends as its sender (see "Identify the user, and reset").
- **"Where users may get stuck"'s counts not sent yet** (`Application Support/pintiv/stuck-signals`
  in your app's container; see "Where users may get stuck" above): per UTC day, app version, project
  and API host, screen names, element IDs and counts only. At most 8 days; written off the main
  thread, excluded from backups. Deleted when sent (or after 5 failed sends), after 7 days, when
  usage counts or `isEnabled` are turned off, when the project's settings say it is off or the API
  refuses a batch, and when they belong to another project key or host.
- **App Review's dismissed tips** (user defaults, `dev.pintiv.reviewAsk.dismissed`), tester builds
  only: the version and build number of each build whose open-a-screen tip got "Got it", at most
  20. Nothing about the person or the screen. Deleted on `reset()`.
- **App Review's screens not sent yet** (`Application Support/pintiv/build-review`), tester
  builds only: each screen's JPEG, masked at least at Screenshot privacy's default level (Hide sensitive fields; the keyboard painted over),
  with the build (platform, version, build number, kind), the screen's key, the project key and API
  host, when it was saved and its size. No user ID, token or text from the screen. At most 20
  screens or 10 MB (past that the oldest goes), each for 7 days at most. Excluded from backups,
  with your app's default data protection, written and read off the main thread. Deleted when
  sent (or when pintiv's server already has the screen), when the server refuses it for good, after
  7 days, and on `reset()`. These screens aren't tied to a person: one saved here goes, when it is
  sent, with the identity token your app has given at that time, not the one it had when the
  screen was saved. Call `reset()` when the person using the app changes (it deletes them).
- **Keychain:** the sign-in session token, only after the user signs in, one per project and host
  (this app only, this device, never synced), and beside it a one-way hash of the signed-in
  person's email address (the address itself isn't kept), so saved feedback goes only with that
  person's session. `reset()` deletes them all; pintiv's server is asked
  to end only the one for the project and host in use. Before an answer to "Is this fixed for you?" is first saved, before feedback is first written to the outbox
  (at Send, which keeps it there while it uploads, or saved offline), before an identified person's
  comment is first kept for "Continue your comment?", or at the
  first pintiv sign-in (for the hash of the signed-in person), a random key for their one-way hashes (so a hash can't be matched against guessed user IDs off the
  device); `reset()` keeps it, for the saved feedback.
- **UserDefaults:**
  - the random install ID (a UUID, one per host; not a device or advertising identifier).
    `reset()` replaces the current host's;
  - the intro tour's state: the number of visits, which tips were seen or skipped, and the
    project's tour settings last read (on or off, the "where to find" words, whether shake was on,
    when they were read, and the project key and host they belong to). `reset()` starts it over;
  - the project's Appearance and branding, kept for the next launch;
  - where the person left "Go to the screen"'s pin (its side and height). `reset()` keeps it;
  - the last project settings' `stuckSignals` (on or off), the UTC day it was read, the project's
    excluded screens and a one-way hash of the project key and host (never the key itself);
  - one yes/no: whether nothing was set and no feedback was sent or saved since the last
    `reset()` (so a `reset()` with nothing to forget does nothing);
  - in tester builds, App Review's dismissed tips (above);
  - one yes/no, `pintivSentFeedback`: whether this install has sent feedback (so an install that
    never did asks nothing for "Is this fixed for you?"). `reset()` removes it;
  - the emoji picker's last picks (at most 16 emoji, for Frequently used) and its skin tone (0 to
    5), written once the picker is used and read only when it opens. `reset()` removes both.
- **Application Support/pintiv/draft:** one comment closed before Send (or whose send failed
  without being saved offline), for "Continue your comment?": its text, its screenshot as
  Screenshot privacy masked it (masks painted in; at "Hide nothing" only password and one-time-code
  fields are masked), its images, the pin and what it points at (or that
  it is on the whole screen), the drawing's marks, the feedback type, the screenshot's size,
  orientation, scale, safe areas, whether the keyboard was up and the Screenshot privacy level it
  was masked at, the screen's name, the updates choice, its idempotency key and times (and whether
  a send of it was tried), the project and host it belongs to, and a one-way hash of
  whose it is (as the saved feedback's). One at most, for
  24 hours from its last change. Excluded from backup, with the app's default data protection,
  written and read off the main thread. Deleted when sent, on Discard, after 24 hours (even if
  feedback never opens again), on `reset()`, on a project switch, when `identify(token:)` leaves
  an identified person, and when read by another project, host or person. After a switch to
  another host it stays on disk, offered only on the host it was written for, until it is read
  there or elsewhere, or its 24 hours are up.
- **In memory only:** the screenshot (one at a time: a scroll under pinned feedback replaces it with
  the new capture), the unsent draft while it is written (until it is sent,
  discarded or 24 hours old; one closed before Send is also kept on disk, above; a send that finds no
  connection moves it to the feedback saved offline), the identity token,
  the context, the cached project settings, the pin filters chosen, the similar feedback found,
  the pins shown on the screen and their threads (replies, reactions, the reply dot and "Fixed
  in"),
  the My feedback list and its thumbnails (at most 60), the images on the person's own comments and replies shown in a thread (at most 60), App Review's review pins and their threads,
  "Is this fixed for you?"'s ask (the start of the comment, the feedback's details and its
  thumbnail's link), the card's thumbnail and a "Still happening" screenshot until it is sent or
  saved, Sample feedback (and whether feedback was sent with the sandbox key in this launch, after which
  the samples don't show again), the web fields' boxes for a screenshot, a cross-platform package's
  last answer for each view it answers for (boxes, keys and routes; see "What is never sent"), and the
  anonymous counts not yet sent (at most 100). All of it goes when the app is terminated.
- **The Ideas board's website data:** when someone opens the board, iOS keeps that site's
  cookies and website data for the app's Safari views (in the app's container, apart from
  Safari's). iOS manages it, not the SDK, and `reset()` doesn't remove it.

### Privacy manifest

The package includes a privacy manifest (`PrivacyInfo.xcprivacy`, in the FeedbackNetwork target),
which Xcode adds to your app's privacy report:

- no tracking, and no tracking domains;
- collected, linked to the user, for App Functionality only, never for tracking: other user content
  (the comment, also while typing for similar feedback, the screenshot, drawn marks, replies (a
  tester's replies on review pins included), edits, and the text and screenshot of a "Still
  happening" answer to "Is this fixed for you?"), photos or videos (the images a person
  attaches to a comment or a reply, up to 3, picked in the system's photo picker),
  email address and name (only after the user signs in, or from your identity token), user ID
  (only when your app passes an identity token), product
  interaction (the screen name, the pin's position and what it points at, or that a comment is on
  the whole screen, upvotes, reactions (any one emoji, on feedback, replies and review pins) and
  filters) and
  other diagnostic data (device model, OS version, locale, app and SDK version, build kind);
- collected, linked to the user, for App Functionality and Analytics, never for tracking: device
  ID (the random install ID, sent with feedback and, as `X-Install-Id`, with the usage counts);
- collected, not linked to the user, for Analytics, never for tracking: product interaction
  (pintiv's anonymous counts of the feedback flow, "What pintiv counts" above, and "Where users may
  get stuck"'s per-screen counts; none with `usageAnalytics: false`);
- collected, not linked to the user, for App Functionality, never for tracking: other diagnostic
  data (pintiv's reports of its own errors, "When pintiv itself hits an error" above; none with
  `diagnostics: false`);
- two required-reason APIs: UserDefaults, reason `CA92.1` (the SDK's own keys in your app's
  defaults: the install ID per host, the kept Appearance and branding, the kept `stuckSignals`, the tour state,
  the pin's side and height, the emoji picker's last picks and skin tone, the reset marker, whether this install has sent feedback and App Review's dismissed tips), and the system boot time, reason `35F9.1` (`CACurrentMediaTime`, to time
  durations on the device; only durations leave it).

How you answer Apple's App Privacy questions is your call; the facts above are what the SDK
collects. Context you pass in `Pintiv.context` is yours to declare.

For the counts (the feedback flow's, and "Where users may get stuck"'s), App Store Connect's
**Product Interaction** gets the **Analytics** purpose, not
linked to the user and not used for tracking. App Store Connect asks once per data type whether it
is linked: the product interaction sent with feedback (the screen name and the pin) is linked, so
Product Interaction as a whole stays linked, with App Functionality and Analytics. **Device ID**
gets App Functionality and Analytics. With `usageAnalytics: false`, Analytics isn't a purpose of
either. **Photos or Videos** (the images a person attaches) gets App Functionality, linked to the user and not used for tracking, as Other User Content does.

"Not linked" for the counts depends on how they are kept. They carry the same random install ID as
feedback (`X-Install-Id`). pintiv counts them as not linked because it keeps them apart from
feedback: they go to product analytics under a keyed hash of the app's ID and the install ID, and
are never joined with identity, sign-in sessions or feedback content. `reset()` replaces the ID (unless nothing was set and no feedback was sent or saved since the
last reset). If
your app's own analytics joins pintiv's install ID to your users, answer accordingly.

The error reports are **Other Diagnostic Data**, for **App Functionality**, not linked to the user
and not used for tracking. The diagnostic data sent with feedback (device model, OS version,
locale, app version) is linked, so App Store Connect's one answer for Other Diagnostic Data stays
linked, for App Functionality. With `diagnostics: false`, no error reports are sent; the
diagnostic data sent with feedback stays.

## Support

Questions and problems: support@pintiv.com.

## License

Copyright 2026 pintiv. Licensed under the Apache License, Version 2.0: see [LICENSE](LICENSE) and
[NOTICE](NOTICE).
