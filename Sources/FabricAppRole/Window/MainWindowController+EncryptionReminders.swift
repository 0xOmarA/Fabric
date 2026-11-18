internal import FabricCore
internal import FabricPresentation
internal import FabricUI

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
}

extension MainWindowController {
    /// Opens Settings › Privacy & Security at This Mac for the shown account, then what `reminder` names there: Verify…
    /// runs the This Mac row's control (verification with another device of the account, or the recovery key's sheet
    /// when no device can verify it), Set Up Recovery… opens the Recovery row's sheet. With nothing to run, the pane
    /// stays open at This Mac, whose row says what remains (Reset Identity…).
    func openEncryptionReminder(_ reminder: EncryptionReminder) {
        guard let key = session?.surface.key else {
            return
        }
        openSettings(.privacyAndSecurity, account: key, focus: .thisMac)
        guard let panes = settings?.panes, case .ready(let models) = panes.paneState(of: key) else {
            return
        }
        let privacy = models.privacy
        switch reminder {
        case .setUpRecovery:
            privacy.showSheet(.encryption(.setUpRecovery))
        case .showRecoveryKey:
            privacy.securityActions?.begin(.showKeptRecoveryKey)
        case .restoreFromRecoveryKey:
            privacy.showSheet(.encryption(.enterRecovery))
        case .verifyThisMac, .continueIdentitySetup:
            switch EncryptionRows.thisMac(privacy.encryptionRead.overview).button {
            case .action(_, let action)?: privacy.securityActions?.begin(action)
            case .sheet(_, let sheet)?: privacy.showSheet(.encryption(sheet))
            case nil: break
            }
        }
    }
}
