import FeedbackNetwork
import SwiftUI

// My feedback's last row, "Hidden people" with its count, and the screen it opens: what hiding
// does, then each person with when they were hidden and Show again. And the empty list: what
// shows here, with one button, Leave feedback.

/// "Hidden people  1", the last row of My feedback, when the person hides anyone.
struct MyFeedbackHiddenPeopleLink: View {
    @ObservedObject var model: MyFeedbackModel
    /// The one color it needs, not the theme: a copy of a view copies what it stores.
    private let accent: UIColor

    init(model: MyFeedbackModel, theme: PintivTheme) {
        self.model = model
        accent = theme.accentText
    }

    @_optimize(size)

    var body: some View {
        if model.showsHiddenPeopleLink {
            Button { PintivFailSafe.run(.open) { model.openHiddenPeople() } } label: {
                HStack(spacing: 8) {
                    ModerationText(ModerationStrings.hiddenPeopleTitle, 15, .semibold, .subheadline, accent)
                    Self.count(model.hiddenPeople.count, accent: accent)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(ModerationStrings.hiddenPeopleLinkLabel(model.hiddenPeople.count)))
            .accessibilityHint(Text(ModerationStrings.hiddenPeopleLinkHint))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("pintiv.myFeedback.hiddenPeople")
            .onAppear { PintivFailSafe.run(.open) { model.hiddenPeopleLinkShown() } }
        }
    }
}

extension MyFeedbackHiddenPeopleLink {
    /// The count beside "Hidden people", in fixed-width digits, as the thread's counts are.
    static func count(_ count: Int, accent: UIColor) -> ModerationText {
        ModerationText("\(count)", 15, .semibold, .subheadline, accent, monospacedDigits: true)
    }
}

/// My feedback › Hidden people: the note, then each person.
struct MyFeedbackHiddenPeopleList: View {
    @ObservedObject var model: MyFeedbackModel
    private let themeRef: PintivThemeRef
    private var theme: PintivTheme { themeRef.theme }

    init(model: MyFeedbackModel, theme: PintivTheme) {
        self.model = model
        themeRef = PintivThemeRef(theme)
    }

    @_optimize(size)

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 14) {
                ModerationText(ModerationStrings.hiddenPeopleNote, 15, .regular, .subheadline, theme.onSurfaceVariant,
                               identifier: "pintiv.myFeedback.hiddenPeople.note")
                if model.hiddenPeople.isEmpty {
                    ModerationText(ModerationStrings.hiddenPeopleEmpty, 15, .regular, .subheadline,
                                   theme.onSurfaceVariant)
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
                let now = Date()
                ForEach(model.hiddenPeople) { person in
                    HiddenPersonRow(card: HiddenPersonCard(person: person, now: now, themeRef: themeRef) {
                        PintivFailSafe.run(.open) { model.showAgain(person) }
                    }, isWorking: model.showingAgain.contains(person.id), failed: model.showAgainFailed.contains(person.id))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
    }
}

/// One hidden person: their avatar, name and "Hidden Dec 26", and Show again, on a soft card.
/// With large text the button goes under the name.
private struct HiddenPersonRow: View {
    let card: HiddenPersonCard
    let isWorking: Bool
    let failed: Bool
    @Environment(\.sizeCategory) private var sizeCategory
    private var person: HiddenPerson { card.person }
    private var theme: PintivTheme { card.themeRef.theme }

    @_optimize(size)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 10) {
                    who
                    button
                }
            } else {
                HStack(spacing: 12) {
                    who
                    Spacer(minLength: 8)
                    button
                }
            }
            if failed {
                ModerationText(ModerationStrings.showAgainFailed, 14, .regular, .footnote, .systemRed,
                               identifier: "pintiv.myFeedback.hiddenPeople.failed")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(theme.surfaceContainer)))
    }

    @_optimize(size)

    private var who: some View {
        HStack(spacing: 10) {
            PinAvatar(author: .tester, byline: person.byline, theme: theme, diameter: 30, card: theme.surfaceContainer)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                ModerationText(person.byline.name, 16, .semibold, .callout, theme.onSurface)
                if let hiddenAt = person.hiddenAt {
                    ModerationText(ModerationStrings.hiddenOn(MyFeedbackDates.day(hiddenAt, now: card.now)), 14, .regular,
                                   .footnote, theme.onSurfaceVariant)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @_optimize(size)

    private var button: ModerationButton {
        ModerationButton(title: ModerationStrings.showAgain, look: .compact, isEnabled: !isWorking, isBusy: isWorking,
                         theme: theme, identifier: "pintiv.myFeedback.hiddenPeople.showAgain",
                         label: "\(ModerationStrings.showAgain), \(person.byline.name)",
                         hint: ModerationStrings.showAgainHint, action: card.onShowAgain)
    }
}

/// Nothing sent yet: "Nothing here yet" and what shows here on a soft card, then Leave feedback
/// (when the host can open feedback from here).
struct MyFeedbackEmptyState: View {
    @ObservedObject var model: MyFeedbackModel
    private let themeRef: PintivThemeRef
    private var theme: PintivTheme { themeRef.theme }

    init(model: MyFeedbackModel, theme: PintivTheme) {
        self.model = model
        themeRef = PintivThemeRef(theme)
    }

    @_optimize(size)

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                ModerationText(MyFeedbackStrings.emptyTitle, 18, .semibold, .headline, theme.onSurface, isHeader: true)
                ModerationText(MyFeedbackStrings.emptyMessage, 15, .regular, .subheadline, theme.onSurfaceVariant)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(theme.surfaceContainer)))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pintiv.myFeedback.empty")
            if model.onLeaveFeedback != nil {
                ModerationButton(title: MyFeedbackStrings.leaveFeedback, look: .filled, theme: theme,
                                 identifier: "pintiv.myFeedback.leaveFeedback",
                                 hint: MyFeedbackStrings.leaveFeedbackHint) {
                    PintivFailSafe.run(.open) { model.leaveFeedback() }
                }
                .onAppear { PintivFailSafe.run(.open) { model.leaveFeedbackShown() } }
            }
        }
    }
}

/// What a hidden person's row shows and does, behind one reference: the row keeps it (and its two
/// states) instead of each of these (a copy of a view copies each thing it stores).
private final class HiddenPersonCard {
    let person: HiddenPerson
    let now: Date
    let themeRef: PintivThemeRef
    let onShowAgain: () -> Void

    init(person: HiddenPerson, now: Date, themeRef: PintivThemeRef, onShowAgain: @escaping () -> Void) {
        self.person = person
        self.now = now
        self.themeRef = themeRef
        self.onShowAgain = onShowAgain
    }
}

/// The theme behind one reference, for a view to keep: a copy of a view copies each thing it
/// stores, and the theme is many colors.
final class PintivThemeRef {
    let theme: PintivTheme

    init(_ theme: PintivTheme) {
        self.theme = theme
    }
}
