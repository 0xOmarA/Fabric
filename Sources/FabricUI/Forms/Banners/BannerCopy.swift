internal import FabricStrings
internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricNotify
package import FabricPresentation
package import FabricRuntime
package import FabricSync

/// The sentences of the health banners, the quit sheet's reasons and the button labels (ES 1.8.11, PN 1.10).
///
/// One exhaustive function per kind of fact, so the compiler asks for a sentence whenever a case is added. The
/// text is English and lives here until FabricStrings carries these keys (a package request of W11.4).
///
/// ```swift
/// Text(BannerCopy.text(of: content.banner))
/// ```
nonisolated package enum BannerCopy {
    /// The complete recovery consequence at the sidebar's narrower measure.
    package static var recoverySidebar: String { L10n.bannerRecoverySidebar() }

    /// The sentence of a banner, naming the cause.
    package static func text(of banner: HealthBanner) -> String {
        switch banner {
        case .storage(.unavailable(let problem)): storage(problem)
        case .storage(.integrity(let problem)): integrity(problem)
        case .session(let session): self.session(session)
        case .delivery(let problem): delivery(problem)
        case .offline: "You are offline. Fabric reconnects by itself."
        case .ownershipBlocked: "Another part of Fabric is not letting go of this account. Fabric keeps trying."
        case .sealingKeyWaiting(let reason): sealingKey(reason)
        case .openingAccount: "Fabric is opening this account. It continues by itself."
        case .identityChanged(let change):
            switch change.previousStanding {
            case .verified: "The identity of your account changed after you had verified it. Check it in Security before trusting new devices."
            case .pinned: "The identity of your account changed. Check it in Security."
            }
        case .thisMacUnverified: L10n.bannerThisMacUnverified()
        case .identitySetupNeedsYou: L10n.bannerIdentitySetupNeedsYou()
        case .recoveryNotSetUp: L10n.bannerRecoveryNotSetUp()
        case .recoveryKeyNotSaved: L10n.bannerRecoveryKeyNotSaved()
        case .backupKeyNotHere: L10n.bannerBackupKeyNotHere()
        case .changeNotSaved(let change): L10n.bannerChangeNotSavedDetails(setting: name(of: change.setting), reason: sentence(of: change.reason))
        case .forwardFailure(let notice): notice.text
        }
    }

    /// The name of a setting whose change the server refused, as the footer's line says it.
    package static func name(of setting: RefusedSetting) -> String {
        switch setting {
        case .blockedPeople: L10n.refusedSettingBlockedPeople()
        case .invitations: L10n.refusedSettingInvitations()
        case .emojiAndStickerPacks: L10n.refusedSettingPacks()
        case .conversationSection: L10n.refusedSettingConversationSection()
        case .identityServer: L10n.refusedSettingIdentityServer()
        case .activityLines: L10n.refusedSettingActivityLines()
        case .conversationActivityLines: L10n.refusedSettingConversationActivity()
        case .notifications: L10n.refusedSettingNotifications()
        }
    }

    /// Why the server refused a change, as one sentence.
    static func sentence(of reason: RefusalReason) -> String {
        switch reason {
        case .notAllowed: L10n.bannerRefusalNotAllowed()
        case .changedElsewhere: L10n.bannerRefusalChangedElsewhere()
        case .code(let code): L10n.bannerRefusalCode(code: code)
        case .gaveUp: L10n.bannerRefusalGaveUp()
        case .unknown: L10n.bannerRefusalUnknown()
        }
    }

    /// The notifications banner's sentence while Fabric has never been allowed to show notifications (3.20.2).
    package static let notificationsBannerAsk = "Fabric needs your permission to show notifications."
    /// The notifications banner's sentence while notifications or their alerts are off for Fabric in System Settings.
    package static let notificationsBannerOff = "Notifications are off for Fabric."
    /// The notifications banner's link, as Slack's "Enable notifications" (`states/038`).
    package static let notificationsBannerLink = "Turn on notifications"
    /// The notifications banner's close ✕, for VoiceOver and its tooltip.
    package static let closeBanner = "Close"

    /// The label of a banner's button.
    package static func label(of button: BannerButton) -> String {
        switch button {
        case .openLoginItems: "Open Login Items…"
        case .requestNotificationPermission: "Allow Notifications…"
        case .openNotificationPermissionSettings: "Open Notification Settings…"
        case .showSettings(.storage): "Show Storage…"
        case .showSettings(.privacyAndSecurity): "Open Security…"
        case .showSettings: "Open Settings…"
        case .reauthenticate: "Sign In Again"
        case .reviewRetiredSession: "Review…"
        case .contactAdministrator: "Contact Administrator…"
        case .showNotice: "Show Notice"
        case .verifyThisMac: L10n.bannerVerifyThisMac()
        case .continueIdentitySetup: L10n.bannerContinueIdentitySetup()
        case .setUpRecovery: L10n.bannerSetUpRecovery()
        case .showRecoveryKey: L10n.bannerShowRecoveryKey()
        case .restoreFromRecoveryKey: L10n.bannerRestoreFromRecoveryKey()
        case .retryForward: L10n.mediaOpenTryAgain()
        }
    }

    /// Title of the quit alert (DESIGN.md 3.30.4).
    package static let quitTitle = "Fabric can't notify you while it's closed"
    /// The quit sheet's "Fix" button.
    package static let quitFix = "Fix"
    /// The quit sheet's "Quit Anyway" button.
    package static let quitAnyway = "Quit Anyway"
    /// The per-reason checkbox of the quit alert.
    package static let dontAskAgain = "Don't ask again"
    /// The quit alert's Cancel.
    package static let quitCancel = "Cancel"
    /// The quit alert's sentence while the list of accounts on this Mac cannot be read: the reasons it names are those
    /// of the accounts read last.
    package static let quitAccountsUnreadable = "Fabric can't read the list of accounts right now, so this names the accounts it read last."

    /// The progress line of a catch-up, never a banner: `nil` for every health that is not catching up.
    package static func catchUpLine(_ health: DeliveryHealth) -> String? {
        switch health {
        case .catchingUp(.slowLink): "Catching up on a slow connection…"
        case .catchingUp(.serverPreparing): "The server is preparing your messages…"
        case .healthy, .degraded: nil
        }
    }

    /// The reason a delivery problem gives on the banner and, with "while it is closed", on the quit sheet.
    package static func delivery(_ problem: DeliveryProblem) -> String {
        switch problem {
        case .loginItemNeedsApproval: "Fabric's background item is switched off, so new messages cannot arrive while Fabric is closed."
        case .agentNotRunning: "Fabric's background item is not running, so new messages cannot arrive while Fabric is closed."
        case .agentOutdated: "Fabric is updating its background item."
        case .notificationsNotAuthorized(.notDetermined): "Fabric has not been allowed to show notifications."
        case .notificationsNotAuthorized(.denied): "Notifications are switched off for Fabric in System Settings."
        case .notificationsNotAuthorized(.alertsOff): "Fabric's alerts are switched off in System Settings."
        case .notificationsNotAuthorized(.authorized): "Fabric cannot show notifications right now."
        case .sessionEnded: "Your session ended, so Fabric cannot receive new messages."
        case .sealingKeyUnavailable(let reason): sealingKey(reason)
        case .storageUnavailable(let problem): storage(problem)
        case .storeIntegrity(let problem): integrity(problem)
        case .syncStalled: "Fabric has not heard from the server for a while."
        case .catchUpKeepsFailing: "Fabric stopped while catching up on a large backlog and will not try again until it is updated."
        case .serverResponsesUnreadable: "The server keeps answering with something Fabric cannot read."
        case .resourceLimited: "Your server has reached a usage limit and may refuse messages and other changes until an administrator raises it."
        case .ownershipUnavailable: "Fabric's background item cannot open this account right now."
        case .posterStalled: "Fabric cannot show the notifications it has ready."
        }
    }

    /// The sentence of a storage problem.
    private static func storage(_ problem: StorageProblem) -> String {
        switch problem {
        case .full: "Your disk is full. Fabric can't save new messages until you free some space."
        case .unavailable: "Fabric cannot write to its storage right now and keeps trying."
        case .readOnly: "This account was written by a newer version of Fabric. Update Fabric to use it; nothing was changed."
        case .corrupt: "Fabric found damage in this account's storage. Your data is kept exactly as it is."
        }
    }

    /// The sentence of an integrity problem.
    private static func integrity(_ problem: StoreIntegrityProblem) -> String {
        switch problem {
        case .retired(let reason): retirement(reason)
        case .keyMissing: "The key that protects this account's data is missing from the Keychain. Your data is kept; nothing was deleted."
        }
    }

    /// The sentence of a session that needs the user.
    private static func session(_ session: SessionPresentation) -> String {
        switch session {
        case .softLoggedOut(.refreshTokenExpired): L10n.bannerSessionRenewalStopped()
        case .softLoggedOut(.serverRequested): "Your session ended. Sign in again; your messages and keys stay on this Mac."
        case .softLoggedOut(.upgradeInterrupted): L10n.bannerSessionUpgradeInterrupted()
        case .deviceRevoked: "This device was removed from your account. Your old messages stay readable here."
        case .retired(let reason): retirement(reason)
        case .restricted(.locked): "Your account is locked. Ask the server's administrator."
        case .restricted(.suspended): "Your account is suspended. Ask the server's administrator."
        case .unsupportedStage: "This account needs a newer version of Fabric."
        case .credentialsUnavailable(let reason): sealingKey(reason)
        case .signingOut: "Signing out…"
        case .signingIn: "Setting up your account…"
        case .active: ""
        }
    }

    /// The sentence of a retired store.
    private static func retirement(_ reason: RetirementReason) -> String {
        switch reason {
        case .copiedFromAnotherMac: "This account's data was copied from another Mac. Fabric keeps it read-only; sign in on this Mac to continue."
        case .rolledBack: "This account's data is older than what the server or the Keychain remembers. Fabric keeps it read-only."
        case .deviceRevoked: "This device was removed from your account. Your old messages stay readable here."
        case .sealingKeyLost: "The key that protected this account's data was lost. The old data is kept read-only."
        case .storeMissing: "This account's data is missing from this Mac. Sign in again to start a new copy."
        case .storeIdentityConflict: "This account's data belongs to another session. Fabric keeps it read-only."
        case .replacedAtUpgrade: "This old guest session was replaced by your full account. Its data is kept read-only until you remove it."
        }
    }

    /// The sentence of a key that cannot be read now; Fabric waits and never signs the user out for it.
    private static func sealingKey(_ reason: Unavailability) -> String {
        switch reason {
        case .locked: "Your Keychain is locked. Fabric continues when you unlock it."
        case .interactionRequired: "The Keychain needs your attention before Fabric can read its key. Fabric waits."
        case .denied: "Fabric is not allowed to read its key from the Keychain. Check Keychain Access."
        case .transient: "The Keychain did not answer. Fabric tries again."
        case .storeFailed: "Fabric cannot read the data its key depends on. It keeps trying."
        }
    }
}
