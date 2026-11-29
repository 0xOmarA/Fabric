internal import AppKit
internal import FabricCore
internal import FabricE2EE
package import FabricPresentation
internal import FabricStrings
package import FabricUI

/// What the encryption reminders along the window's foot open (DESIGN.md 3.20.2's explained banner; owner decision:
/// banners, no first-run pages, nothing blocks the app).
enum EncryptionReminder {
    /// Verify…: the This Mac row's own control.
    case verifyThisMac
    /// Set Up Recovery…: the Recovery row's sheet.
    case setUpRecovery
    /// Show Recovery Key…: the key this Mac keeps until the person confirms they saved it, in the pane's status strip.
    case showRecoveryKey
    /// Restore from Recovery Key…: the Enter Recovery Key sheet, which brings the key backup's key to this Mac.
    case restoreFromRecoveryKey
    /// Continue…: This Mac row's Continue…, which answers the password or single sign-on the identity's setup waits for.
    case continueIdentitySetup
    /// Import Keys…: the Import Keys sheet, for a key file exported on another device of the account.
    case importKeys
}

extension MainWindowController {
    /// Opens Settings › Privacy & Security at This Mac for the shown account, then what `reminder` names there: Verify…
    /// runs the This Mac row's control (verification with another device of the account, or the recovery key's sheet
    /// when no device can verify it), Set Up Recovery… opens the Recovery row's sheet. With nothing to run, the pane
    /// stays open at This Mac, whose row says what remains (Reset Identity…).
    func openEncryptionReminder(_ reminder: EncryptionReminder) {
        switch reminder {
        case .setUpRecovery: return presentEncryptionSheet(.setUpRecovery)
        case .restoreFromRecoveryKey: return presentEncryptionSheet(.enterRecovery)
        case .importKeys: return presentEncryptionSheet(.importKeys)
        case .verifyThisMac:
            if presentVerifyThisMac() {
                return
            }
        case .showRecoveryKey, .continueIdentitySetup: break
        }
        guard let key = session?.surface.key else {
            return
        }
        openSettings(.privacyAndSecurity, account: key, focus: .thisMac)
        guard let panes = settings?.panes, case .ready(let models) = panes.paneState(of: key) else {
            return
        }
        let privacy = models.privacy
        switch reminder {
        case .showRecoveryKey:
            privacy.securityActions?.begin(.showKeptRecoveryKey)
        case .setUpRecovery, .restoreFromRecoveryKey, .importKeys:
            break
        case .verifyThisMac, .continueIdentitySetup:
            switch EncryptionRows.thisMac(privacy.encryptionRead.overview).button {
            case .action(_, let action)?: privacy.securityActions?.begin(action)
            case .sheet(_, let sheet)?: privacy.showSheet(.encryption(sheet))
            case nil: break
            }
        }
    }
}

extension MainWindowController {
    /// Opens Verify This Mac (3.14.11) as a sheet of the main window when This Mac's row offers it, as Settings' Verify This
    /// Mac… opens it, so the banner's Verify… asks how where it was pressed rather than sending the person to Settings
    /// (A150, the lead's decision of 2026-11-18). Use Another Device starts the request, whose comparison sheet then comes
    /// up over the window; Use Recovery Key opens Enter Recovery Key over the window; Reset Identity… goes to Privacy &
    /// Security, where its confirmation shows. Whether the sheet opened: with no choice to offer, or another form up, the
    /// reminder goes to Settings as before.
    private func presentVerifyThisMac() -> Bool {
        guard let session, form == nil, let choices = Self.verifyThisMacChoices(EncryptionRead(session.settings.security.content).overview) else {
            return false
        }
        let actions = session.settings.securityActions
        let key = session.surface.key
        let controller = FormHosting.verifyThisMac(choices, close: { [weak self] in self?.closeForm() }) { [weak self] choice in
            self?.closeForm()
            switch choice {
            case .anotherDevice:
                actions.begin(.startVerification(.ownDevices))
            case .recoveryKey:
                self?.presentEncryptionSheet(.enterRecovery)
            case .resetIdentity:
                self?.openSettings(.privacyAndSecurity, account: key, focus: .thisMac)
                actions.begin(.resetIdentity)
            }
        }
        present(.encryption(.verifyThisMac(choices)), titled: VerifyThisMacCopy.title, in: session.ui, controller: controller)
        return true
    }

    /// The ways on Verify… asks about over the window for `overview`: This Mac's own row's, when it offers Verify This Mac
    /// (another device can verify this one); nil while the overview is not read or the row offers something else, and the
    /// reminder then goes to Settings.
    package static func verifyThisMacChoices(_ overview: SecurityOverview?) -> VerifyThisMacChoices? {
        guard case .sheet(_, .verifyThisMac(let choices))? = EncryptionRows.thisMac(overview).button else {
            return nil
        }
        return choices
    }

    /// Opens `sheet` (Enter Recovery Key…, Import Keys…, Set Up Recovery…) as a sheet of the main window, over the account
    /// shown, as the pane's own button opens it in Settings (the lead's decision of 2026-11-18: a control of one name does
    /// one thing wherever it stands, so the press is never sent to the settings pane to be made again). Once the sheet
    /// started its action, its progress and result (a new recovery key among them) follow in a sheet of the same window,
    /// the strip Privacy & Security shows (C-429: the key used to appear mid-page in a separate Settings window). While
    /// another form is up on the window, which a new sheet would replace and lose, the window says so instead and opens
    /// nothing.
    func presentEncryptionSheet(_ sheet: EncryptionSheet) {
        guard let session else {
            return
        }
        if form != nil {
            session.ui.inform(L10n.encryptionSheetWaitsForForm(), on: window)
            return
        }
        let actions = session.settings.securityActions
        let before = actions.state
        let title = Self.title(of: sheet)
        let controller = FormHosting.encryptionSheet(sheet, actions: actions, chooser: parts.chooser) { [weak self] in
            self?.closeForm()
            // The sheet started its action and closed: its progress, its result and a new recovery key follow over this
            // window, so nothing ends unseen or elsewhere. Cancel opens nothing.
            if actions.state != before {
                self?.presentEncryptionProgress(actions: actions, title: title)
            }
        }
        present(.encryption(sheet), titled: title, in: session.ui, controller: controller)
    }

    /// The progress and result of the action `actions` runs, in a sheet of this window titled as the sheet it began in.
    private func presentEncryptionProgress(actions: SecurityActionModel, title: String) {
        guard let session else {
            return
        }
        let controller = FormHosting.encryptionProgress(actions: actions, title: title) { [weak self] in
            self?.closeForm()
        }
        // The foot's reminder that a key is not saved waits while this sheet shows the key and I Saved It (N28M-23).
        let health = session.health
        present(.encryptionProgress, titled: title, in: session.ui, controller: controller) { [weak health] in
            health?.encryptionSheetShows = false
        }
        if case .encryptionProgress? = form?.kind {
            health.encryptionSheetShows = true
        }
    }

    /// Carries out an unreadable message's fix: Verify This Mac… as the foot's Verify…, the others' sheets over the window.
    func openUnreadableFix(_ action: TimelineRowAction) {
        switch action {
        case .restoreFromRecoveryKey: openEncryptionReminder(.restoreFromRecoveryKey)
        case .importKeys: openEncryptionReminder(.importKeys)
        case .setUpRecovery: openEncryptionReminder(.setUpRecovery)
        case .verifyThisMac: openEncryptionReminder(.verifyThisMac)
        default: break
        }
    }

    /// The sheet's name, which VoiceOver reads.
    private static func title(of sheet: EncryptionSheet) -> String {
        switch sheet {
        case .importKeys: L10n.timelineImportKeys()
        case .setUpRecovery: L10n.timelineSetUpRecovery()
        default: L10n.timelineRestoreFromRecoveryKey()
        }
    }
}
