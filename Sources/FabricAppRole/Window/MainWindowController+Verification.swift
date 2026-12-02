package import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout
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

    /// Verify on a person, from the member menu, the person page and Conversation › Verify, which all come here. With a
    /// direct chat the account is joined to, the request goes there at once. With none, the request would create a chat
    /// and invite `user`, which they see, so the person is asked first ("Verifying Bob starts a direct chat with them
    /// and sends a verification request.", Start Chat and Verify or Cancel). A store that cannot be read creates
    /// nothing and says so; a request that fails says why. The flow's sheet opens once the store holds the request.
    func verify(_ user: UserId, name: String, in session: AccountSession) {
        let readers = session.surface.readers
        let me = session.surface.account.userId
        let ui = session.ui
        tasks.spawn { [weak self, weak session] in
            let chat: DirectRoomLookup
            do {
                chat = try await readers.read { snapshot throws(StoreFailure) in
                    try DirectRooms.existing(with: user, account: me, presence: .joined, in: snapshot)
                }.value
            } catch {
                Log.ui.error("Verify could not read whether a direct chat exists: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                return
            }
            switch chat {
            case .existing(let room):
                // The request goes into this chat or nowhere: a chat that went before the request is recorded never
                // leads to a new one the person did not agree to.
                if let session {
                    self?.requestVerification(.userInChat(user, room), of: user, name: name, in: session)
                }
            case .none:
                let question = Confirmation(
                    message: L10n.verifyStartsChatQuestion(person: UserText(name)), detail: L10n.verifyStartsChatDetail(),
                    confirmTitle: L10n.verifyStartsChatConfirm())
                ui.confirm(question, on: self?.window) { [weak self, weak session] answer in
                    guard case .confirmed = answer, let session else {
                        return
                    }
                    self?.requestVerification(.user(user), of: user, name: name, in: session)
                }
            }
        }
    }

    /// Asks `user` to verify through `target` and says why when the request could not be made. A request for the chat
    /// the person saw that finds it gone says the chat changed, so Verify is chosen again and asks if it must.
    private func requestVerification(_ target: VerificationTarget, of user: UserId, name: String, in session: AccountSession) {
        let verifications = session.verifications
        let ui = session.ui
        tasks.spawn { [weak self] in
            switch await verifications.request(target) {
            case .started:
                break
            case .stoppedWaiting:
                Log.ui.notice("a verification request was recorded, but its flow was not waited for")
            case .failed(.storage):
                Log.ui.error("a verification request could not be recorded")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            case .failed(.internalFault):
                Log.ui.error("a verification request failed inside Fabric")
                ui.inform(L10n.verifyRequestFailed(person: UserText(name)), on: self?.window)
            case .refused(.inRoomUnavailable) where target != .user(user):
                Log.ui.notice("a verification request found the direct chat it was asked for gone; nothing was created")
                ui.inform(L10n.verifyChatChanged(person: UserText(name)), on: self?.window)
            case .refused(let failure):
                Log.ui.notice("a verification request was refused: \(cases: failure)")
                ui.inform(VerificationCopy.refusal(failure), on: self?.window)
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
        if let flow = session.verifications.flows[model.flowID], case .inRoom(let room) = flow.transport,
            case .person(let user) = model.state.subject?.peer {
            model.restart = { [weak self, weak session, weak model] in
                guard let self, let session, let model, self.verificationSheet.model === model else { return }
                let name = model.state.subject?.displayName ?? user.rawValue
                close()
                self.requestVerification(.userInChat(user, room), of: user, name: name, in: session)
            }
        }
        if let peer = model.state.subject?.peer, case .ownDevice = peer,
            case .loaded(let overview) = session.settings.security.content, case .thisDeviceUnverified = overview.identity {
            model.updateSubject(VerificationSubject(peer: peer, verifyingThisMac: true))
        }
        let controller = FormHosting.verification(model, cameras: parts.capture.qrCameras, textSize: textLayout.style.textSize.points, avatars: session.avatars, resolve: { [weak session] peer in
            guard let session else { return VerificationSubject(peer: peer) }
            switch peer {
            case .person(let user):
                let profile = await session.personProfile(of: user)
                switch profile.lookup {
                case .found(let name):
                    return VerificationSubject(user: user, name: name, photo: profile.photo)
                case .notFound, .failed, .cancelled:
                    return VerificationSubject(peer: peer, photo: profile.photo)
                }
            case .ownDevice(let id):
                let name: String? = if let id { await session.settings.verificationDeviceName(id) } else { nil }
                if case .loaded(let overview) = session.settings.security.content, case .thisDeviceUnverified = overview.identity {
                    return VerificationSubject(peer: peer, name: name, verifyingThisMac: true)
                }
                return VerificationSubject(peer: peer, name: name)
            }
        }, close: close)
        closeVerificationWindow()
        let sheet = Self.formSheet(for: controller, titled: model.title)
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
