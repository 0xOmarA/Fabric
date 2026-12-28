package import FabricCore
package import FabricPlatform
package import FabricPresentation
package import Foundation
internal import FabricComponents
internal import SwiftUI

/// Models and actions for a destination in Preferences. The content column owns its rendered view.
@MainActor
package enum SettingsPaneBody {
    /// The selected account's editable profile.
    case accountInformation(AccountFormModel, settings: SettingsModel? = nil)
    /// The devices that belong to this account.
    case devices(SessionsModel, confirm: PresentSettingsConfirmation = { _, answer in answer(false) },
                 signInCode: SignInCodePresentation? = nil, open: (URL) -> Void)
    /// Configuration for the account's servers.
    case serverSettings(AccountFormModel)
    /// Account notification rules and delivery.
    case notifications(NotificationSettingsModel, actions: any BannerActions, settings: SettingsModel)
    /// A pending or unsuccessful notification settings read.
    case notificationReadState(NotificationPaneReadState, settings: SettingsModel, retry: (() -> Void)? = nil)
    /// The resolved appearance and theme controls.
    case appearance(SettingsLocalModel, themes: ThemeSettingsModel)
    /// Message, media and transcript preferences for the selected account.
    case messagesAndMedia(SettingsLocalModel, activity: ActivityLinesSectionChoice, settings: SettingsModel)
    /// The keyboard shortcut editor.
    case keyboardShortcuts
    /// Call preferences on this Mac.
    case calls(SettingsLocalModel)
    /// Privacy, blocked identities and encryption.
    case privacy(PrivacyPaneModel, settings: SettingsModel, chooser: any FileChoosing, avatars: (any RoomAvatarImages)? = nil,
                 presentTransfer: PresentSettingsKeyTransfer? = nil)
    /// Requests for application access.
    case agents(AgentsPaneModel)
    /// Local account usage, retained files and their independent remedies.
    case storage(StorageSettingsModel, local: SettingsLocalModel, accounts: [StorageAccountFigures], remeasure: (AccountKey) -> Void = { _ in },
                 warning: HealthCard? = nil, bannerActions: (any BannerActions)? = nil,
                 confirm: PresentSettingsConfirmation = { _, answer in answer(false) },
                 picture: (AccountKey) -> (MxcUri?, (any RoomAvatarImages)?) = { _ in (nil, nil) })
    /// Sync progress and coverage for the selected account.
    case sync(SyncPageWatch, settings: SettingsModel)
    /// Update status and available actions on this Mac.
    case softwareUpdates(UpdateCoordinator?, open: (URL) -> Void)
    /// Assistive presentation preferences.
    case accessibility(SettingsLocalModel)
    /// Diagnostic log export and file selection.
    case advanced(logs: LogExportModel, chooser: any FileChoosing)
    /// Feedback before the account's form can be shown.
    case line(String)

    /// Rendered only inside the column that supplies the width and scrolling region.
    @ViewBuilder fileprivate func rows(in scroll: ScrollViewProxy) -> some View {
        switch self {
        case .accountInformation(let form, let settings):
            AccountInformationTab(model: form, settings: settings)
        case .devices(let sessions, let confirm, let signInCode, let open):
            SessionsView(model: sessions, open: open, confirm: confirm, signInCode: signInCode)
        case .serverSettings(let form):
            ServerSettingsTab(model: form)
        case .notifications(let model, let actions, let settings):
            NotificationSettingsView(model: model, actions: actions, accountPicker: .whenNeeded(for: settings))
        case .notificationReadState(let state, let settings, let retry):
            NotificationPaneUnavailable(state: state, accountPicker: .whenNeeded(for: settings), retry: retry)
        case .appearance(let model, let themes):
            AppearancePane(model: model, themes: themes)
        case .messagesAndMedia(let model, let activity, let settings):
            MessagesAndMediaPane(model: model, activity: activity, accountPicker: .whenNeeded(for: settings))
        case .keyboardShortcuts:
            ShortcutSettingsView(scroll: scroll)
        case .calls(let model):
            CallsPane(model: model)
        case .privacy(let model, let settings, let chooser, let avatars, let transfer):
            PrivacyPane(model: model, accountPicker: .whenNeeded(for: settings), chooser: chooser, avatars: avatars, presentTransfer: transfer)
        case .agents(let model):
            AgentsPane(model: model)
        case .storage(let model, let local, let accounts, let remeasure, let warning, let actions, let confirm, let picture):
            let storage = StoragePane(model: model, accounts: accounts, remeasure: remeasure, warning: warning, bannerActions: actions, confirm: confirm, picture: picture)
            PrefsSectionStack {
                SettingsListPage(sections: storage.sections, warning: warning, warningAction: storage.warningAction)
                PrefsSection(StorageCopy.mediaCache, description: StorageCopy.mediaCacheScope) {
                    MediaCacheRow(model: local)
                }
            }
        case .sync(let watch, let settings):
            SyncPane(watch: watch, accountPicker: .whenNeeded(for: settings))
        case .softwareUpdates(let updates, let open):
            SoftwareUpdatesPane(updates: updates, open: open)
        case .accessibility(let model):
            AccessibilityPane(model: model)
        case .advanced(let logs, let chooser):
            PrefsSection(LocalPaneCopy.logs, description: LocalPaneCopy.logsHelp, leads: true) {
                LogExportRows(model: logs, chooser: chooser)
            }
        case .line(let text):
            PrefsText(text, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }
}

/// A section of a Preferences list page carries its stable identity, list and local feedback.
struct SettingsListSectionContent<ID: Hashable>: Identifiable {
    /// The section's identity across refreshes.
    let id: ID
    /// The visible heading.
    let title: String
    /// Optional instructions before the list.
    var description: String?
    /// The populated or empty list, absent during a failed or pending read.
    let list: PrefsList?
    /// Feedback that belongs directly after this list.
    var feedback: SettingsSectionFeedback?
}

/// The roles of the messages that can accompany a section.
enum SettingsSectionFeedback {
    /// An explanation in place of a list.
    case description(String)
    /// Supporting information after a completed operation.
    case help(String)
    /// Work in progress or an outcome with its recovery action.
    case status(String, PrefsButton?)
}

/// The content column grants this renderer the width of the page.
private struct SettingsListPage<ID: Hashable>: View {
    /// Sections in reading order.
    let sections: [SettingsListSectionContent<ID>]
    /// The account warning, when present.
    let warning: HealthCard?
    /// The current action for that warning.
    let warningAction: StateAction?

    /// The column owns each section, its divider and the group's total height.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let warning {
                PrefsBannerRow(kind: warning.kind, text: BannerText(title: warning.title, body: warning.body), action: warningAction)
                    .id(warning.title + warning.body)
            }
            ForEach(sections) { section in
                if section.id != sections.first?.id { PrefsSectionDivider() }
                PrefsListSection(section.title, description: section.description, list: section.list) {
                    switch section.feedback {
                    case .description(let text): PrefsText(text, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    case .help(let text): PrefsText(text, role: .prefsHelp, colour: .fixed(.metaText))
                    case .status(let text, let button): PrefsStatusLine(text, button: button)
                    case nil: EmptyView()
                    }
                }
            }
        }
    }
}

/// The content column: an account's header (its name, user ID and tabs over a hairline), then the pane's sections in a
/// scroll view on opaque `cardBackground`. The other panes have no header of their own: the window's modal header
/// names the window, as Slack's Preferences does, and the sections start under it.
struct SettingsColumnView: View {
    /// The window's navigation.
    let model: SettingsModel
    /// The panes' rows.
    let content: SettingsColumnContent
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    var body: some View {
        let pane = model.pane
        ScrollViewReader { scroll in
            // Switching accounts inside a pane keeps the picker in view. Only
            // the form resets, so a draft or sheet cannot follow another account.
            SettingsPaneLayout(
                identity: pane,
                header: accountHeader(for: pane), notice: authenticationNotice, surface: contrast.colour(.cardBackground), separator: contrast.colour(.hairline)
            ) {
                content.pane(pane).rows(in: scroll).id(model.chosenAccount?.key)
            }
        }
    }

    /// Only the account pane supplies an account header and its tab controls.
    private func accountHeader(for pane: SettingsPane) -> SettingsAccountHeaderView? {
        if case .account = pane {
            return SettingsAccountHeaderView(model: model)
        }
        return nil
    }

    /// The authorization notice is pinned until the form no longer has to wait.
    private var authenticationNotice: PrefsBannerRow? {
        guard model.authenticationWaitsForForm else {
            return nil
        }
        return PrefsBannerRow(
            kind: .info, text: BannerText(title: SettingsCopy.authenticationWaitsForForm, body: ""),
            action: StateAction(title: SettingsCopy.showMainWindow) { model.showMainWindow?() }
        )
    }
}
