package import AppKit
internal import FabricAccount
package import FabricCallMedia
package import FabricCore
package import FabricMedia
internal import FabricNotify
internal import FabricStore
package import FabricPresentation
package import FabricUI
internal import os

/// One account's Settings models (3.24): its form (Account Information and Server Settings), Privacy & Security, its
/// notification pane once the account's facts were read, and the space its store uses on this Mac. The form and the
/// privacy pane follow the account's profile, presence, contacts and ignore list as they change.
package final class SettingsAccountModels {
    /// The account's session.
    package let session: AccountSession
    /// The window parts.
    private let parts: SettingsWindowParts
    /// The background reads, counted in the account's census so a scene's rest waits for them.
    private let tasks: ModelTasks
    /// The notification pane, once read.
    private let storedNotifications = ObservedValue<NotificationSettingsModel?>(nil)
    /// The notification pane's line while it is read or after it failed.
    private let storedLine = ObservedValue(AppCopy.notificationsLoading)
    /// The bytes the account's store uses, once measured.
    private let storedUsed = ObservedValue<Int64?>(nil)
    /// The blocked people, once read.
    private var blocked: [BlockedPerson] = []
    /// The form, once built.
    private var builtForm: AccountFormModel?
    /// Privacy & Security, once built.
    private var builtPrivacy: PrivacyPaneModel?

    /// The form of Account Information and Server Settings.
    package var form: AccountFormModel {
        if let builtForm {
            return builtForm
        }
        let made = AccountFormModel(facts: formFacts()) { [weak self] action in
            self?.perform(action)
        }
        builtForm = made
        return made
    }

    /// Privacy & Security.
    package var privacy: PrivacyPaneModel {
        if let builtPrivacy {
            return builtPrivacy
        }
        let guest = session.surface.account.access == .guest
        let made = PrivacyPaneModel(facts: privacyFacts(), security: guest ? nil : session.settings.security, securityActions: session.settings.securityActions) {
            [weak self] action in self?.perform(action)
        }
        builtPrivacy = made
        return made
    }

    /// The models of `session`'s account acting through `parts`.
    init(session: AccountSession, parts: SettingsWindowParts) {
        self.session = session
        self.parts = parts
        tasks = ModelTasks(census: session.surface.feed.census)
    }

    /// The notification pane, once read.
    package var notifications: NotificationSettingsModel? {
        storedNotifications.value
    }

    /// The notification pane's line while it is read or after it failed.
    package var notificationsLine: String {
        storedLine.value
    }

    /// The bytes the account's store uses, once measured.
    package var used: Int64? {
        storedUsed.value
    }

    /// Starts following the account's settings; `renamed` runs when the display name changes, so the pane list follows.
    func start(renamed: @escaping @MainActor () -> Void) {
        let settings = session.settings
        settings.profile.changed = { [weak self] in
            self?.refreshForm()
            renamed()
        }
        settings.presence.changed = { [weak self] in self?.refreshForm() }
        settings.contacts.changed = { [weak self] in self?.refreshForm() }
        settings.accountSecurity.changed = { [weak self] in self?.refreshForm() }
        settings.presence.startFollowing()
        settings.notificationsChanged = { [weak self] in self?.followNotifications() }
        settings.startNotifications()
        followNotifications()
        tasks.spawn { [weak self] in
            await self?.measure()
        }
        tasks.spawn { [weak self] in
            await settings.contacts.refresh()
            await settings.accountSecurity.refresh()
            await self?.readBlocked()
        }
    }

    /// The form's facts now.
    private func refreshForm() {
        form.show(formFacts())
    }

    /// The notification pane's state now.
    private func followNotifications() {
        let (model, line): (NotificationSettingsModel?, String) =
            switch session.settings.notifications {
            case .notStarted, .loading: (nil, AppCopy.notificationsLoading)
            case .unreadable: (nil, AppCopy.notificationsUnreadable)
            case .ready(let model): (model, "")
            }
        storedNotifications.value = model
        storedLine.value = line
    }

    /// Reads the ignore list.
    private func readBlocked() async {
        guard session.surface.account.access != .guest, let users = try? await session.surface.ignoredUsers.list() else {
            return
        }
        blocked = users.map { BlockedPerson(userId: $0.rawValue, name: nil) }.sorted { $0.userId < $1.userId }
        privacy.show(privacyFacts())
    }

    /// Measures the account's folder on this Mac.
    private func measure() async {
        guard let folder = parts.accountFolder(session.surface.key) else {
            return
        }
        storedUsed.value = await Self.size(of: folder)
    }

    /// The bytes the files under `folder` take.
    @concurrent private static func size(of folder: URL) async -> Int64 {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        while let file = walk.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    /// The account's row.
    private var account: SettingsAccount {
        let surface = session.surface
        let name: String? = if case .loaded(let profile) = session.settings.profile.profile { profile.displayName } else { nil }
        return SettingsAccount(key: surface.key, userId: surface.account.userId, displayName: name.map(UserText.init), access: surface.account.access)
    }

    /// The server's name: the user ID's server part.
    private var server: String {
        let id = session.surface.account.userId.rawValue
        return id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id
    }

    /// The form's facts from the account's settings.
    private func formFacts() -> AccountFormFacts {
        let settings = session.settings
        let guest = session.surface.account.access == .guest
        let account = self.account
        let name = SettingsCopy.name(of: account)
        let editable: Bool = if case .editable = settings.profile.editability.displayName { true } else { false }
        let online: Bool? =
            switch settings.presence.showOnline {
            case .shown: true
            case .hidden: false
            case .notRead, .unreadable: nil
            }
        let zone: Bool? =
            switch settings.profile.timeZoneSharing {
            case .on: true
            case .off: false
            case .notOffered, .needsFullAccount: nil
            }
        let contacts: [String]? =
            if guest {
                nil
            } else if case .loaded(let list) = settings.contacts.contacts {
                list.map(\.address)
            } else {
                []
            }
        let actions = settings.accountSecurity.actions
        let password: PasswordOffer? =
            if guest {
                nil
            } else {
                switch actions.password {
                case .native: nil
                case .accountPage: .accountPage
                case .notOffered(.noAccountManagementPage): .noAccountPage
                case .notOffered: .managed
                case .needsFullAccount: nil
                case .unknown: nil
                }
            }
        let departures = parts.departures.isFilled && !guest
        return AccountFormFacts(
            account: account, server: server, displayName: name, nameEditable: editable, showOnline: online, shareTimeZone: guest ? nil : zone,
            contacts: contacts, password: password, signOut: false, createAccount: false, signOutAll: departures && actions.signOutEverywhere == .native,
            deactivate: departures && actions.deactivation != .unknown && Self.offered(actions.deactivation))
    }

    /// Whether an action is offered at all.
    private static func offered(_ offer: AccountActionOffer) -> Bool {
        switch offer {
        case .native, .accountPage: true
        case .notOffered, .needsFullAccount, .unknown: false
        }
    }

    /// Privacy & Security's facts.
    private func privacyFacts() -> PrivacyFacts {
        let guest = session.surface.account.access == .guest
        return PrivacyFacts(account: account, server: server, allowInvitations: nil, blocked: guest ? nil : blocked, sharingPolicy: nil)
    }

    /// Carries out a form action.
    private func perform(_ action: AccountFormAction) {
        let settings = session.settings
        switch action {
        case .setName(let name):
            tasks.spawn { _ = await settings.profile.setDisplayName(name) }
        case .showOnline(let show):
            tasks.spawn { _ = await settings.presence.setShowOnline(show) }
        case .shareTimeZone(let share):
            tasks.spawn { _ = await settings.profile.shareTimeZone(share ? .share : .stopSharing) }
        case .manageAccount:
            if case .accountPage(let url) = settings.accountSecurity.actions.password {
                parts.openURL(url)
            }
        case .signOutAll:
            parts.departures.present(.signOutOfAllDevices, for: session.surface.key)
        case .deactivate:
            parts.departures.present(.deactivate, for: session.surface.key)
        case .signOut, .changePassword, .createAccount:
            parts.accountAction(action, session.surface.key)
        }
    }

    /// Carries out a privacy action.
    private func perform(_ action: PrivacyAction) {
        let backend = session.surface.ignoredUsers
        let capabilities = session.capabilities.current
        switch action {
        case .unblock(let id):
            guard let user = try? UserId(id) else {
                return
            }
            blocked.removeAll { $0.userId == id }
            privacy.show(privacyFacts())
            tasks.spawn { [weak self] in
                _ = await backend.unignore(user, capabilities: capabilities)
                await self?.readBlocked()
            }
        case .block(let id):
            guard let user = try? UserId(id) else {
                return
            }
            tasks.spawn { [weak self] in
                _ = await backend.ignore(user, capabilities: capabilities)
                await self?.readBlocked()
            }
        case .allowInvitations, .sharingPolicy:
            return
        }
    }
}

/// What the Settings panes act through: the signed-in sessions, the window's preferences and their effects, the
/// opened accounts' media caches, the cameras and capture permissions, the panels, prompts and System Settings opener,
/// the storage pane's file access and drafts, the log exporter, the departure consent's slot and the window's clocks.
@MainActor
package struct SettingsWindowParts {
    /// The signed-in accounts' sessions, in the registry's order.
    package let sessions: () -> [AccountSession]
    /// The app-wide rows' values now.
    package let preferences: () -> SettingsPreferenceValues
    /// Applies and keeps the app-wide rows' values.
    package let keepPreferences: (SettingsPreferenceValues) -> Void
    /// The media caches of the opened accounts.
    package let mediaCaches: () -> [DiskMediaCache]
    /// An account's folder on this Mac, when the process knows it.
    package let accountFolder: (AccountKey) -> URL?
    /// The connected cameras.
    package let cameras: any CameraListing
    /// The capture permissions.
    package let captureAccess: any CaptureAccessProvider
    /// Opens System Settings panes.
    package let systemSettings: any SystemSettingsOpening
    /// Asks the window's questions.
    package let prompts: any WindowPrompting
    /// The Settings window, which the panes' questions are asked on.
    package let settingsWindow: () -> NSWindow?
    /// The open and save panels.
    package let chooser: any FileChoosing
    /// Opens a web page (an account-management link) in the default browser.
    package let openURL: (URL) -> Void
    /// The banners' fixes, which the notification pane's buttons share.
    package let bannerActions: any BannerActions
    /// The damaged `ui.sqlite` files.
    package let damagedFiles: any DamagedUIStateAccess
    /// The draft store salvaged drafts go back into.
    package let drafts: any DraftRestoring
    /// Writes the log file of Export Logs.
    package let exporter: any LogExporting
    /// The role's clocks (`InterfaceParts.time`), which the Advanced pane's export times its wait on.
    package let time: TimeSource
    /// Whether agent access is on.
    package let agentAccess: () -> Bool
    /// Keeps the agent-access preference.
    package let keepAgentAccess: (Bool) -> Void
    /// This bundle's helper path.
    package let helperPath: String
    /// Copies a set-up for a target of the Agents pane.
    package let copySetup: (Int) -> Void
    /// Opens the window's sign-in for another account.
    package let addAccount: () -> Void
    /// The account actions whose sheets live with the main window (Change Password…, Create Account…).
    package let accountAction: (AccountFormAction, AccountKey) -> Void
    /// W14.13's departure consent.
    package let departures: AccountDepartureSlot
}

/// Clear Media Cache… once the person confirmed it (3.24.7): only that confirmation constructs the consent the deletion
/// takes (ES 1.5.3, backbone 5.4).
enum SettingsMediaCache {
    /// Deletes every cached file of `caches`.
    static func clear(_ caches: [DiskMediaCache]) async {
        let consent = DestructiveConsent(confirming: .mediaCache)
        for cache in caches {
            do {
                try await cache.clear(consent)
            } catch {
                Log.media.error("a media cache could not be cleared: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
