package import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
package import FabricUI
internal import os

/// The verification sheets of the shown account (ES 1.8.11, EI 1.24): FabricUI's verification form over each open flow
/// in a window of its own, whichever side started the flow, and a profile's Verify.
extension MainWindowController {
    /// Hands the shown account's flows to the window: its open flow's sheet, if one waits, and every later one.
    func presentVerifications(of session: AccountSession) {
        session.verifications.present = { [weak self, weak session] model in
            guard let self, let session, self.session === session else {
                return
            }
            self.showVerification(model, of: session)
        }
        session.verifications.dismiss = { [weak self] model in
            guard let self, case .shown(let shown, _, _) = self.verificationSheet, shown === model else {
                return
            }
            self.closeVerificationWindow()
        }
        if let waiting = session.verifications.shown {
            showVerification(waiting, of: session)
        }
    }

    /// A profile's Verify: asks the user to verify; the flow's sheet opens once the store holds the request.
    func verify(_ user: UserId, in session: AccountSession) {
        let verifications = session.verifications
        tasks.spawn {
            switch await verifications.request(.user(user)) {
            case .started: break
            case .failed(let failure): Log.ui.error("a verification request could not be recorded: \(String(describing: failure), privacy: .public)")
            case .stoppedWaiting: Log.ui.notice("a verification request was recorded, but its flow was not waited for")
            case .refused(let failure): Log.ui.notice("a verification request was refused: \(String(describing: failure), privacy: .public)")
            }
        }
    }

    /// Shows the sheet of `model`, replacing a sheet of another flow; one of the account's windows, which closes when
    /// it leaves. A flow its relay hands over after the account left shows nothing.
    private func showVerification(_ model: VerificationSheetModel, of session: AccountSession) {
        if case .shown(let shown, _, _) = verificationSheet, shown === model {
            return
        }
        let controller = FormHosting.verification(model, cameras: parts.capture.qrCameras) { [weak self, weak session, weak model] in
            guard let model else {
                return
            }
            session?.verifications.closed(model)
            if case .shown(let shown, _, _) = self?.verificationSheet, shown === model {
                self?.closeVerificationWindow()
            }
        }
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.title = VerificationCopy.title
        window.isReleasedWhenClosed = false
        let presentation = session.ui.open(window, as: .verification) { [weak self, weak window] in
            if case .shown(_, let shown, _) = self?.verificationSheet, shown === window {
                self?.verificationSheet = .none
            }
        }
        guard let presentation else {
            return
        }
        closeVerificationWindow()
        verificationSheet = .shown(model, window, presentation)
        statistics.verificationSheets += 1
    }

    /// Closes the verification window, if one is open.
    private func closeVerificationWindow() {
        if case .shown(_, let window, let presentation) = verificationSheet {
            verificationSheet = .none
            presentation.end()
            window.close()
        }
    }
}

/// The verification sheet the window shows.
package enum VerificationSheetPresence {
    /// None.
    case none
    /// The sheet of this model, in this window, registered with the scope of its flow's account.
    case shown(VerificationSheetModel, NSWindow, AccountPresentation)

    /// The model shown, if any.
    package var model: VerificationSheetModel? {
        guard case .shown(let model, _, _) = self else {
            return nil
        }
        return model
    }
}
