internal import FabricCore
package import FabricPresentation
internal import AppKit
package import Foundation
package import SwiftUI

/// The sentences of an account's form (3.24.2 to 3.24.4).
nonisolated package enum AccountFormCopy {
    /// Profile.
    package static let profile = "Profile"
    /// Name.
    package static let name = "Name"
    /// Matrix ID.
    package static let matrixID = "Matrix ID"
    /// Online status.
    package static let onlineStatus = "Online status"
    /// Show when I'm online.
    package static let showOnline = "Show when I'm online"
    /// Its help.
    package static let showOnlineHelp = "When this is off, people see you as offline."
    /// Time zone.
    package static let timeZone = "Time zone"
    /// Share my time zone.
    package static let shareTimeZone = "Share my time zone"
    /// Its help.
    package static let shareTimeZoneHelp = "People see your local time in your details."
    /// Email and phone.
    package static let emailAndPhone = "Email and phone"
    /// The empty card.
    package static let noEmailOrPhone = "No Email or Phone"
    /// The card while the list is read.
    package static let contactsLoading = "Reading your email addresses and phone numbers…"
    /// The card when the list could not be read.
    package static let contactsFailed = "Fabric couldn't read your email addresses and phone numbers."
    /// Try Again.
    package static let tryAgain = "Try Again"
    /// Password.
    package static let password = "Password"
    /// Change Password….
    package static let changePassword = "Change Password…"
    /// Account.
    package static let account = "Account"
    /// Manage Account….
    package static let manageAccount = "Manage Account…"
    /// Sign Out….
    package static let signOut = "Sign Out…"
    /// Remove Guest Account….
    package static let removeGuest = "Remove Guest Account…"
    /// Sign Out of All Devices….
    package static let signOutAll = "Sign Out of All Devices…"
    /// Deactivate Account….
    package static let deactivate = "Deactivate Account…"
    /// Create Account….
    package static let createAccount = "Create Account…"
    /// The guest's line under Create Account….
    package static let guestLine = "With a full account you can also set a photo and a status, add email and phone, and block people."
    /// Server.
    package static let server = "Server"
    /// Identity server.
    package static let identityServer = "Identity server"
    /// Its description.
    package static let identityServerDescription = "Used to find people, and to let people find you, by email address or phone number."
    /// Ask When Needed.
    package static let askWhenNeeded = "Ask When Needed"
    /// None.
    package static let none = "None"
    /// The Account pop-up's label.
    package static let accountPopUp = "Account"

    /// The help line of a server-managed name.
    package static func nameManaged(_ server: String) -> String {
        "\(server) manages your name."
    }

    /// The line of a server that lets no app change the password.
    package static func passwordManaged(_ server: String) -> String {
        "\(server) doesn't allow changing your password here."
    }

    /// The line of an OAuth server without an account page.
    package static func noAccountPage(_ server: String) -> String {
        "\(server) doesn't let apps change your password, email or phone, or deactivate your account."
    }

    /// Manage Account…'s help line.
    package static func manageAccountHelp(_ server: String) -> String {
        "Change your password, email and phone, or deactivate your account, on \(server)'s website."
    }
}

/// How an account changes its password (3.24.1).
nonisolated package enum PasswordOffer: Sendable, Hashable {
    /// Change Password… (legacy, `m.change_password` absent or enabled).
    case change
    /// The server manages it (legacy with `enabled: false`).
    case managed
    /// Manage Account… on an OAuth server with an account page.
    case accountPage
    /// An OAuth server without an account page.
    case noAccountPage
    /// Not known yet: the server's facts are being read.
    case unknown
}

/// The email and phone list as the server last answered (3.24.2): "No Email or Phone" only for an answer that lists none.
nonisolated package enum ContactsCard: Sendable, Hashable {
    /// The list is being read.
    case loading
    /// The server's list.
    case listed([String])
    /// The read failed; Try Again reads it again.
    case failed

    /// The card's rows.
    package var addresses: [String] {
        if case .listed(let addresses) = self {
            return addresses
        }
        return []
    }

    /// The card's one line in place of rows: the empty, loading or failed line.
    package var line: String {
        switch self {
        case .loading: AccountFormCopy.contactsLoading
        case .listed: AccountFormCopy.noEmailOrPhone
        case .failed: AccountFormCopy.contactsFailed
        }
    }
}

/// What an account's form shows (3.24.2, 3.24.4), read by the composition from the account's profile, presence,
/// contacts and server facts. A row whose value is nil is absent.
nonisolated package struct AccountFormFacts: Sendable, Equatable {
    /// The account.
    package var account: SettingsAccount
    /// The server's name ("example.org").
    package var server: String
    /// The display name the profile holds.
    package var displayName: String
    /// Whether the server lets the name be changed.
    package var nameEditable: Bool
    /// Show when I'm online, once read.
    package var showOnline: Bool?
    /// Share my time zone, when the server offers `m.tz` (full accounts, v1.16 or later).
    package var shareTimeZone: Bool?
    /// The email and phone card, when the account may have addresses (full accounts); nil while absent.
    package var contacts: ContactsCard?
    /// How the password changes (full accounts).
    package var password: PasswordOffer?
    /// Whether Sign Out… (Remove Guest Account… for a guest) is offered.
    package var signOut: Bool
    /// Whether a guest's Create Account… is offered.
    package var createAccount: Bool
    /// Whether Sign Out of All Devices… is offered (legacy servers, its consent registered).
    package var signOutAll: Bool
    /// Whether Deactivate Account… is offered.
    package var deactivate: Bool

    /// Facts of their parts.
    package init(
        account: SettingsAccount, server: String, displayName: String, nameEditable: Bool, showOnline: Bool?, shareTimeZone: Bool?, contacts: ContactsCard?,
        password: PasswordOffer?, signOut: Bool, createAccount: Bool, signOutAll: Bool, deactivate: Bool
    ) {
        self.account = account
        self.server = server
        self.displayName = displayName
        self.nameEditable = nameEditable
        self.showOnline = showOnline
        self.shareTimeZone = shareTimeZone
        self.contacts = contacts
        self.password = password
        self.signOut = signOut
        self.createAccount = createAccount
        self.signOutAll = signOutAll
        self.deactivate = deactivate
    }
}

/// An account action the form's buttons and rows carry out.
nonisolated package enum AccountFormAction: Sendable, Hashable {
    /// Set the display name.
    case setName(String)
    /// Show when I'm online.
    case showOnline(Bool)
    /// Share my time zone.
    case shareTimeZone(Bool)
    /// Change Password….
    case changePassword
    /// Manage Account….
    case manageAccount
    /// Sign Out… (or Remove Guest Account…).
    case signOut
    /// Sign Out of All Devices….
    case signOutAll
    /// Deactivate Account….
    case deactivate
    /// Create Account… (a guest).
    case createAccount
    /// Try Again on a failed read of the email and phone list.
    case readContacts
}

/// An account's form model: the facts the composition read and the action it carries out.
///
/// ```swift
/// let form = AccountFormModel(facts: facts) { action in perform(action) }
/// ```
package final class AccountFormModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The facts.
    private var storedFacts: AccountFormFacts
    /// Carries out an action.
    package let perform: (AccountFormAction) -> Void

    /// A form over `facts`.
    package init(facts: AccountFormFacts, perform: @escaping (AccountFormAction) -> Void) {
        storedFacts = facts
        self.perform = perform
    }

    /// The facts shown.
    package var facts: AccountFormFacts {
        registrar.access(self, keyPath: \.facts)
        return storedFacts
    }

    /// The composition read new facts.
    package func show(_ facts: AccountFormFacts) {
        guard facts != storedFacts else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.facts) {
            storedFacts = facts
        }
    }
}

/// Account Information (3.24.2): profile, online status, time zone, email and phone, password, and the account-ending
/// buttons; a guest's form has Create Account…, Name, Matrix ID, Show when I'm online and Remove Guest Account….
struct AccountInformationTab: View {
    /// The form.
    let model: AccountFormModel

    /// The tab.
    var body: some View {
        let facts = model.facts
        let guest = facts.account.isGuest
        VStack(alignment: .leading, spacing: 0) {
            if guest, facts.createAccount {
                PrefsButtonRow([PrefsButton(AccountFormCopy.createAccount) { model.perform(.createAccount) }])
                PrefsText(AccountFormCopy.guestLine, role: .prefsHelp, colour: .fixed(.metaText))
                PrefsSectionDivider()
            }
            profile(facts)
            if let showOnline = facts.showOnline {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.onlineStatus) {
                    PrefsCheckboxRow(
                        AccountFormCopy.showOnline, help: AccountFormCopy.showOnlineHelp,
                        isOn: Binding(get: { showOnline }, set: { model.perform(.showOnline($0)) }))
                }
            }
            if let share = facts.shareTimeZone {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.timeZone) {
                    PrefsCheckboxRow(
                        AccountFormCopy.shareTimeZone, help: AccountFormCopy.shareTimeZoneHelp,
                        isOn: Binding(get: { share }, set: { model.perform(.shareTimeZone($0)) }))
                }
            }
            if let contacts = facts.contacts {
                PrefsSectionDivider()
                PrefsSection(AccountFormCopy.emailAndPhone) {
                    PrefsListCard(rows: contacts.addresses, empty: contacts.line) { address in
                        PrefsText(address, role: .prefsBody, colour: .fixed(.bodyText)).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.bottom, contacts == .failed ? 8 : 10)
                    if contacts == .failed {
                        PrefsButtonRow([PrefsButton(AccountFormCopy.tryAgain) { model.perform(.readContacts) }]).padding(.bottom, 10)
                    }
                }
            }
            if let password = facts.password {
                PrefsSectionDivider()
                passwordSection(password, server: facts.server)
            }
            if facts.signOut || facts.signOutAll || facts.deactivate {
                PrefsSectionDivider()
                departures(facts)
            }
        }
    }

    /// The profile: the name field (or value) and the Matrix ID beside the 64 pt photo.
    private func profile(_ facts: AccountFormFacts) -> some View {
        PrefsSection(AccountFormCopy.profile) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    if facts.nameEditable {
                        PrefsFieldRow(
                            AccountFormCopy.name, value: Binding(get: { facts.displayName }, set: { model.perform(.setName($0)) }),
                            width: AccountFormLayout.fields)
                    } else {
                        PrefsValueRow(AccountFormCopy.name, value: facts.displayName)
                        PrefsText(AccountFormCopy.nameManaged(facts.server), role: .prefsHelp, colour: .fixed(.metaText)).padding(.bottom, 10)
                    }
                    PrefsValueRow(AccountFormCopy.matrixID, value: facts.account.userId.rawValue)
                }
                .frame(width: AccountFormLayout.fields, alignment: .leading)
                if !facts.account.isGuest {
                    ProfilePhoto(account: facts.account)
                }
            }
            .frame(width: PreferencesRows.measure, alignment: .leading)
        }
    }

    /// The password section, or Manage Account… on an OAuth server.
    @ViewBuilder private func passwordSection(_ offer: PasswordOffer, server: String) -> some View {
        switch offer {
        case .change, .unknown:
            PrefsSection(AccountFormCopy.password) {
                PrefsButtonRow([PrefsButton(AccountFormCopy.changePassword) { model.perform(.changePassword) }]).disabled(offer == .unknown)
            }
        case .managed:
            PrefsSection(AccountFormCopy.password) {
                PrefsStatusLine(AccountFormCopy.passwordManaged(server))
            }
        case .accountPage:
            PrefsSection(AccountFormCopy.account) {
                PrefsButtonRow([PrefsButton(AccountFormCopy.manageAccount) { model.perform(.manageAccount) }])
                PrefsText(AccountFormCopy.manageAccountHelp(server), role: .prefsHelp, colour: .fixed(.metaText))
            }
        case .noAccountPage:
            PrefsSection(AccountFormCopy.account) {
                PrefsStatusLine(AccountFormCopy.noAccountPage(server))
            }
        }
    }

    /// Sign Out… (or Remove Guest Account…), Sign Out of All Devices… and Deactivate Account…, stacked.
    private func departures(_ facts: AccountFormFacts) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if facts.signOut {
                Button(facts.account.isGuest ? AccountFormCopy.removeGuest : AccountFormCopy.signOut) { model.perform(.signOut) }.controlSize(.large)
                    .accessibilityLabel(facts.account.isGuest ? AccountFormCopy.removeGuest : AccountFormCopy.signOut)
            }
            if facts.signOutAll {
                Button(AccountFormCopy.signOutAll) { model.perform(.signOutAll) }.controlSize(.large).accessibilityLabel(AccountFormCopy.signOutAll)
            }
            if facts.deactivate {
                Button(AccountFormCopy.deactivate) { model.perform(.deactivate) }.controlSize(.large).accessibilityLabel(AccountFormCopy.deactivate)
            }
        }
    }
}

/// The Profile section's geometry (3.24.2): the fields run from the leading inset to 16 pt before the 64 pt photo.
nonisolated enum AccountFormLayout {
    /// The fields' width.
    static let fields: CGFloat = 496 - 64 - 16
}

/// The 64 pt profile photo (3.24.2): the account's monogram on a rounded square.
private struct ProfilePhoto: View {
    /// The account.
    let account: SettingsAccount

    /// The photo's side.
    private static let side: CGFloat = 64

    /// The photo.
    var body: some View {
        let name = account.displayName?.revealForDisplay()
        Image(
            nsImage: MonogramRenderer.image(
                MonogramInitials.person(name: name, userID: account.userId.rawValue, side: Self.side, locale: .current),
                hue: MonogramPalette.hue(for: account.userId.rawValue), side: Self.side)
        )
        .resizable().frame(width: Self.side, height: Self.side)
        .clipShape(RoundedRectangle(cornerRadius: FabricMetric.avatarRadius(side: Self.side), style: .continuous))
        .accessibilityLabel("Profile photo")
    }
}

/// Server Settings (3.24.4): the server's name, selectable.
struct ServerSettingsTab: View {
    /// The form.
    let model: AccountFormModel

    /// The tab.
    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(AccountFormCopy.server) {
                PrefsText(facts.server, role: .prefsBody, colour: .fixed(.bodyText)).textSelection(.enabled).padding(.bottom, 10)
            }
        }
    }
}

/// The Account pop-up of Notifications and Privacy & Security (3.24, "Rows that belong to one account"): drawn with two
/// or more accounts signed in; choosing an account chooses its row in the pane list too.
struct SettingsAccountPopUp: View {
    /// The window's navigation.
    let model: SettingsModel

    /// The row.
    var body: some View {
        let accounts = model.accounts
        let names = accounts.map { account in
            let name = SettingsCopy.name(of: account)
            let shared = accounts.filter { SettingsCopy.name(of: $0) == name }.count > 1
            return shared ? "\(name) (\(account.userId.rawValue))" : name
        }
        PrefsPopUpRow(
            AccountFormCopy.accountPopUp, items: names,
            selection: Binding(
                get: { accounts.firstIndex { $0.key == model.chosenAccount?.key } ?? 0 },
                set: { index in
                    if accounts.indices.contains(index) {
                        model.chooseAccount(accounts[index].key)
                    }
                }))
    }
}

/// The SwiftUI views of the Settings panes, for the composition: each pane's rows over its model.
@MainActor
package enum SettingsPaneViews {
    /// Appearance.
    package static func appearance(_ local: SettingsLocalModel) -> AnyView {
        AnyView(AppearancePane(model: local))
    }

    /// Messages & Media.
    package static func messagesAndMedia(_ local: SettingsLocalModel) -> AnyView {
        AnyView(MessagesAndMediaPane(model: local))
    }

    /// Calls.
    package static func calls(_ local: SettingsLocalModel) -> AnyView {
        AnyView(CallsPane(model: local))
    }

    /// Advanced.
    package static func advanced(logs: LogExportModel, chooser: any FileChoosing) -> AnyView {
        AnyView(AdvancedPane(logs: logs, chooser: chooser))
    }

    /// Notifications for the chosen account, with the Account pop-up when two or more accounts are signed in.
    package static func notifications(_ model: NotificationSettingsModel, actions: any BannerActions, settings: SettingsModel) -> AnyView {
        AnyView(NotificationSettingsView(model: model, actions: actions, accountPicker: settings.showsAccountPopUp ? AnyView(SettingsAccountPopUp(model: settings)) : nil))
    }

    /// Account Information.
    package static func accountInformation(_ form: AccountFormModel) -> AnyView {
        AnyView(AccountInformationTab(model: form))
    }

    /// Server Settings.
    package static func serverSettings(_ form: AccountFormModel) -> AnyView {
        AnyView(ServerSettingsTab(model: form))
    }

    /// Devices.
    package static func devices(_ sessions: SessionsModel, open: @escaping (URL) -> Void) -> AnyView {
        AnyView(SessionsView(model: sessions, open: open))
    }

    /// Storage.
    package static func storage(_ storage: StorageSettingsModel, accounts: [StorageAccountFigures]) -> AnyView {
        AnyView(StoragePane(model: storage, accounts: accounts))
    }

    /// One centred line in place of a pane's account-dependent rows (no account signed in, or a read in progress).
    package static func line(_ text: String) -> AnyView {
        AnyView(PrefsText(text, role: .prefsDescription, colour: .fixed(.metaText)))
    }
}
