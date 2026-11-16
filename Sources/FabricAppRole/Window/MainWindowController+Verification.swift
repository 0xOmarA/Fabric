package import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
package import FabricUI
internal import os

/// The verification sheets of the shown account (ES 1.8.11, EI 1.24): FabricUI's verification form over each open flow
/// as a sheet in front of the window, whichever side started the flow, and a profile's Verify.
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

    /// Shows the sheet of a flow the person asked for in `session`'s account (Settings' Verify This Mac… for an account
    /// the window does not show, a profile's Verify) in front: the window shows that account first, as following a link
    /// to it does, since a flow's sheet goes on the window of its account. Set for every session the window attaches,
    /// shown or not; a flow that only arrives (another device's request) still waits for its account to be shown.
    func presentAskedVerifications(of session: AccountSession) {
        session.verifications.presentAsked = { [weak self, weak session] model in
            guard let self, let session, session.ui.isLive else {
                return
            }
            if self.session !== session, !self.show(session: session) {
                return
            }
            self.showVerification(model, of: session)
        }
    }

    /// A profile's Verify: asks the user to verify; the flow's sheet opens once the store holds the request.
    func verify(_ user: UserId, in session: AccountSession) {
        let verifications = session.verifications
        tasks.spawn {
            switch await verifications.request(.user(user)) {
            case .started: break
            case .failed(let failure): Log.ui.error("a verification request could not be recorded: \(cases: failure)")
            case .stoppedWaiting: Log.ui.notice("a verification request was recorded, but its flow was not waited for")
            case .refused(let failure): Log.ui.notice("a verification request was refused: \(cases: failure)")
            }
        }
    }

    /// Shows the sheet of `model`, replacing a sheet of another flow. It is a sheet on the main window's topmost sheet,
    /// as every form is (DESIGN.md 3.30.1), never a window of its own: on first run's pages while they show, so the
    /// flow Verify This Mac started appears on the page that waits for it, in front of it, and the user can never be
    /// left looking at the page's waiting line while the flow moves on in a window behind the main window (the owner's
    /// report: the chooser opened behind the waiting box). The scope brings the main window forward as the sheet begins.
    /// A flow its relay hands over after the account left shows nothing.
    private func showVerification(_ model: VerificationSheetModel, of session: AccountSession) {
        if case .shown(let shown, _, _) = verificationSheet, shown === model {
            return
        }
        let close: @MainActor () -> Void = { [weak self, weak session, weak model] in
            guard let model else {
                return
            }
            if case .shown(let shown, _, _) = self?.verificationSheet, shown === model {
                self?.closeVerificationWindow()
            }
            session?.verifications.closed(model)
        }
        let controller = FormHosting.verification(model, cameras: parts.capture.qrCameras) { close() }
        closeVerificationWindow()
        let sheet = Self.formSheet(for: controller, titled: VerificationCopy.title)
        let parent = topmostVerificationParent()
        let presentation = session.ui.attach(sheet, to: parent, as: .verification) { [weak self, weak sheet] in
            if case .shown(_, let shown, _) = self?.verificationSheet, shown === sheet {
                self?.verificationSheet = .none
                self?.verificationParent = nil
            }
        }
        guard let presentation else {
            return
        }
        verificationSheet = .shown(model, sheet, presentation)
        verificationParent = parent
        verificationClose = close
        statistics.verificationSheets += 1
    }

    /// The sheet a verification sheet goes on: the main window's topmost sheet (first run's pages while they show), or
    /// the main window itself while it has none, read through the window's sheet holder so a gating test's stand-in
    /// queue answers as AppKit does.
    private func topmostVerificationParent() -> NSWindow? {
        Self.topmostSheet(of: window, in: parts.sheets)
    }

    /// `window`'s topmost sheet, read through `sheets`' holders (AppKit's own in the app, a test's queue in a test), or
    /// `window` itself while it has none.
    package static func topmostSheet(of window: NSWindow?, in sheets: any WindowSheets) -> NSWindow? {
        var holder = window
        while let current = holder, let sheet = current.attachedSheet ?? sheets.holder(of: current).attachedSheet {
            holder = sheet
        }
        return holder
    }

    /// Closes the verification sheet, if one shows.
    private func closeVerificationWindow() {
        if case .shown(_, let sheet, let presentation) = verificationSheet {
            verificationSheet = .none
            presentation.end()
            if let parent = verificationParent {
                AccountUIScope.end(sheet, on: parts.sheets.holder(of: parent))
            }
            verificationParent = nil
            verificationClose = nil
            sheet.close()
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
