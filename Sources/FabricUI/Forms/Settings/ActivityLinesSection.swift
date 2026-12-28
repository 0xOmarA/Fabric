internal import FabricStrings
package import FabricSync
package import SwiftUI

/// The words of the activity line choices (DESIGN 3.8.8.1): each kind's Settings row and help, its label in a
/// conversation's sheet, and the sheet's choices.
nonisolated package enum ActivityLineCopy {
    /// Settings' checkbox title of `kind`.
    package static func settingsTitle(_ kind: ActivityLineKind) -> String {
        switch kind {
        case .joinsAndLeaves: L10n.settingsActivityJoins()
        case .profileChanges: L10n.settingsActivityProfiles()
        case .removalsAndBans: L10n.settingsActivityRemovals()
        case .conversationChanges: L10n.settingsActivityConversation()
        case .pins: L10n.settingsActivityPins()
        case .deletedMessages: L10n.settingsActivityDeleted()
        case .unsupported: L10n.settingsActivityUnsupported()
        }
    }

    /// Settings' help line of `kind`, where it has one.
    package static func settingsHelp(_ kind: ActivityLineKind) -> String? {
        switch kind {
        case .joinsAndLeaves: L10n.settingsActivityJoinsHelp()
        case .removalsAndBans: L10n.settingsActivityRemovalsHelp()
        case .conversationChanges: L10n.settingsActivityConversationHelp()
        case .profileChanges, .pins, .deletedMessages, .unsupported: nil
        }
    }

    /// The conversation sheet's label of `kind`.
    package static func label(_ kind: ActivityLineKind) -> String {
        switch kind {
        case .joinsAndLeaves: L10n.activityKindJoins()
        case .profileChanges: L10n.activityKindProfiles()
        case .removalsAndBans: L10n.activityKindRemovals()
        case .conversationChanges: L10n.activityKindConversation()
        case .pins: L10n.activityKindPins()
        case .deletedMessages: L10n.activityKindDeleted()
        case .unsupported: L10n.activityKindUnsupported()
        }
    }

    /// The sheet's choice `choice`, the first naming what Settings holds now (`setting`).
    package static func choice(_ choice: ActivityLineChoice, settings setting: ActivityLineSetting) -> String {
        switch (choice, setting) {
        case (.sameAsSettings, .show): L10n.activityChoiceSameShown()
        case (.sameAsSettings, .hide): L10n.activityChoiceSameHidden()
        case (.alwaysShow, _): L10n.activityChoiceAlwaysShow()
        case (.alwaysHide, _): L10n.activityChoiceAlwaysHide()
        }
    }

    /// The section's title.
    package static var title: String { L10n.settingsActivityTitle() }
    /// The section's description.
    package static var description: String { L10n.settingsActivityDescription() }
    /// The line under read-only rows a newer build wrote.
    package static var newerVersion: String { L10n.settingsActivityNewerVersion() }
    /// The line under a checkbox whose write the server refused.
    package static var writeFailed: String { L10n.settingsActivityWriteFailed() }
    /// The line in place of the section for a guest.
    package static var guest: String { L10n.settingsActivityGuest() }
}

/// A conversation's choice for one kind, as its sheet's pop-up offers it (DESIGN 3.8.8.5).
nonisolated package enum ActivityLineChoice: Int, Sendable, Hashable, CaseIterable {
    /// No override: Settings decides.
    case sameAsSettings
    case alwaysShow
    case alwaysHide

    /// The choice an override (or none) is.
    package init(_ override: ActivityLineOverride?) {
        switch override {
        case nil: self = .sameAsSettings
        case .alwaysShow?: self = .alwaysShow
        case .alwaysHide?: self = .alwaysHide
        }
    }

    /// The override this choice stores; none for Same as Settings.
    package var override: ActivityLineOverride? {
        switch self {
        case .sameAsSettings: nil
        case .alwaysShow: .alwaysShow
        case .alwaysHide: .alwaysHide
        }
    }
}

/// What Settings' activity section shows for the chosen account (DESIGN 3.8.8.4, 3.8.8.8).
nonisolated package enum ActivityLinesSectionFacts: Sendable, Hashable {
    /// Not read yet: the section's rows are not drawn.
    case reading
    /// The account's choices, with the kind whose last write the server refused.
    case rows(ActivityLineSettings, refused: ActivityLineKind?)
    /// A guest: the section gives way to one line.
    case guest
}

/// What Settings' activity section asks for.
nonisolated package enum ActivityLinesSettingsAction: Sendable, Hashable {
    /// Settings' choice of `kind` changed.
    case set(ActivityLineKind, ActivityLineSetting)
    /// Try Again under the refused row: the same choice once more.
    case retry(ActivityLineKind)
}

/// Settings' activity section for one account: its facts, and the actions the composition carries out.
@MainActor
@Observable
package final class ActivityLinesSettingsModel {
    /// The facts shown.
    package private(set) var facts: ActivityLinesSectionFacts
    /// Carries out an action.
    package let perform: (ActivityLinesSettingsAction) -> Void

    package init(facts: ActivityLinesSectionFacts, perform: @escaping (ActivityLinesSettingsAction) -> Void) {
        self.facts = facts
        self.perform = perform
    }

    /// The composition read new facts.
    package func show(_ facts: ActivityLinesSectionFacts) {
        if facts != _facts { self.facts = facts }
    }
}

/// Settings › Messages & media › Activity in conversations (DESIGN 3.8.8.4): one checkbox per kind of activity line,
/// checked while the kind shows; a change applies at once on this Mac and is sent to the account's data. A choice the
/// server refused puts its checkbox back and says so under it with Try Again; a document a newer build wrote leaves the
/// rows read-only with a line saying why. The title and description read "Activity in conversations" and "Each
/// conversation can be set differently in its details." A guest sees only the guest line.
struct ActivityLinesSection: View {
    /// The account's section.
    let model: ActivityLinesSettingsModel

    var body: some View {
        switch model.facts {
        case .reading:
            Self.pending(SettingsCopy.accountLoading)
        case .guest:
            PrefsText(ActivityLineCopy.guest, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        case .rows(let settings, let refused):
            PrefsSection(ActivityLineCopy.title, description: ActivityLineCopy.description) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(ActivityLineKind.allCases, id: \.self) { kind in
                        Self.row(kind, isOn: Binding(
                            get: { settings.setting(of: kind) == .show },
                            set: { on in model.perform(.set(kind, on ? .show : .hide)) }))
                        if refused == kind {
                            PrefsErrorLine(ActivityLineCopy.writeFailed) { model.perform(.retry(kind)) }.padding(.bottom, 8)
                        }
                    }
                    if settings.origin == .newerVersion {
                        PrefsText(ActivityLineCopy.newerVersion, role: .prefsHelp, colour: .fixed(.metaText))
                    }
                }
                .disabled(settings.origin == .newerVersion)
            }
        }
    }

    /// This section ends the scroll view. Keep its wrapped height during a first read so
    /// switching accounts doesn't push the selector down. Expose no choices until they load.
    static func pending(_ message: String) -> some View {
        PrefsSection(ActivityLineCopy.title, description: ActivityLineCopy.description) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ActivityLineKind.allCases, id: \.self) { kind in
                    row(kind, isOn: .constant(false))
                }
            }
            .hidden()
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                PrefsText(message, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
        }
    }

    private static func row(_ kind: ActivityLineKind, isOn: Binding<Bool>) -> some View {
        PrefsCheckboxRow(ActivityLineCopy.settingsTitle(kind), help: ActivityLineCopy.settingsHelp(kind), isOn: isOn)
    }
}

/// What Messages & media shows in the place of its activity section.
@MainActor
package enum ActivityLinesSectionChoice {
    /// Nothing: the window does not offer the activity line choices yet.
    case notOffered
    /// The sign-in line: no account is signed in.
    case noAccount
    /// A selected account, whose activity settings may still be opening.
    case account(AccountContents)

    /// The part of the pane beneath the selected account.
    package enum AccountContents {
        /// The same opening or unavailable sentence as the account's other panes.
        case waiting(String)
        /// The chosen account's rows.
        case ready(ActivityLinesSettingsModel)
    }
}
