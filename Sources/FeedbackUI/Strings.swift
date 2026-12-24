import CoreGraphics
import Foundation

/// The words pintiv's UI shows and reads out, as the approved frames have them. English only for
/// now.
enum PintivStrings {
    // Feedback mode.
    static let cancel = "Cancel"
    static let cancelHint = "Closes feedback. Nothing is sent."
    static let noScreenshot = "No screenshot"
    static let noScreenshotHint = "Continues without a screenshot."
    static let pill = "Tap anywhere to leave feedback"
    /// The pill while the pin waits to drop again (after the sheet's ×, its grabber or a swipe down).
    static let redropPill = "Your comment is kept. Tap where to pin it."
    static let canvasLabel = "Screenshot of this screen"
    static let canvasHintNoPin = "Double-tap to place a pin in the center. Pinch to zoom."
    static let canvasHintPinned = "Swipe up or down for actions that move the pin."
    static let pinLabel = "Pin"
    static let pinHint = "Drag to move. Touch and hold to remove."
    static let placePinAtCenter = "Place pin in the center"
    static let moveUp = "Move pin up"
    static let moveDown = "Move pin down"
    static let moveLeft = "Move pin left"
    static let moveRight = "Move pin right"
    static let removePin = "Remove pin"
    static let pinPlacedAnnouncement = "Pin placed"
    static let pinRemovedAnnouncement = "Pin removed"
    static let floatingButton = "Send feedback"
    static let floatingButtonHint = "Opens feedback on this screen. Drag to move the button."

    // The chooser (its rows' words from the Send feedback buttons card), when
    // the project lets people choose or a button asks first. The server's title and subtitle
    // replace these when sent.
    static let chooserTitle = "Feedback"
    static let chooserSubtitle = "Help make this app better."
    static let chooserCaptureTitle = "Point at the app"
    static let chooserCaptureSubtitle = "Tap a spot in the app and leave a comment."
    static let chooserCaptureHint = "Closes this sheet so you can drop a pin."
    static let chooserIdeasTitle = "Explore ideas"
    static let chooserIdeasSubtitle = "Suggest improvements and vote on ideas."
    static let chooserLinkHint = "Opens in a Safari view. pintiv sends nothing with it."
    static let chooserClose = "Close"
    static let chooserCloseHint = "Closes this sheet."

    /// Shown after an ⓘ, under the options when there is a link option: "The ideas board opens in
    /// a browser inside the app." for the default title (which already says what it opens), else
    /// "{the server's title} opens the community feedback board."
    static func chooserLinkNote(_ linkTitle: String) -> String {
        linkTitle == chooserIdeasTitle ? chooserDefaultLinkNote : "\(linkTitle) opens the community feedback board."
    }
    static let chooserDefaultLinkNote = "The ideas board opens in a browser inside the app."

    // Go to the screen.
    static let pickScreenHintStep1 = "1. Navigate to the screen you want"
    static let pickScreenHintStep2 = "2. Then tap this icon to drop feedback"
    static let pickScreenHint = pickScreenHintStep1 + "\n" + pickScreenHintStep2
    /// After a drag left pin mode to scroll.
    static let pickScreenScrollHintStep1 = "1. Scroll or go to the screen you want"
    static let pickScreenScrollHint = pickScreenScrollHintStep1 + "\n" + pickScreenHintStep2
    /// Pin mode's VoiceOver action: the same switch as a drag.
    static let scrollAppFirst = "Scroll the app first"
    static let pickScreenPin = "Send feedback on this screen"
    static let pickScreenPinHint = "Takes a screenshot of the screen on show."
    static let pickScreenClose = "Remove the pin"
    static let pickScreenCloseHint = "Removes pintiv’s pin. Nothing more is sent."
    static let pickScreenMoveLeft = "Move to left side"
    static let pickScreenMoveRight = "Move to right side"

    // The composer.
    static let thumbnailLabel = "Screenshot with your pin"

    // Screenshot review.
    static let reviewTitle = "Review screenshot"
    static let reviewClose = "Close"
    static let reviewCloseHint = "Closes the review without changes."
    static let reviewDone = "Done"
    static let hiddenByApp = "Hidden by the app"
    static let hiddenByYou = "Hidden by you · tap to undo"
    static let hiddenByYouLabel = "Hidden by you"
    static let hiddenByYouHint = "Double-tap to show this area again."
    static let reviewNote = "Black boxes are removed before anything is sent."
    static let hideArea = "Hide an area"
    static let hideAreaHint = "Then drag across the screenshot to cover the area."
    static let hideAreaActive = "Drag to hide"
    static let removeScreenshot = "Remove screenshot"
    static let removeScreenshotHint = "Sends your feedback without the screenshot."
    static let reviewDraw = "Draw"
    static let reviewDrawHint = "Closes the review and opens the drawing tools."
    static let areaHiddenAnnouncement = "Area hidden"
    static let maxAreasHidden = "You can hide up to 50 areas. Tap one to undo it first."
    static let areaShownAnnouncement = "Area shown again"
    static let screenshotRemovedAnnouncement = "Screenshot removed"
    static let hideAreaVoiceOver = "Swipe up or down on the screenshot for actions that hide part of it."
    static let hideTopThird = "Hide the top third"
    static let hideMiddleThird = "Hide the middle third"
    static let hideBottomThird = "Hide the bottom third"

    // Offline.
    static let savedOffline = "Saved on your device. We'll send it when you're back online."
    /// Online, but the server couldn't take an answer to "Is this fixed for you?" now (`429`,
    /// `5xx`): saved, and it tries again. Reports sent while online never show it.
    static let savedRetryLater = "Saved. Sends in a little while."
    /// "2 saved reports sent", "1 saved report sent".
    static func savedReportsSent(_ count: Int) -> String {
        "\(count) saved \(count == 1 ? "report" : "reports") sent"
    }
    /// "Waiting to send · 2".
    static func waitingToSendHeader(_ count: Int) -> String { "Waiting to send · \(count)" }
    static let waitingToSendAccessibilityHeader = "Waiting to send"
    static let sentHeader = "Sent"
    static let waitingToSend = "Waiting to send"
    static let sendsWhenOnline = "Sends when you're back online"
    static let discard = "Discard"
    static let discardSavedAccessibility = "Discard this saved report"
    static let discardSavedTitle = "Discard this report?"
    static let discardSavedMessage = "It hasn't been sent."
    /// A saved report's age: "Just now", "5 min ago", "3 hr ago", "1 day ago", "2 days ago".
    static let justNow = "Just now"
    static func minutesAgo(_ minutes: Int) -> String { "\(minutes) min ago" }
    static func hoursAgo(_ hours: Int) -> String { "\(hours) hr ago" }
    static func daysAgo(_ days: Int) -> String { days == 1 ? "1 day ago" : "\(days) days ago" }
    /// The same, as VoiceOver reads it: "5 minutes ago".
    static func minutesAgoSpoken(_ minutes: Int) -> String { minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago" }
    static func hoursAgoSpoken(_ hours: Int) -> String { hours == 1 ? "1 hour ago" : "\(hours) hours ago" }

    // Sign-in for updates, and its code step.
    static let signInTitle = "Get updates on this"
    static let signInBody = "Sign in so the team can reply. We’ll email you when your feedback gets a reply or changes status."
    static let continueWithGoogle = "Continue with Google"
    static let continueWithApple = "Continue with Apple"
    static let or = "or"
    static let emailLabel = "Email"
    static let emailPlaceholder = "name@example.com"
    static let emailMeACode = "Email me a code"
    static let notNow = "Not now"
    static let signInFooter = "We only use your email for updates about your feedback."
    static let codeTitle = "Enter your code"
    static let codeLabel = "Code"
    static let codePlaceholder = "6-digit code"
    static let verify = "Continue"
    static let useAnotherEmail = "Use a different email"
    static let resendCode = "Send a new code"
    static let signInFailed = "Couldn’t sign in. Try again."
    static let codeInvalid = "That code didn’t work. Check it and try again."
    static let emailInvalid = "Enter a valid email address."
    static let signedInAnnouncement = "Signed in. You’ll get updates on this."
    static let providerHint = "Opens a secure sign-in page."
    static let emailMeACodeHint = "Sends a sign-in code to this address."
    static let verifyHint = "Signs you in with this code."
    static let verifyDisabledHint = "Enter the 6-digit code first."
    static let useAnotherEmailHint = "Goes back to change the address."
    static let resendCodeHint = "Emails you a new code."
    static let notNowHint = "Goes back to your feedback without signing in."
    static let newCodeSentAnnouncement = "A new code was sent."
    static let inProgress = "In progress"

    /// "We sent a 6-digit code to name@example.com." Shown on screen only; never logged.
    static func codeBody(_ email: String) -> String {
        "We sent a 6-digit code to \(email). It works for 10 minutes."
    }

    // Pin mode with pins on; Mine and All are the filters sheet's Show row.
    static let pinsScopeMine = "Mine"
    static let pinsScopeAll = "All"
    static let filters = "Filters"
    static let filtersHint = "Opens the filters for the pins."
    static let pinThreadHint = "Opens its thread."
    static let markerHint = "Opens the first one’s thread."
    static let stepperLabel = "Pins"
    static let stepperHint = "Swipe up or down to step through the pins."
    static let previousPin = "Previous pin"
    static let nextPin = "Next pin"

    /// "Filters, 2 on", or "Filters" when none is on.
    static func filtersLabel(on count: Int) -> String { count > 0 ? "\(filters), \(count) on" : filters }

    /// What the person's own pins show instead of their number.
    static let yourPinMark = "Y"

    /// "Pin 2: Smooth pursuits starts…", or "Your pin 2: …" for the person's own.
    static func pinThreadLabel(number: Int, preview: String, mine: Bool = false) -> String {
        let name = mine ? "Your pin \(number)" : "Pin \(number)"
        let trimmed = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? name : "\(name): \(trimmed)"
    }

    /// "↑ 3 above" and "↓ 2 below" (the edge markers).
    static func markerAbove(_ count: Int) -> String { "↑ \(count) above" }
    static func markerBelow(_ count: Int) -> String { "↓ \(count) below" }

    /// "3 pins above", "1 pin below", as VoiceOver reads the markers.
    static func markerLabel(_ count: Int, above: Bool) -> String {
        "\(count) \(count == 1 ? "pin" : "pins") \(above ? "above" : "below")"
    }

    /// "2 of 5".
    static func stepperValue(_ number: Int, of total: Int) -> String { "\(number) of \(total)" }

    /// "5 pins", before one is chosen.
    static func stepperNone(_ total: Int) -> String { "\(total) \(total == 1 ? "pin" : "pins")" }

    /// "Pin at 42% across, 17% down."
    static func pinValue(_ position: CGPoint) -> String {
        let x = Int((position.x * 100).rounded())
        let y = Int((position.y * 100).rounded())
        return "\(x)% across, \(y)% down"
    }
}
