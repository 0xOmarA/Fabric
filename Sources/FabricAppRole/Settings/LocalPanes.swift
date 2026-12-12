internal import FabricPlatform
package import AppKit
package import FabricAccount
internal import FabricAPI
package import FabricCallMedia
internal import FabricComponents
package import FabricCore
internal import FabricE2EE
package import FabricMedia
internal import FabricNotify
package import FabricRuntime
package import FabricStore
internal import FabricStrings
package import FabricPresentation
package import FabricUI
internal import FabricWork
internal import os

/// One account's Settings models (3.24): its form (Account Information and Server Settings), Privacy & Security and its
/// notification pane once the account's facts were read. The form and the privacy pane follow the account's profile,
/// presence, contacts and ignore list as they change.
package final class SettingsAccountModels {
    /// The account's session.
    package let session: AccountSession
    /// The window parts.
    private let parts: SettingsWindowParts
    /// The background reads, counted in the account's census so a scene's rest waits for them.
    private let tasks: ModelTasks
    /// The notification pane's current reading or result.
    private let storedNotifications = ObservedValue<NotificationsPane>(.notStarted)
    /// The ignore list as last read, with the blocks and unblocks no read has shown yet.
    private var blocked = BlockedList()
    /// The last block or unblock that failed.
    private var blockFailure: BlockFailure?
    /// The account's key-sharing choice as last read; nil until read.
    private var sharingPolicy: SharingPolicy?
    /// The last failed write of each row of the form, until a write of the same row succeeds: a success of another row
    /// that ends after it leaves its line (audit once-and-order-2, G5-1).
    private var formFailures: [AccountFormRow: AccountFormFailure] = [:]
    /// The form's failures so far, so each one redraws its row from the stored value.
    private var formFailureCount = 0
    /// Whether a password change is being sent now: Change Password… then shows that change's sheet, so no other
    /// password sheet is open when it ends (audit once-and-order-2, G5-2).
    private var passwordSending = false
    /// The result of a password change whose sheet was closed before it ended, said under Change Password… until the
    /// sheet opens again.
    private var passwordLine: PasswordLine?
    /// The validation of the address the add sheet is adding, once the server opened one.
    private var pendingContact: ContactValidation?
    /// The add sheets opened, a close counting as the end of one: the answer to a request of an earlier sheet (a Resend
    /// or Verify on a sheet the person closed) changes nothing on a later sheet and opens nothing once it is closed.
    private var contactSheets = 0
    /// Runs once a departure's Cancel Request answered and before its sheet says so; nothing in the app. Tests hold the
    /// answer here, as a slow store would, while the person closes the sheet or opens another.
    package var departureCancelRead: @MainActor () async -> Void = {}
    /// Whether a guest's upgrade attempt runs now, as last read, which disables Remove Guest Account….
    private var upgradeRunning = false
    /// The form, once built.
    private var builtForm: AccountFormModel?
    /// Whether a photo chosen in the Photo sheet is uploading.
    private var photoUploading = false
    /// The photos chosen so far, so only the newest choice opens the Photo sheet: an earlier choice whose decode ends
    /// last never replaces the sheet of the picture the person chose after it.
    private var photoChoices = 0
    /// Runs once a chosen photo was decoded and before its sheet opens (`choosePhoto`); nothing in the app. Tests hold an
    /// earlier choice's decode here, as a large picture on a busy Mac would, and let a later choice open first.
    package var photoDecoded: @MainActor () async -> Void = {}
    /// The picture the Photo sheet's last Save uploaded, which Try Again under its failure uploads again.
    private var savedPhoto: URL?
    /// The subscription to the picture of the account's photo, with the photo it is of.
    private var photoSubscription: (photo: MxcUri, token: MediaInterestToken)?
    /// Privacy & Security, once built.
    private var builtPrivacy: PrivacyPaneModel?
    /// Messages & media's activity section, once built.
    private var builtActivityLines: ActivityLinesSettingsPane?

    /// Messages & media's activity section of the account (DESIGN 3.8.8.4).
    package var activityLines: ActivityLinesSettingsModel {
        if let builtActivityLines {
            return builtActivityLines.model
        }
        let made = ActivityLinesSettingsPane(session: session, tasks: tasks)
        builtActivityLines = made
        return made.model
    }
    /// Server Settings' identity server section, once built.
    private var builtIdentityServer: IdentityServerPane?

    /// The email and phone card's find-me boxes, once built.
    private var builtFindMe: FindMePane?

    /// The email and phone card's find-me boxes.
    private var findMe: FindMePane {
        if let builtFindMe {
            return builtFindMe
        }
        let made = FindMePane(
            contacts: session.settings.contacts, form: { [weak self] in self?.form }, tasks: tasks, terms: identityServer.terms,
            redraw: { [weak self] in self?.refreshForm() })
        builtFindMe = made
        return made
    }

    /// Server Settings' identity server section.
    private var identityServer: IdentityServerPane {
        if let builtIdentityServer {
            return builtIdentityServer
        }
        let made = IdentityServerPane(
            settings: session.settings.identityServer, contacts: session.settings.contacts, form: { [weak self] in self?.form }, tasks: tasks,
            redraw: { [weak self] in self?.refreshForm() })
        builtIdentityServer = made
        return made
    }

    /// The form of Account Information and Server Settings.
    package var form: AccountFormModel {
        if let builtForm {
            return builtForm
        }
        let made = AccountFormModel(facts: formFacts(), chooser: parts.chooser) { [weak self] action in
            self?.perform(action)
        }
        builtForm = made
        return made
    }

    /// Privacy & Security. The encryption card reads the account's overview whatever its access, so a guest's upgrade
    /// draws This Mac, Recovery and Key backup at once; the card hides them while the account is a guest.
    package var privacy: PrivacyPaneModel {
        if let builtPrivacy {
            return builtPrivacy
        }
        let actions = session.settings.securityActions
        actions.copySecret = parts.copySecret
        actions.saveSecret = { [parts] key, ended in RecoveryKeyFile.save(key, with: parts.chooser, on: parts.settingsWindow(), ended: ended) }
        let made = PrivacyPaneModel(
            facts: privacyFacts(), security: session.settings.security, securityActions: actions, capabilities: session.capabilities
        ) { [weak self] action in self?.perform(action) }
        builtPrivacy = made
        return made
    }

    /// Closes every sheet the account's panes show when the account leaves.
    package func closeSheets() {
        session.settings.closeDeviceSheet()
        builtForm?.showPasswordSheet(nil)
        builtForm?.showContactSheet(nil)
        builtForm?.showPhotoSheet(nil)
        builtForm?.showDepartureSheet(nil)
        builtForm?.showUpgradeSheet(nil)
        builtIdentityServer?.abandonLeave()
        builtForm?.showIdentityServerLeave(nil)
        builtForm?.showIdentityServerSheet(nil)
        builtForm?.showFindMeSheet(nil)
        builtPrivacy?.showSheet(nil)
    }

    /// The access the account has now, from its live capabilities: a guest's upgrade (W12.4) changes it while the session
    /// stays open, where the surface's registry row does not.
    package static func access(of session: AccountSession) -> AccountAccess {
        session.capabilities.current.tokenAccess == .member ? .member : .guest
    }

    /// Whether the account is a guest now.
    private var isGuest: Bool {
        Self.access(of: session) == .guest
    }

    /// The models of `session`'s account acting through `parts`.
    init(session: AccountSession, parts: SettingsWindowParts) {
        self.session = session
        self.parts = parts
        tasks = ModelTasks(census: session.surface.feed.census)
    }

    /// Whether Account Information still waits for a first reading; reads the form's facts so a tracker follows it.
    package var formReading: Bool {
        _ = form.facts
        let settings = session.settings
        if case .unknown = settings.profile.editability.displayName { return true }
        if settings.presence.showOnline == .notRead { return true }
        if !isGuest, case .notLoaded = settings.contacts.contacts { return true }
        return settings.accountSecurity.actions == .unknown
    }

    /// The notification pane, once read.
    package var notifications: NotificationSettingsModel? {
        if case .ready(let model) = storedNotifications.value { return model }
        return nil
    }

    /// The notification pane's current reading, including a store's typed failure.
    package var notificationState: NotificationsPane {
        storedNotifications.value
    }

    /// Settings opened again on the account: whether its server keeps presence is asked again, so a server that switched
    /// presence on or off since shows it, and its addresses are read again (the profile is read again for every open
    /// account, `rereadOwnProfiles()`).
    func reopened() {
        session.settings.presence.recheck()
        // The card reads the account's addresses again, so one added or removed elsewhere since shows (contacts-on-open).
        let contacts = session.settings.contacts
        tasks.spawn { await contacts.refresh() }
    }

    /// Starts following the account's settings; `renamed` runs when the display name or the access changes, so the pane
    /// list follows.
    func start(renamed: @escaping @MainActor () -> Void) {
        let settings = session.settings
        followAccess(renamed: renamed)
        followSignIn()
        settings.profile.changed = { [weak self] in
            self?.refreshForm()
            renamed()
        }
        settings.presence.changed = { [weak self] in self?.refreshForm() }
        settings.contacts.changed = { [weak self] in self?.refreshForm() }
        settings.identityServer.changed = { [weak self] in self?.refreshForm() }
        settings.accountSecurity.changed = { [weak self] in self?.refreshForm() }
        settings.presence.startFollowing()
        settings.notificationsChanged = { [weak self] in self?.followNotifications() }
        settings.startNotifications()
        followNotifications()
        followBlocked()
        tasks.spawn { [weak self] in
            await self?.readBlocked()
        }
        followSharingPolicy()
        tasks.spawn {
            await settings.contacts.refresh()
            await settings.accountSecurity.refresh()
        }
        if session.signIn == .notRecorded, !isGuest {
            tasks.spawn {
                await settings.learnSignIn()
            }
        }
    }

    /// Follows how the account signed in (`AccountSession.signIn`): a re-read registry row that brings another method (a
    /// re-authentication by another way, a row from before the method was recorded that learnt it) redraws the form, so
    /// Change Password asks for the field the account has now (DESIGN 3.24.2).
    private func followSignIn() {
        let session = session
        let method = withObservationTracking {
            session.signIn
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.spawn { [weak self] in
                    self?.followSignIn()
                    self?.refreshForm()
                }
            }
        }
        _ = method
    }

    /// The form's facts now and the picture of the account's photo they name; a running departure's Cancel follows where
    /// its intent stands (DESIGN 3.30.5: drawn while the intent is unwritten or queued, never in flight, and at a stage
    /// the stage's own Cancel stands for it).
    private func refreshForm() {
        let facts = formFacts()
        form.show(facts)
        followPhoto(facts.photo)
        if case .running(let action, _) = form.departureSheet, case .running(let progress) = session.settings.accountSecurity.departure {
            form.showDepartureSheet(.running(action, cancellable: progress == .notWritten || progress == .queued))
        }
    }

    /// Follows the picture of `photo`, the account's photo (3.24.2: Account Information draws it, the monogram only
    /// while there is none): the account's avatar source (`AccountSession.avatars`, the repository's small thumbnails)
    /// delivers it into the form; a photo that changed or went releases the last one's subscription.
    private func followPhoto(_ photo: MxcUri?) {
        guard photo != photoSubscription?.photo else {
            return
        }
        if let photoSubscription {
            session.avatars.release(photoSubscription.token)
            self.photoSubscription = nil
        }
        guard let photo else {
            form.showPhotoPicture(nil)
            return
        }
        let side = Int(ProfilePhotoButton.side * 2)
        let token = session.avatars.subscribe(photo, pixels: side) { [weak self] image in
            guard let self, self.photoSubscription?.photo == photo else {
                return
            }
            self.form.showPhotoPicture(ProfilePhotoPicture(photo: photo, image: image))
        }
        photoSubscription = (photo, token)
    }

    /// Reads again whether a guest's upgrade attempt runs (Account Information draws, Create Account… was pressed, the
    /// accounts changed), so Remove Guest Account… is disabled while it does and offered again once it ended.
    package func readUpgradeState() {
        guard isGuest else {
            return
        }
        let removal = parts.guestRemoval
        let key = session.surface.key
        tasks.spawn { [weak self] in
            let confirmation = await removal(key)
            guard let self else {
                return
            }
            let running = confirmation == .unavailable
            if running != upgradeRunning {
                upgradeRunning = running
                refreshForm()
            }
        }
    }

    /// Follows the account's capabilities: when its access changes (a guest's upgrade), the form, Privacy & Security and
    /// the pane list draw a member's rows at once, and the blocked people are read. The form's redraw runs after the
    /// change, so it reads the sign-in method the same registry row brought (`AccountSession.signIn`): the upgrade's
    /// password makes Change Password ask for it.
    private func followAccess(renamed: @escaping @MainActor () -> Void) {
        let capabilities = session.capabilities
        let access = withObservationTracking {
            capabilities.current.tokenAccess
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.spawn { [weak self] in
                    guard let self else {
                        return
                    }
                    followAccess(renamed: renamed)
                    refreshForm()
                    privacy.show(privacyFacts())
                    renamed()
                    await session.settings.contacts.refresh()
                    await readBlocked()
                }
            }
        }
        _ = access
    }

    /// Records the same typed state seen by the account's existing reader.
    private func followNotifications() {
        storedNotifications.value = session.settings.notifications
    }

    /// Reads the ignore list again whenever the account's account data changes, so a block or unblock shows once sync
    /// echoes it and one made on another device appears.
    private func followBlocked() {
        let subscription = session.surface.feed.subscribe([.accountData])
        tasks.spawn { [weak self] in
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.readBlocked()
            }
        }
    }

    /// Reads the ignore list: the card lists it with the blocks recorded and not yet echoed, without the unblocks
    /// recorded and not yet echoed; a first read that failed says so, and a later one keeps the last list.
    private func readBlocked() async {
        guard !isGuest else {
            return
        }
        let read = blocked.beginRead()
        do throws(StoreFailure) {
            let ids = try await session.surface.ignoredUsers.list().map(\.rawValue)
            guard blocked.finish(read, with: ids) else {
                return
            }
        } catch {
            Log.ui.error("the blocked people could not be read: \(cases: error)")
            guard blocked.fail(read) else {
                return
            }
        }
        privacy.show(privacyFacts())
    }

    /// Reads the account's key-sharing choice now and again whenever trust changes (its writes mark `trust` at the
    /// account), so a choice made here or in a script shows in the commit that writes it.
    private func followSharingPolicy() {
        let subscription = session.surface.feed.subscribe([.trust])
        tasks.spawn { [weak self] in
            await self?.readSharingPolicy()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.readSharingPolicy()
            }
        }
    }

    /// Reads the account's key-sharing choice; a failed read keeps what is shown.
    private func readSharingPolicy() async {
        do {
            let policy = try await session.surface.readers.read { snapshot throws(StoreFailure) -> SharingPolicy in
                try SharingPolicyStore.account(in: snapshot).effective
            }.value
            guard policy != sharingPolicy else {
                return
            }
            sharingPolicy = policy
            privacy.show(privacyFacts())
        } catch {
            Log.ui.error("the account's key sharing could not be read: \(cases: error)")
        }
    }

    /// The Blocked people card now.
    private var blockedCard: BlockedCard {
        blocked.card
    }

    /// The account's row.
    private var account: SettingsAccount {
        let surface = session.surface
        let name: String? = if case .loaded(let profile) = session.settings.profile.profile { profile.displayName } else { nil }
        return SettingsAccount(key: surface.key, userId: surface.account.userId, displayName: name.map(UserText.init), access: Self.access(of: session))
    }

    /// The server's name: the user ID's server part.
    private var server: String {
        let id = session.surface.account.userId.rawValue
        return id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id
    }

    /// Each listed address's kind, for the mediums this build knows.
    private static func contactKinds(_ list: [AccountContact]) -> [String: ContactKind] {
        list.reduce(into: [:]) { kinds, contact in
            switch contact.medium {
            case .email: kinds[contact.address] = .email
            case .msisdn: kinds[contact.address] = .phone
            case .unknown: break
            }
        }
    }

    /// The form's facts from the account's settings.
    private func formFacts() -> AccountFormFacts {
        let settings = session.settings
        let guest = isGuest
        let account = self.account
        let name = SettingsCopy.name(of: account)
        let editable: Bool = if case .editable = settings.profile.editability.displayName { true } else { false }
        let photo = Self.photoOffer(settings.profile.editability.avatar, profile: settings.profile.profile, guest: guest)
        let online: Bool? =
            switch settings.presence.showOnline {
            case .shown: true
            case .hidden: false
            case .notRead, .unreadable, .notKeptByServer: nil
            }
        let presenceOff = settings.presence.showOnline == .notKeptByServer
        let zone: Bool? =
            switch settings.profile.timeZoneSharing {
            case .on: true
            case .off: false
            case .notOffered, .needsFullAccount: nil
            }
        let contacts: ContactsCard? =
            if guest {
                nil
            } else {
                switch settings.contacts.contacts {
                case .notLoaded: .loading
                case .loaded(let list): .listed(list.map(\.address), kinds: Self.contactKinds(list))
                case .failed: .failed
                }
            }
        let actions = settings.accountSecurity.actions
        let password: PasswordOffer? = guest ? nil : Self.passwordOffer(actions.password)
        let departures = parts.departures.isFilled && !guest
        var facts = AccountFormFacts(
            account: account, server: server, displayName: name, nameEditable: editable, showOnline: online, shareTimeZone: guest ? nil : zone,
            contacts: contacts, password: password, signOut: true, createAccount: guest && parts.guestUpgrades.isFilled,
            signOutAll: departures && actions.signOutEverywhere == .native,
            deactivate: departures && actions.deactivation != .unknown && Self.offered(actions.deactivation),
            status: guest || presenceOff || settings.presence.statusUnread ? nil : settings.presence.statusMessage, failures: formFailures,
            addsContacts: !guest && Self.offered(settings.contacts.changes) && contacts != .loading && settings.contacts.contactsStale == nil,
            removalBlocked: guest && upgradeRunning,
            asksCurrentPassword: session.signIn != .withoutPassword, photoEditable: photo.editable, photoManaged: photo.managed,
            hasPhoto: photo.removable, photo: guest ? nil : Self.ownPhoto(settings.profile.profile), photoUploading: photoUploading,
            removesContacts: !guest && settings.contacts.changes == .native && settings.contacts.contactsStale == nil, presenceOff: presenceOff,
            presenceUnreadable: settings.presence.showOnline == .unreadable,
            passwordLine: guest ? nil : passwordLine)
        facts.statusUnreadable = !guest && !presenceOff && settings.presence.statusUnread
        facts.contactChanges = Self.contactChanges(settings.contacts.changes)
        if !guest, let stale = settings.contacts.contactsStale, facts.failures[.contacts] == nil {
            // The list read before stays, with why it may be out of date and a local Try Again (C-283).
            facts.failures[.contacts] = AccountFormFailure(
                row: .contacts, sentence: AuthCopy.connection(ConnectionNotice(stale)), retry: .readContacts, attempt: 0)
        }
        facts.identityServer = guest ? nil : identityServer.facts
        facts.findMe = guest ? nil : findMe.facts
        return facts
    }

    /// Whether the email and phone card draws its Add pull-down (3.24.1): for a change the server takes here or on its
    /// account page; the server's line where it withholds the change; nothing while its facts are unread.
    static func contactChanges(_ offer: AccountActionOffer) -> ContactChangesShown {
        switch offer {
        case .native, .accountPage: .offered
        case .notOffered: .managed
        case .unknown, .needsFullAccount: .unknown
        }
    }

    /// The account's photo as the profile was last read; none while it is not read.
    static func ownPhoto(_ profile: OwnProfileState) -> MxcUri? {
        if case .loaded(let own) = profile { own.avatar } else { nil }
    }

    /// What the profile photo offers (3.24.1, 3.24.2): Choose Photo… for a full account whose server lets the photo be
    /// changed (`m.profile_fields`, or `m.set_avatar_url` below v1.16); Remove Photo besides, only while the account has
    /// a photo and the server removes profile fields (v1.16 or later); the managed line only once the server's facts say
    /// it manages the photo, never while they are unread. A guest's form has no photo.
    static func photoOffer(_ editability: FieldEditability, profile: OwnProfileState, guest: Bool) -> PhotoOffer {
        guard !guest else {
            return PhotoOffer(editable: false, managed: false, removable: false)
        }
        switch editability {
        case .editable(let removal):
            let hasPhoto: Bool = if case .loaded(let own) = profile { own.avatar != nil } else { false }
            return PhotoOffer(editable: true, managed: false, removable: removal == .offered && hasPhoto)
        case .managedByServer:
            return PhotoOffer(editable: false, managed: true, removable: false)
        case .unknown:
            return PhotoOffer(editable: false, managed: false, removable: false)
        }
    }

    /// How a full account changes its password (3.24.1): Change Password… on a legacy server that allows it, drawn
    /// disabled until the server's facts were read; the account page or its absence on OAuth; a line when the server
    /// manages it.
    static func passwordOffer(_ offer: AccountActionOffer) -> PasswordOffer? {
        switch offer {
        case .native: .change
        case .accountPage: .accountPage
        case .notOffered(.noAccountManagementPage): .noAccountPage
        case .notOffered: .managed
        case .needsFullAccount: nil
        case .unknown: .unknown
        }
    }

    /// The Change Password sheet after `outcome`: done; the fields again with why under New Password or the buttons; or
    /// closed when the account page took over or the user cancelled the server's own step.
    package static func passwordSheet(after outcome: PasswordChangeOutcome, server: String) -> PasswordSheetState? {
        switch outcome {
        case .changed:
            .changed
        case .tooWeak(let shortfall):
            .editing(newPassword: AccountFormCopy.passwordNeeds(shortfall.unmet.map(AuthCopy.requirement)), other: nil)
        case .refusedAsWeakByServer:
            .editing(newPassword: AccountFormCopy.passwordTooWeak(server), other: nil)
        case .openedAccountPage:
            nil
        case .notPermittedByServer:
            .editing(newPassword: nil, other: AccountFormCopy.passwordManaged(server))
        case .needsFullAccount:
            .editing(newPassword: nil, other: AccountFormCopy.needsFullAccount)
        case .cancelled:
            .editing(newPassword: nil, other: nil)
        case .serverFactsUnknown:
            .editing(newPassword: nil, other: AccountFormCopy.passwordFailed)
        case .ended(let end):
            .editing(newPassword: nil, other: AccountFormCopy.passwordFailed(passwordNotice(end), said: Self.serverWords(end)))
        }
    }

    /// What the server said when it refused a password change, if it gave a reason (C-426).
    private static func serverWords(_ end: OwnerOperationEnd) -> UserText? {
        guard case .ended(.failed(_, let said)) = end else {
            return nil
        }
        return said
    }

    /// Why a password change's run ended without changing it, as the profile rows say it (C-426): the server's refusal,
    /// no answer, a restriction or an unfinishable check; none when the run gives no reason to name.
    private static func passwordNotice(_ end: OwnerOperationEnd) -> ConnectionNotice? {
        switch end {
        case .ended(.failed(let reason, _)): ConnectionNotice(reason)
        case .ended(.authenticationUnavailable(let impasse)): .authenticationUnavailable(impasse)
        case .ended(.parked(.accountRestricted)): .accountRestricted(nil)
        case .ended(.parked): .sessionNeedsAttention
        case .interrupted(.mayHaveLeft): .noAnswer
        case .notOwned, .storeUnreadable: .internalFault
        case .ended(.succeeded), .ended(.cancelled), .interrupted(.held): nil
        }
    }

    /// The failure line of a profile write's `outcome` on `row`, or none when it was applied.
    static func failure(of outcome: ProfileEditOutcome, row: AccountFormRow, retry: AccountFormAction, server: String, attempt: Int) -> AccountFormFailure? {
        let sentence =
            switch row {
            case .name: AccountFormCopy.nameFailed
            case .photo: AccountFormCopy.photoFailed
            case .timeZone, .showOnline, .status, .contacts: AccountFormCopy.timeZoneFailed
            }
        switch outcome {
        case .done:
            return nil
        case .notPermittedByServer:
            let managed =
                switch row {
                case .name: AccountFormCopy.nameManaged(server)
                case .photo: AccountFormCopy.photoManaged(server)
                case .timeZone, .showOnline, .status, .contacts: sentence
                }
            return AccountFormFailure(row: row, sentence: managed, retry: nil, attempt: attempt)
        case .needsFullAccount:
            return AccountFormFailure(row: row, sentence: AccountFormCopy.needsFullAccount, retry: nil, attempt: attempt)
        case .tooLarge:
            return AccountFormFailure(row: row, sentence: row == .photo ? AccountFormCopy.photoTooLarge(server) : sentence, retry: nil, attempt: attempt)
        case .unreadableImage:
            return AccountFormFailure(row: row, sentence: row == .photo ? AccountFormCopy.photoUnreadable : sentence, retry: nil, attempt: attempt)
        case .failed(let notice):
            return AccountFormFailure(row: row, sentence: sentence + " " + AuthCopy.connection(notice), retry: retry, attempt: attempt)
        }
    }

    /// The failure line of a presence write's `outcome` on `row`, or none when it was recorded.
    static func failure(of outcome: PresenceChoiceOutcome, row: AccountFormRow, retry: AccountFormAction, attempt: Int) -> AccountFormFailure? {
        let sentence = row == .status ? AccountFormCopy.statusFailed : AccountFormCopy.showOnlineFailed
        switch outcome {
        case .recorded: return nil
        case .notRecorded: return AccountFormFailure(row: row, sentence: sentence, retry: retry, attempt: attempt)
        case .invalidStatus: return AccountFormFailure(row: row, sentence: AccountFormCopy.statusTooLong, retry: nil, attempt: attempt)
        }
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
        PrivacyFacts(
            account: account, server: server, allowInvitations: nil, blocked: isGuest ? nil : blockedCard, blockFailure: isGuest ? nil : blockFailure,
            sharingPolicy: sharingPolicy)
    }

    /// Shows the outcome of a write of `row`: its failure line, or none once a write of the row succeeded. The other
    /// rows keep theirs.
    private func ended(_ row: AccountFormRow, _ failure: (Int) -> AccountFormFailure?) {
        formFailureCount += 1
        formFailures[row] = failure(formFailureCount)
        refreshForm()
    }

    /// Shows how a password change ended: on its own sheet while that sheet is open (still sending: no other password
    /// sheet opens while a change is sent), otherwise under Change Password…, so a closed sheet never reopens and no
    /// later sheet takes another change's result (audit once-and-order-2, G5-2).
    private func passwordChangeEnded(_ outcome: PasswordChangeOutcome, server: String) {
        passwordSending = false
        let sheet = Self.passwordSheet(after: outcome, server: server)
        if builtForm?.passwordSheet == .sending {
            builtForm?.showPasswordSheet(sheet)
        } else {
            passwordLine = Self.passwordLine(after: sheet)
            refreshForm()
        }
    }

    /// What the Password section says of a change that would have ended its sheet at `sheet`: the change, or the
    /// sentence the sheet would have shown; nothing for a cancelled change or one the account page took over.
    static func passwordLine(after sheet: PasswordSheetState?) -> PasswordLine? {
        switch sheet {
        case .changed: .changed
        case .editing(let newPassword, let other): (newPassword ?? other).map(PasswordLine.failed)
        case .sending, nil: nil
        }
    }

    /// Carries out a form action. A write runs at once and its failure shows under its row, which returns to the stored
    /// value (`failedSettingsWriteRestoresTheRowAndSaysWhy`).
    private func perform(_ action: AccountFormAction) {
        let settings = session.settings
        let server = server
        switch action {
        case .setName(let name):
            tasks.spawn { [weak self] in
                let outcome = await settings.profile.setDisplayName(name)
                self?.ended(.name) { Self.failure(of: outcome, row: .name, retry: action, server: server, attempt: $0) }
            }
        case .choosePhoto(let file):
            // The open panel offered images only (`FileChoosing.choosePicture`); the picture is decoded away from the main
            // actor and shown in the Photo sheet, and nothing is uploaded before its Save.
            photoChoices += 1
            let choice = photoChoices
            tasks.spawn { [weak self] in
                let image = await ProfileSettings.preview(of: file)
                await self?.photoDecoded()
                guard let self, photoChoices == choice else {
                    return
                }
                guard let image else {
                    Log.ui.notice("profile photo: the chosen file is not a picture Fabric reads")
                    ended(.photo) { AccountFormFailure(row: .photo, sentence: AccountFormCopy.photoUnreadable, retry: nil, attempt: $0) }
                    return
                }
                Log.ui.notice("profile photo: the Photo sheet opens with the chosen picture")
                form.showPhotoSheet(ProfilePhotoDraft(file: file, image: image))
            }
        case .savePhoto(let crop):
            // The sheet's Save, or Try Again under a failed upload: the picture the sheet showed.
            guard let file = form.photoSheet?.file ?? savedPhoto, !photoUploading else {
                return
            }
            savedPhoto = file
            form.showPhotoSheet(nil)
            photoUploading = true
            refreshForm()
            tasks.spawn { [weak self] in
                let outcome = await settings.profile.setPhoto(file, crop: crop)
                self?.photoUploading = false
                self?.ended(.photo) { Self.failure(of: outcome, row: .photo, retry: action, server: server, attempt: $0) }
            }
        case .closePhotoSheet:
            form.showPhotoSheet(nil)
        case .removePhoto:
            tasks.spawn { [weak self] in
                let outcome = await settings.profile.removePhoto()
                self?.ended(.photo) { Self.failure(of: outcome, row: .photo, retry: action, server: server, attempt: $0) }
            }
        case .setStatus(let text):
            tasks.spawn { [weak self] in
                let outcome = await settings.presence.setStatus(text)
                self?.ended(.status) { Self.failure(of: outcome, row: .status, retry: action, attempt: $0) }
            }
        case .showOnline(let show):
            tasks.spawn { [weak self] in
                let outcome = await settings.presence.setShowOnline(show)
                self?.ended(.showOnline) { Self.failure(of: outcome, row: .showOnline, retry: action, attempt: $0) }
            }
        case .shareTimeZone(let share):
            tasks.spawn { [weak self] in
                let outcome = await settings.profile.shareTimeZone(share ? .share : .stopSharing)
                self?.ended(.timeZone) { Self.failure(of: outcome, row: .timeZone, retry: action, server: server, attempt: $0) }
            }
        case .changePassword:
            if passwordLine != nil {
                passwordLine = nil
                refreshForm()
            }
            form.showPasswordSheet(passwordSending ? .sending : .editing(newPassword: nil, other: nil))
        case .submitPassword(let current, let new, let signOutOthers):
            guard PasswordFormReadiness.canSubmit(
                currentRequired: form.facts.asksCurrentPassword, hasCurrent: !current.isEmpty, hasNew: !new.isEmpty,
                matches: true, pending: passwordSending)
            else { return }
            passwordSending = true
            form.showPasswordSheet(.sending)
            let request = PasswordChangeRequest(current: current, signOutOthers: signOutOthers)
            tasks.spawn { [weak self] in
                let outcome = await settings.accountSecurity.changePassword(current: request.current, new: new, otherSessions: request.otherSessions)
                self?.passwordChangeEnded(outcome, server: server)
            }
        case .closePasswordSheet:
            form.showPasswordSheet(nil)
        case .signOut:
            parts.leaveAccount(session.surface.key, isGuest)
        case .createAccount:
            parts.guestUpgrades.present(for: session.surface.key)
            readUpgradeState()
        case .manageAccount:
            if case .accountPage(let url) = settings.accountSecurity.actions.password {
                parts.openURL(url)
            }
        case .signOutAll:
            parts.departures.present(.signOutOfAllDevices, for: session.surface.key)
        case .deactivate:
            parts.departures.present(.deactivate, for: session.surface.key)
        case .confirmDeparture(let action, let erase):
            confirmDeparture(action, erase: erase, server: server)
        case .cancelDeparture:
            guard case .running(_, cancellable: true) = form.departureSheet else {
                return
            }
            tasks.spawn { _ = await settings.accountSecurity.cancelDeparture() }
        case .cancelDepartureRequest:
            guard case .outcome(let action, let shown, cancelRequest: true, _) = form.departureSheet else {
                return
            }
            let user = session.surface.account.userId.rawValue
            let pressed = form.departureSheet
            tasks.spawn { [weak self] in
                let cancellation = await settings.accountSecurity.cancelDeparture()
                await self?.departureCancelRead()
                // Only on the sheet it was pressed on: one closed meanwhile stays closed, another departure's is kept.
                guard let self, form.departureSheet == pressed else {
                    return
                }
                form.showDepartureSheet(AccountSheetCopy.sheet(afterCancelling: cancellation, of: action, user: user, server: server, shown: shown))
            }
        case .closeDepartureSheet:
            switch form.departureSheet {
            case .running(_, cancellable: true): perform(.cancelDeparture)
            case .running(_, cancellable: false): break
            case .asking, .outcome, .none: form.showDepartureSheet(nil)
            }
        case .submitUpgrade(let password):
            submitUpgrade(password, server: server)
        case .closeUpgradeSheet:
            if form.upgradeSheet != .creating {
                form.showUpgradeSheet(nil)
            }
        case .createNewAccount:
            form.showUpgradeSheet(nil)
            parts.addAccount()
        case .identityServer(let action):
            identityServer.perform(action)
        case .findMe(let address, let on):
            findMe.set(address, on: on)
        case .submitFindMeCode(let code):
            findMe.submit(code)
        case .closeFindMeSheet:
            findMe.cancel()
        case .readPresence:
            session.settings.presence.reread()
            session.settings.presence.recheck()
        case .readContacts:
            refreshForm()
            tasks.spawn { await settings.contacts.refresh() }
        case .removeContact(let shown):
            askToRemoveContact(shown, server: server)
        case .addContact(let kind):
            pendingContact = nil
            contactSheets += 1
            form.showContactSheet(.entering(kind, problem: nil))
        case .submitContact(let entry):
            submitContact(entry, server: server)
        case .submitContactCode(let typed):
            guard let pending = pendingContact, case .enterCode(let kind, let address, _) = form.contactSheet else {
                return
            }
            let number = contactSheets
            form.showContactSheet(.verifying(kind, address: address))
            tasks.spawn { [weak self] in
                let outcome = await settings.contacts.enterCode(typed, for: pending)
                self?.codeEntered(outcome, kind: kind, shown: address, server: server, sheet: number)
            }
        case .resendContact:
            guard let pending = pendingContact, let resending = form.contactSheet?.startResending else {
                return
            }
            let number = contactSheets
            form.showContactSheet(resending)
            tasks.spawn { [weak self] in
                let start = await settings.contacts.resend(pending)
                guard let self, contactSheets == number, form.contactSheet == resending else { return }
                switch start {
                case .refused(let refusal):
                    form.showContactSheet(resending.resendRefused(Self.sentence(refusal, server: server)))
                case .notPermittedByServer, .serverFactsUnknown, .needsFullAccount:
                    form.showContactSheet(resending.resendRefused(AccountFormCopy.addressFailed))
                case .enterCode, .followTheLink, .openedAccountPage:
                    started(start, kind: resending.kind, shown: Self.shown(pending.address), server: server, sheet: number)
                }
            }
        case .finishContact:
            guard let pending = pendingContact, let sheet = form.contactSheet else {
                return
            }
            switch sheet {
            case .confirming:
                finishContact(pending, kind: sheet.kind, via: .link, server: server)
            case .verifiedCode(_, _, _, canRetry: true):
                finishContact(pending, kind: sheet.kind, via: .code, server: server)
            default: break
            }
        case .closeContactSheet:
            pendingContact = nil
            contactSheets += 1
            form.showContactSheet(nil)
        }
    }

    /// Opens the departure consent of `action` (DESIGN 3.30.5) once Account Information's button reached the slot: only
    /// for an action the server takes natively now, read again from its facts, so no native consent opens on an OAuth
    /// server; on OAuth, Deactivate Account… opens the account page instead. Sign Out of All Devices? reads first which
    /// message keys this Mac would lose, as Sign Out… does, and warns as well when that could not be read; a consent
    /// opened while it reads is kept.
    package func presentDeparture(_ action: AccountDepartureAction) {
        let security = session.settings.accountSecurity
        let offer = action == .signOutOfAllDevices ? security.actions.signOutEverywhere : security.actions.deactivation
        switch offer {
        case .native:
            break
        case .accountPage(let url) where action == .deactivate:
            parts.openURL(url)
            return
        case .accountPage, .notOffered, .needsFullAccount, .unknown:
            Log.ui.fault("a departure consent was asked for an action the server does not take from Fabric")
            return
        }
        guard form.departureSheet == nil else {
            return
        }
        let user = session.surface.account.userId.rawValue
        let erasure = action == .deactivate && security.actions.erasure == .offered
        let readers = session.surface.readers
        let readRisk = parts.signOutRisk
        tasks.spawn { [weak self] in
            var keys: String?
            if action == .signOutOfAllDevices {
                keys = AppCopy.signOutEverywhereKeys(await readRisk(readers))
            }
            // Another consent opened while the keys were read (Deactivate Account… pressed meanwhile) stays: the one the
            // person asked for last is never swapped under the cursor.
            guard let self, form.departureSheet == nil else {
                return
            }
            form.showDepartureSheet(.asking(DepartureConsentFacts(action: action, user: user, offersErasure: erasure, keysAtRisk: keys)))
        }
    }

    /// The consent's destructive button: only it builds the consent the departure takes (BB 5.4); the sheet follows the
    /// run and ends with its outcome. A run that stopped while a stage waited removes its intent first, as the stage's
    /// Cancel would.
    private func confirmDeparture(_ action: AccountDepartureAction, erase: Bool, server: String) {
        guard case .asking = form.departureSheet else {
            return
        }
        let consent = DestructiveConsent(confirming: .account(session.surface.key))
        let security = session.settings.accountSecurity
        let user = session.surface.account.userId.rawValue
        form.showDepartureSheet(.running(action, cancellable: true))
        tasks.spawn { [weak self] in
            let result: AccountDepartureResult =
                switch action {
                case .signOutOfAllDevices: await security.signOutEverywhere(consent: consent)
                case .deactivate: await security.deactivate(erasure: erase ? .eraseContent : .keepContent, consent: consent)
                }
            var next = AccountSheetCopy.sheet(after: result, of: action, user: user, server: server)
            if case .departed(.stayed(.interrupted(.held(.awaitingUser)))) = result, case .outcome(_, let shown, _, _) = next {
                let cancellation = await security.cancelDeparture()
                next = AccountSheetCopy.sheet(afterCancelling: cancellation, of: action, user: user, server: server, shown: shown) ?? next
            }
            self?.form.showDepartureSheet(next)
        }
    }

    /// Opens a guest's Create an Account sheet (DESIGN 3.22.11), from Create Account… wherever it was pressed.
    package func presentUpgrade() {
        guard isGuest, form.upgradeSheet == nil, parts.upgradeGuest != nil else {
            return
        }
        form.showUpgradeSheet(.editing(problem: nil))
        readUpgradeState()
    }

    /// Create an Account's Continue: the password is checked against the specification's SHOULD first, as Change
    /// Password checks it; then the upgrade runs, the server's stages on the panes' authentication sheet, and the sheet
    /// shows its end.
    private func submitUpgrade(_ typed: String, server: String) {
        guard let upgrade = parts.upgradeGuest, form.upgradeSheet != .creating else {
            return
        }
        do throws(PasswordShortfall) {
            _ = try StrongPassword(typed)
        } catch {
            form.showUpgradeSheet(.editing(problem: AccountFormCopy.passwordNeeds(error.unmet.map(AuthCopy.requirement))))
            return
        }
        let key = session.surface.key
        let stages = session.settings.stages
        form.showUpgradeSheet(.creating)
        readUpgradeState()
        tasks.spawn { [weak self] in
            let outcome = await upgrade(key, Passphrase(typed), stages.responder(for: .guestUpgrade))
            stages.ended(.guestUpgrade)
            self?.form.showUpgradeSheet(AccountSheetCopy.sheet(after: outcome, server: server))
            self?.readUpgradeState()
        }
    }

    /// A listed address's remove button (DESIGN 3.24.2): asks on the Settings window first, Cancel the default; once
    /// confirmed, removes the address from the account and says under the card when it failed, or when the identity
    /// server could not unbind it.
    private func askToRemoveContact(_ shown: String, server: String) {
        guard case .loaded(let list) = session.settings.contacts.contacts, let contact = list.first(where: { $0.address == shown }) else {
            return
        }
        let contacts = session.settings.contacts
        let question = Confirmation(
            message: L10n.contactRemoveQuestion(address: shown), detail: L10n.contactRemoveDetail(server: server), confirmTitle: L10n.contactRemoveButton(),
            destructive: true)
        session.ui.confirm(question, on: parts.settingsWindow()) { [weak self] answer in
            guard case .confirmed = answer, let self else {
                return
            }
            tasks.spawn { [weak self] in
                let outcome = await contacts.remove(contact)
                self?.ended(.contacts) { attempt in
                    switch outcome {
                    case .done(unbind: .noSupport):
                        AccountFormFailure(row: .contacts, sentence: L10n.contactMayStillBeLinked(address: shown), retry: nil, attempt: attempt)
                    case .done, .cancelled, .openedAccountPage:
                        nil
                    case .notValidatedYet, .refused, .notPermittedByServer, .serverFactsUnknown, .needsFullAccount, .ended:
                        AccountFormFailure(row: .contacts, sentence: L10n.contactRemoveFailed(), retry: nil, attempt: attempt)
                    }
                }
            }
        }
    }

    /// The add sheet's first Continue: asks the server to validate the typed address.
    private func submitContact(_ entry: ContactEntry, server: String) {
        let settings = session.settings
        let kind: ContactKind
        let address: ContactAddress
        switch entry {
        case .email(let text):
            kind = .email
            address = .email(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case .phone(let country, let number):
            kind = .phone
            do throws(PhoneNumberError) {
                address = .phone(try PhoneNumber(country: country, number: number))
            } catch {
                form.showContactSheet(.entering(.phone, problem: AccountFormCopy.addressFailed))
                return
            }
        }
        form.showContactSheet(.sending(kind))
        let number = contactSheets
        tasks.spawn { [weak self] in
            let start = await settings.contacts.add(address)
            self?.started(start, kind: kind, shown: Self.shown(address), server: server, sheet: number)
        }
    }

    /// The page after a validation request of the add sheet numbered `sheet`: the code page, the confirmation page, or
    /// the first page with why it was refused; an account page opened instead closes the sheet. An answer for a sheet
    /// that was closed since changes nothing.
    private func started(_ start: ContactStart, kind: ContactKind, shown: String, server: String, sheet: Int) {
        guard contactSheets == sheet, form.contactSheet != nil else {
            return
        }
        switch start {
        case .enterCode(let pending):
            pendingContact = pending
            form.showContactSheet(.enterCode(kind, address: shown, problem: nil))
        case .followTheLink(let pending):
            pendingContact = pending
            form.showContactSheet(.confirming(kind, address: shown, problem: nil))
        case .refused(let refusal):
            form.showContactSheet(.entering(kind, problem: Self.sentence(refusal, server: server)))
        case .openedAccountPage:
            pendingContact = nil
            form.showContactSheet(nil)
        case .notPermittedByServer, .serverFactsUnknown, .needsFullAccount:
            form.showContactSheet(.entering(kind, problem: AccountFormCopy.addressFailed))
        }
    }

    /// The code page's Verify of the add sheet numbered `sheet` answered: a validated code adds the address; otherwise
    /// the code page says why. An answer for a sheet that was closed since changes nothing.
    private func codeEntered(_ outcome: ContactCodeOutcome, kind: ContactKind, shown: String, server: String, sheet: Int) {
        guard contactSheets == sheet, let pending = pendingContact, case .verifying = form.contactSheet else {
            return
        }
        let problem: String
        switch outcome {
        case .submitted(.validated):
            finishContact(pending, kind: kind, via: .code, server: server)
            return
        case .submitted(.wrongCode), .invalid:
            problem = AccountFormCopy.wrongCode
        case .submitted(.sessionExpired):
            problem = AccountFormCopy.codeExpired
        case .submitted(.validatesByLink):
            form.showContactSheet(.confirming(kind, address: shown, problem: nil))
            return
        case .submitted(.untrustedSubmitURL):
            problem = AccountFormCopy.codeAddressUntrusted(server)
        case .submitted(.tooManyAttempts):
            problem = AccountFormCopy.codeAttemptsLimited(server)
        case .failed(let refusal):
            problem = Self.sentence(refusal, server: server)
        }
        form.showContactSheet(.enterCode(kind, address: shown, problem: problem))
    }

    /// Adds the validated address, keeping the original challenge method for the result and a retry.
    private func finishContact(_ pending: ContactValidation, kind: ContactKind, via method: ContactValidationMethod, server: String) {
        let settings = session.settings
        let shown = Self.shown(pending.address)
        let number = contactSheets
        let finishing = ContactSheetState.finishing(kind, address: shown, via: method)
        form.showContactSheet(finishing)
        tasks.spawn { [weak self] in
            let outcome = await settings.contacts.finishAdding(pending)
            guard let self, contactSheets == number, form.contactSheet == finishing else {
                return
            }
            let problem: String?
            switch outcome {
            case .done:
                pendingContact = nil
                form.showContactSheet(nil)
                refreshForm()
                return
            case .notValidatedYet:
                let challenge: ContactSheetState = method == .code
                    ? .enterCode(kind, address: shown, problem: AccountFormCopy.codeExpired)
                    : .confirming(kind, address: shown, problem: AccountFormCopy.linkNotOpened)
                form.showContactSheet(challenge)
                return
            case .refused(let refusal): problem = Self.sentence(refusal, server: server)
            case .cancelled: problem = method == .code ? AccountFormCopy.addingAddressCancelled : nil
            case .openedAccountPage, .notPermittedByServer, .serverFactsUnknown, .needsFullAccount, .ended: problem = AccountFormCopy.addressFailed
            }
            switch method {
            case .code:
                let canRetry = Self.mayRetryAdding(outcome)
                let sentence = !canRetry && problem == AccountFormCopy.addressFailed ? AccountFormCopy.cannotAddAddress : problem
                form.showContactSheet(.verifiedCode(kind, address: shown, problem: sentence, canRetry: canRetry))
            case .link:
                form.showContactSheet(.confirming(kind, address: shown, problem: problem))
            }
        }
    }

    /// A known short-lived refusal or cancelled authentication can retry the same validation session.
    private static func mayRetryAdding(_ result: ContactChangeOutcome) -> Bool {
        switch result {
        case .cancelled, .serverFactsUnknown, .ended(.notOwned),
            .refused(.failed(.connectivity)), .refused(.failed(.rateLimited)), .refused(.failed(.serverUnavailable)): true
        default: false
        }
    }

    /// The address as the sheet names it.
    private static func shown(_ address: ContactAddress) -> String {
        switch address {
        case .email(let text): text
        case .phone(let number): number.number
        }
    }

    /// The inline error line of a refused address.
    private static func sentence(_ refusal: ContactRefusal, server: String) -> String {
        switch refusal {
        case .inUse: AccountFormCopy.addressInUse
        case .denied, .mediumNotSupported: AccountFormCopy.addressDenied(server)
        case .failed: AccountFormCopy.addressFailed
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
            blocked.unblockRecorded(id)
            blockFailure = nil
            privacy.show(privacyFacts())
            tasks.spawn { [weak self] in
                let outcome = await backend.unignore(user, capabilities: capabilities)
                guard let self else {
                    return
                }
                if let failure = Self.blockFailure(of: outcome, action: action, sentence: PrivacyCopy.unblockFailed(id)) {
                    blocked.unblockFailed(id)
                    blockFailure = failure
                }
                await readBlocked()
            }
        case .block(let id):
            guard let user = try? UserId(id) else {
                return
            }
            blockFailure = nil
            privacy.show(privacyFacts())
            tasks.spawn { [weak self] in
                let outcome = await backend.ignore(user, capabilities: capabilities)
                guard let self else {
                    return
                }
                if let failure = Self.blockFailure(of: outcome, action: action, sentence: PrivacyCopy.blockFailed(id)) {
                    blockFailure = failure
                } else {
                    blocked.blockRecorded(id)
                }
                await readBlocked()
            }
        case .readBlocked:
            tasks.spawn { [weak self] in await self?.readBlocked() }
        case .sharingPolicy(let policy):
            guard policy != sharingPolicy else {
                return
            }
            let commands = session.surface.commands
            tasks.spawn {
                do {
                    _ = try await commands.submit(try Command(SharingPolicyCommand(.account(policy)), lane: .independent, origin: .ui))
                } catch {
                    Log.ui.error("the account's key sharing could not be recorded: \(cases: error)")
                }
            }
        case .allowInvitations:
            return
        }
    }

    /// The failure line of a block or unblock's `outcome`, or none when it was recorded: Try Again only where asking
    /// again can help.
    static func blockFailure(of outcome: IgnoreOutcome, action: PrivacyAction, sentence: String) -> BlockFailure? {
        switch outcome {
        case .recorded: nil
        case .refusedOwnUser: BlockFailure(sentence: PrivacyCopy.blockSelf, retry: nil)
        case .needsFullAccount: BlockFailure(sentence: PrivacyCopy.blockNeedsFullAccount, retry: nil)
        case .failed: BlockFailure(sentence: sentence, retry: action)
        }
    }
}

/// The ignore list as Settings last read it.
nonisolated package enum BlockedRead: Sendable, Equatable {
    /// The first read has not answered.
    case reading
    /// The user IDs.
    case read([String])
    /// The first read failed.
    case failed
}

/// What Account Information's profile photo offers (3.24.2): its menu's Choose Photo… and Remove Photo, and the line that
/// says the server manages it.
nonisolated struct PhotoOffer: Sendable, Equatable {
    /// Choose Photo….
    let editable: Bool
    /// The line "example.org manages your photo.".
    let managed: Bool
    /// Remove Photo.
    let removable: Bool
}

/// The Blocked people card's bookkeeping (3.24.6): the ignore list as last read, the reads in flight, and the blocks
/// and unblocks recorded that no read has shown yet. Reads can finish out of order (the account-data watcher and every
/// block or unblock start one), so an older read's answer or failure never replaces a newer one; an unblock is hidden
/// and a block shown until a read echoes it, and a failed unblock shows the person again.
///
/// ```swift
/// let read = list.beginRead()
/// if list.finish(read, with: ids) { show(list.card) }
/// ```
nonisolated package struct BlockedList: Sendable, Equatable {
    /// The ignore list as last read.
    package private(set) var read = BlockedRead.reading
    /// The reads, in the order they started.
    private var reads = ReadOrder()
    /// Unblocks recorded that no read has shown yet: hidden from the card until the list echoes them.
    package private(set) var unblocking: Set<String> = []
    /// Blocks recorded that no read has shown yet: shown on the card until the list echoes them.
    package private(set) var blocking: Set<String> = []

    /// Nothing read yet.
    package init() {}

    /// Starts a read: its number.
    package mutating func beginRead() -> Int {
        reads.begin()
    }

    /// Read `number` answered `ids`: answers whether it was taken (no later read had answered); a taken answer drops
    /// the unblocks it no longer lists and the blocks it lists.
    package mutating func finish(_ number: Int, with ids: [String]) -> Bool {
        guard reads.admits(number) else {
            return false
        }
        read = .read(ids)
        unblocking = unblocking.filter { ids.contains($0) }
        blocking = blocking.filter { !ids.contains($0) }
        return true
    }

    /// Read `number` failed: answers whether it was taken; a first read's failure says so, a later one keeps the list.
    package mutating func fail(_ number: Int) -> Bool {
        guard reads.admits(number) else {
            return false
        }
        if case .reading = read {
            read = .failed
        }
        return true
    }

    /// An unblock of `id` was asked for: the card hides the person at once.
    package mutating func unblockRecorded(_ id: String) {
        unblocking.insert(id)
        blocking.remove(id)
    }

    /// The unblock of `id` failed: the card shows the person again.
    package mutating func unblockFailed(_ id: String) {
        unblocking.remove(id)
    }

    /// A block of `id` was recorded: the card shows the person until a read lists them.
    package mutating func blockRecorded(_ id: String) {
        unblocking.remove(id)
        blocking.insert(id)
    }

    /// The card: loading, failed, or the listed people with the recorded blocks and without the recorded unblocks, by
    /// user ID.
    package var card: BlockedCard {
        switch read {
        case .reading:
            .loading
        case .failed:
            .failed
        case .read(let ids):
            .listed(Set(ids).subtracting(unblocking).union(blocking).sorted().map { BlockedPerson(userId: $0, name: nil) })
        }
    }
}

/// What the Settings panes act through: the registry's signed-in accounts and their open sessions, the window's
/// preferences and their effects, the opened accounts' media caches, the cameras and capture permissions, the panels,
/// prompts and System Settings opener, the storage pane's file access and drafts, the log exporter, agent access, the
/// departure consent's slot and the window's clocks.
@MainActor
package struct SettingsWindowParts {
    var softwareUpdates: UpdateCoordinator? = nil
    /// The sessions the composition opened.
    package let sessions: () -> [AccountSession]
    /// The registry's signed-in accounts (`active` or `softLoggedOut`), in the registry's order, or that the registry
    /// cannot be read now.
    package let accounts: () async -> AccountsReading
    /// What Settings says about server sign-outs (`AppProcess.signOutNotices`).
    package var signOutNotices: () async -> [SignOutNotice] = { [] }
    /// A press on a sign-out notice's button (`WindowProcessParts.signOutNoticeAction`).
    package var signOutNoticeAction: (AccountKey, SignOutNoticeKind) async -> Void = { _, _ in }
    /// Reads which message keys a sign-out would lose (`WindowProcessParts.signOutRisk`).
    package var signOutRisk: @Sendable (ReaderPool) async -> SignOutRisk? = { await SignOutRisk.read(from: $0) }
    /// Opens an account's session for its panes without showing it in the main window.
    package let openSession: (AccountKey) async -> AccountSession?
    /// Whether the link preview rows have anything to set for the signed-in accounts (3.24.7).
    package let linkPreviewReach: () -> LinkPreviewReach
    /// The app-wide rows' values now.
    package let preferences: () -> SettingsPreferenceValues
    /// Appearance › Theme's model (DESIGN.md 2.7.6), which the window's themes keep.
    package let themes: ThemeSettingsModel
    /// Applies and keeps a change of the app-wide rows, from the values before it to the values after it: only the rows
    /// that changed are applied.
    package let keepPreferences: (SettingsPreferenceValues, SettingsPreferenceValues) -> Void
    /// The media caches of every account signed in on this Mac, opened or not.
    package let mediaCaches: () async -> [DiskMediaCache]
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
    /// Whether Messages & media offers the activity section (`InterfaceParts.activityLinesOffered`).
    package var activityLinesOffered = true
    /// Opens an account's conversation in the main window, in front (Show in Conversation on an activity row, C-279).
    package var showConversation: (AccountKey, RoomId) -> Void = { _, _ in }
    /// The open and save panels.
    package let chooser: any FileChoosing
    /// Opens a web page (an account-management link) in the default browser.
    package let openURL: (URL) -> Void
    /// The banners' fixes, which the notification pane's buttons share.
    package let bannerActions: any BannerActions
    /// The live C37 storage warning of the main window's shown account.
    package var storageWarning: () -> HealthCard? = { nil }
    /// The damaged `ui.sqlite` files.
    package let damagedFiles: any DamagedUIStateAccess
    /// The draft store salvaged drafts go back into.
    package let drafts: any DraftRestoring
    /// Writes the log file of Export Logs.
    package let exporter: any LogExporting
    /// The role's clocks (`InterfaceParts.time`), which the Advanced pane's export times its wait on.
    package let time: TimeSource
    /// Where Settings' announcements go (Export Logs' outcome).
    package let poster: any AccessibilityPosting
    /// Whether VoiceOver runs, read before an announcement.
    package let screenReader: any ScreenReaderStatus
    /// Agent access's preference and the apps that use it.
    package let agents: SettingsAgentParts
    /// This bundle's `fabric-mcp` helper, which the Agents pane names and Copy Setup writes into the set-up.
    package let helperPath: String
    /// Puts text on the pasteboard (Copy Setup).
    package let copyText: (String) -> Void
    /// Puts a secret on the pasteboard, marked and taken off after its time (a recovery key's Copy, `SecretCopies`).
    package let copySecret: (String) -> Void
    /// Opens the window's sign-in for another account.
    package let addAccount: () -> Void
    /// Asks, then signs an account out of this Mac (`true`: a guest, removed instead): Sign Out… and Remove Guest
    /// Account….
    package let leaveAccount: (AccountKey, Bool) -> Void
    /// W14.13's departure consent.
    package let departures: AccountDepartureSlot
    /// W14.11's Create an Account sheet.
    package let guestUpgrades: GuestUpgradeSlot
    /// Runs one upgrade attempt of a guest with the password the person chose, the server's stages answered through the
    /// responder; nil where the process offers no upgrade.
    package let upgradeGuest: ((AccountKey, Passphrase, any UIAResponder) async -> GuestUpgradeOutcome)?
    /// What a guest's removal question would say now: `unavailable` while its upgrade attempt runs, when Remove Guest
    /// Account… is disabled with "Creating your account…" (3.24.2).
    package let guestRemoval: (AccountKey) async -> GuestRemovalConfirmation
}

/// Orders the answers of reads that can finish out of order (the ignore list is read at every account-data change and
/// after every block or unblock): a read's answer is admitted only when no read that started after it was admitted, so
/// an older answer never shows a person just unblocked as blocked again.
///
/// ```swift
/// let read = order.begin()
/// let answer = await list()
/// if order.admits(read) { show(answer) }
/// ```
nonisolated package struct ReadOrder: Sendable, Equatable {
    /// The reads started so far.
    private var started = 0
    /// The newest read admitted.
    private var admitted = 0

    /// No read yet.
    package init() {}

    /// Starts a read: its number.
    package mutating func begin() -> Int {
        started += 1
        return started
    }

    /// Whether no newer request has started.
    package func isLatest(_ read: Int) -> Bool { read == started }

    /// Whether read `read`'s answer may be shown: no later read's answer was shown. Admitting it makes it the newest.
    package mutating func admits(_ read: Int) -> Bool {
        guard read > admitted else {
            return false
        }
        admitted = read
        return true
    }
}

/// What Change Password's Continue sends (3.24.2): an empty Current Password as none, so the server's own stage asks
/// for it, and "Sign out of your other devices" as signing them out (`logout_devices` true), unchecked as keeping them.
nonisolated package struct PasswordChangeRequest: Sendable, Equatable {
    /// The current password, nil when the field was left empty.
    package let current: String?
    /// What happens to the account's other sessions.
    package let otherSessions: OtherSessions

    /// The request of the sheet's fields.
    package init(current: String, signOutOthers: Bool) {
        self.current = current.isEmpty ? nil : current
        otherSessions = signOutOthers ? .signOut : .keep
    }
}

/// Sign Out… and Remove Guest Account… once the person confirmed them in Settings (3.24.2, 3.22.11): only that
/// confirmation constructs the consent the departure takes (BB 5.4).
enum SettingsDeparture {
    /// Signs `account` out of this Mac through the logout journal, or removes the guest `account`, leaving its
    /// conversations when the person kept "Leave conversations" checked; whether the departure started.
    static func leave(_ account: AccountKey, as departure: LeaveKind, runtime: ProcessRuntime) async -> Bool {
        if case .removeGuest(let leaveConversations) = departure {
            let consent = DestructiveConsent(confirming: .account(account))
            switch await runtime.guestRemoval().remove(account, consent: consent, leaveConversations: leaveConversations) {
            case .removalStarted, .upgradeFinished:
                return true
            case .unavailable, .notAGuest, .failed, .conversationsUnreadable:
                Log.ui.notice("a guest account could not be removed")
                return false
            }
        }
        do throws(LogoutStartFailure) {
            let consent = DestructiveConsent(confirming: .account(account))
            _ = try await runtime.journal.beginLogout(account, consent: consent)
            return true
        } catch {
            Log.ui.error("the sign-out could not start: \(cases: error)")
            return false
        }
    }
}

/// Clear Media Cache… once the person confirmed it (3.24.7): only that confirmation constructs the consent the deletion
/// takes (ES 1.5.3, backbone 5.4).
package enum SettingsMediaCache {
    /// Deletes every cached file of `caches`; whether every cache was cleared (a cache that could not be is logged and
    /// the others are still cleared).
    package static func clear(_ caches: [DiskMediaCache]) async -> Bool {
        let consent = DestructiveConsent(confirming: .mediaCache)
        var cleared = true
        for cache in caches {
            do {
                try await cache.clear(consent)
            } catch {
                Log.media.error("a media cache could not be cleared: \(cases: error)")
                cleared = false
            }
        }
        return cleared
    }
}
