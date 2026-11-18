package import AppKit
package import FabricCore
internal import FabricAPI
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricWork
internal import os

/// The timeline row actions that need the store or a question (Delete, View Source) and the destinations that need the
/// server or a surface of their own (ES 1.8.2, 1.8.5): every room or event link, through the one membership-aware path
/// (an alias resolved by the server first, a room the account has not joined asked about before joining), the direct
/// chat a `matrix:` URI asks for, and a user's profile.
extension MainWindowController {
    /// A row's Delete: asks first with Slack's "Delete message" modal showing the message (DESIGN C68); once confirmed,
    /// the event is redacted through the account's inbox, with no reason (the question has no reason field; W14.6's
    /// Remove… asks for one).
    func deleteEvent(_ event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        let preview = deletePreview(of: event)
        ask(about: timeline.room, of: timeline.account) { session.ui.confirmDelete(preview, on: window, answer: $0) } answer: { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            let ui = session.ui
            self?.tasks.spawn { [weak self] in
                await PressRecording.record(.deleteMessage, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                    try await actions.redact(event, in: timeline.room, reason: .none)
                }
            }
        }
    }

    /// End Poll… on the poll `event` of `timeline`: after the alert "End this poll?" is confirmed, the end is queued on
    /// the room's lane; the results are then final for everyone once it is placed (DESIGN C44, C68).
    func endPoll(_ event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        let question = Confirmation(message: L10n.pollEndConfirmTitle(), detail: L10n.pollEndConfirmMessage(), confirmTitle: L10n.pollEndConfirmButton())
        session.ui.confirm(question, on: window) { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            session.ui.spawn { ui in
                do {
                    try await actions.endPoll(event, of: timeline.room, fallback: L10n.pollEndFallback())
                } catch {
                    Log.ui.error("a poll's end could not be recorded: \(cases: error)")
                    ui.inform(L10n.pollNotRecorded(), on: self?.window)
                }
            }
        }
    }

    /// What the delete modal shows of `event`: its row's sender, time and words, read from the card that shows it.
    func deletePreview(of event: EventId) -> MessagePreview {
        [messageTimeline, timeline, threadCard.timeline].lazy.compactMap { $0.messagePreview(of: event) }.first
            ?? MessagePreview(sender: "", senderID: "", time: "", text: "")
    }

    /// Send… on a message held while turning encryption on failed and the person kept the conversation unencrypted
    /// (DC 9.4): nothing goes in clear without the person choosing it, so the window says first that the conversation is
    /// not encrypted; Send sends it as Try Again does, Cancel keeps it not sent.
    func sendUnencrypted(_ transaction: TransactionId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let question = Confirmation(message: L10n.sendUnencryptedQuestion(), detail: L10n.sendUnencryptedDetail(), confirmTitle: L10n.sendUnencryptedConfirm())
        session.ui.confirm(question, on: window) { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            self?.retryOutgoing(transaction, in: timeline, unencrypted: true)
        }
    }

    /// Try Again on an unsent message: its send runs again with the same transaction ID, and the row returns to
    /// "Sending…" (DESIGN 3.12.3); `unencrypted` when the person answered Send…'s "Send without encryption?".
    func retryOutgoing(_ transaction: TransactionId, in timeline: TimelineKey, unencrypted: Bool = false) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        let ui = session.ui
        tasks.spawn { [weak self] in
            await PressRecording.record(.tryAgain, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                try await actions.retryOutgoing(transaction, in: timeline.room, unencrypted: unencrypted)
            }
        }
    }

    /// Try Again or Delete on a room act held for want of a connection (DESIGN 3.12.3), through the account's owner.
    func heldAct(_ intent: IntentID, in timeline: TimelineKey, _ choice: HeldActChoice) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        tasks.spawn {
            await actions.answerHeldAct(intent, choice)
        }
    }

    /// Tells every timeline showing `timeline` that the Delete of `transaction` was refused.
    func noteRefusedDelete(_ transaction: TransactionId, in timeline: TimelineKey) {
        for controller in [messageTimeline, self.timeline, threadCard.timeline] where controller.model?.key == timeline {
            controller.model?.noteRefusedDelete(transaction)
        }
    }

    /// Delete Message on an unsent message: it and its echo go (DESIGN 3.12.3).
    func discardOutgoing(_ transaction: TransactionId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        let ui = session.ui
        tasks.spawn { [weak self] in
            let end = await PressRecording.record(.deleteUnsent, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                try await actions.discardOutgoing(transaction, in: timeline.room)
            }
            // A Delete the queue refuses (the message may already have been sent) says so on its row, which then offers no
            // Delete (DESIGN 3.12.3).
            if case .refused? = end {
                self?.noteRefusedDelete(transaction, in: timeline)
            }
        }
    }

    /// Review Devices… on a message the trust policy holds back (DESIGN 3.12.2, C69): the profile of the first person
    /// whose changed identity holds it, in the order its failure line names them, opens in the inspector with its Verify
    /// (EI 1.24); verifying them releases the message, and the row then names whoever still holds it. A store that
    /// cannot be read now is said; with no one holding it any more, nothing opens.
    func reviewHeldDevices(of transaction: TransactionId, in timeline: TimelineKey) {
        reviewChangedIdentities(in: timeline)
    }

    /// Review Devices… on the composer's trust row or on a held message (DESIGN 3.11.8, 3.12.2, 3.14.6): the profile of
    /// the first person of the conversation whose identity changed opens, where the user can verify them.
    func reviewChangedIdentities(in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let held = HeldSendNames(room: timeline.room, account: session.surface.account.userId, reader: session.surface.readers)
        session.ui.spawn { [weak self] ui in
            let people: [UserId]
            do throws(StoreFailure) {
                people = try await held.people()
            } catch {
                Log.ui.error("the people a held message waits for could not be read: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                return
            }
            guard ui.isLive else {
                return
            }
            guard let first = people.first else {
                Log.ui.notice("Review Devices found no one holding the message back")
                return
            }
            self?.statistics.heldDeviceReviews += 1
            self?.showProfile(first, of: timeline.account)
        }
    }

    /// Send Anyway on a message the trust policy holds back (DESIGN 3.12.2, EI 1.18): the changed identities of `people`,
    /// exactly the people its row names, are accepted, which sends it and the messages queued behind it in order once no
    /// one else holds it; anyone whose identity changed after the row was drawn is not accepted, so the message stays
    /// held and its row names them. When one of them had been verified, the user is warned first that accepting removes
    /// that verification (`end_to_end_encryption.md`: a client "may display a more aggressive warning" for a verified
    /// user's changed keys), and cancelling accepts no one. With no one named, the message runs again and decides afresh
    /// (`RoomActions.sendAnyway`). A change that cannot be recorded is said, and the message stays held with its fixes.
    func sendHeldAnyway(_ transaction: TransactionId, accepting people: [HeldPerson], in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let verified = people.filter(\.verified).map(\.name)
        guard !verified.isEmpty else {
            acceptHeld(transaction, accepting: people, in: timeline, of: session)
            return
        }
        let question = Confirmation(
            message: Self.verifiedChangeQuestion(verified), detail: L10n.timelineSendAnywayVerifiedDetail(), confirmTitle: L10n.timelineFixSendAnyway())
        ask(about: timeline.room, of: timeline.account) { session.ui.confirm(question, on: window, answer: $0) } answer: { [weak self, weak session] answer in
            guard let self, let session else {
                return
            }
            switch answer {
            case .confirmed:
                self.acceptHeld(transaction, accepting: people, in: timeline, of: session)
            case .cancelled:
                self.statistics.heldSendsKept += 1
            }
        }
    }

    /// The question Send Anyway asks before accepting the changed identities of `verified`, people the user had verified.
    package static func verifiedChangeQuestion(_ verified: [UserText]) -> String {
        switch verified.count {
        case 1: L10n.timelineSendAnywayVerifiedOne(person: verified[0])
        case 2: L10n.timelineSendAnywayVerifiedTwo(first: verified[0], second: verified[1])
        default: L10n.timelineSendAnywayVerifiedMany(count: verified.count)
        }
    }

    /// Records the acceptance of `people`'s changed identities for the held message `transaction` of `session`'s account.
    private func acceptHeld(_ transaction: TransactionId, accepting people: [HeldPerson], in timeline: TimelineKey, of session: AccountSession) {
        let actions = session.actions
        let users = people.map(\.user)
        session.ui.spawn { [weak self] ui in
            do throws(CommandSubmitFailure) {
                try await actions.sendAnyway(transaction, in: timeline.room, accepting: users)
                self?.statistics.heldSendsReleased += 1
            } catch {
                Log.ui.error("Send Anyway could not be recorded: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }

    /// A row's View Source: the event's stored JSON in a window of its own, one of the account's windows. A read that
    /// ends after the account left opens nothing (`AccountUIScope`).
    func showSource(of event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        let read = sourceRead
        session.ui.spawn { [weak self] ui in
            let text: String
            switch await read(actions, event) {
            case .source(let json): text = json
            case .notStored, .unreadable: text = AppCopy.sourceUnavailable
            }
            self?.presentSource(SourceWindowController(event: event.rawValue, text: text, account: timeline.account), in: ui)
        }
    }

    /// Opens the room or event `link` names in `account` through the one membership-aware path (ES 1.8.2, RoomLinks):
    /// a joined room at once (around the event of a permalink), an invited room as its invite, never joining silently, a
    /// room whose request to join someone refused with the bar that says so and offers Ask Again,
    /// any other room as its preview (3.15.4), whose Join joins it through the link's `via`, or, for a link to one of its
    /// events or an account that may not preview, only after the user agreed to join; an alias the server cannot
    /// resolve is said so.
    func openLink(_ link: RoomLink, of account: AccountKey) {
        let ticket = startNavigation()
        tasks.spawn { [weak self] in
            guard let self, let session = await self.session(of: account) else {
                Log.ui.notice("a room link named an account whose store cannot be read")
                return
            }
            let state = await session.surface.links.state(of: link)
            guard self.isLatestNavigation(ticket) else {
                return
            }
            switch state {
            case .joined(let room):
                if let event = link.event {
                    await self.showStoredEvent(event, in: room, of: account, navigation: ticket)
                } else {
                    self.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: ticket)
                }
            case .invited(let room):
                self.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: ticket)
                if link.intent == .join, link.event == nil {
                    // DESIGN 3.15.5: an invite opened by an `action=join` link asks 'Join "…"?' over it.
                    self.askToJoin(room, named: link.room, of: session, via: link.via, event: nil, listedName: Self.listedName(of: room, in: session))
                }
            case .requestRefused(let room):
                self.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: ticket)
            case .notJoined(let room, let via) where link.event == nil && self.mayPreview(in: session):
                self.presentRoomPreview(.room(room), via: via, in: session, intent: link.intent)
            case .notJoined(let room, let via):
                self.askToJoin(room, named: link.room, of: session, via: via, event: link.event)
            case .unresolved:
                self.statistics.unresolvedLinks += 1
                session.ui.inform(AppCopy.aliasUnknown, on: self.window)
            }
        }
    }

    /// The name the account's room list shows for `room` (an invite's name), when it has one of its own.
    private static func listedName(of room: RoomId, in session: AccountSession) -> UserText? {
        guard let item = session.listModel.content.items.first(where: { $0.id == room }), case .plain(let name) = item.title else {
            return nil
        }
        return name
    }

    /// Opens the direct chat with `user` a `matrix:` URI asked for with `action=chat` (spec appendices, "Matrix URI
    /// scheme"): the existing one with them at once; with none, New Message with them in "To:", whose first message
    /// creates the chat (the confirmation the spec asks for: nothing is sent before it).
    func openChat(with user: UserId, of account: AccountKey) {
        let ticket = startNavigation()
        tasks.spawn { [weak self] in
            guard let self, let session = await self.session(of: account) else {
                Log.ui.notice("a chat link named an account whose store cannot be read")
                return
            }
            let chat = await session.surface.links.directChat(with: user)
            guard self.isLatestNavigation(ticket) else {
                return
            }
            switch chat {
            case .existing(let room):
                self.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: ticket)
            case .unreadable:
                session.ui.inform(RoomAdminCopy.failure(.storage), on: self.window)
            case .none:
                guard self.offered(.startDirectChat, in: session) else {
                    return
                }
                // The draft is the step before anything is sent (DESIGN 3.17.6): New Message with them in "To:", the
                // chat created by the first message and never before.
                self.showNewMessage(to: [user], in: session)
            }
        }
    }

    /// Shows `user`'s profile (3.13.3), switching the window to `account` first when needed: a click on the person (a
    /// user pill, a sender), the event being handled, opens the profile card where it was; a link or a command opens
    /// the person page in the profile panel.
    func showProfile(_ user: UserId, of account: AccountKey) {
        showProfile(user, of: account, click: personClick?() ?? clickPoint(of: NSApp.currentEvent))
    }

    /// Shows `user`'s profile from a row of `room` (a user pill, a sender), as `showProfile(_:of:)` does: the card names
    /// them by `room`'s member event, where they were clicked.
    func showProfile(_ user: UserId, of account: AccountKey, in room: RoomId) {
        showProfile(user, of: account, click: personClick?() ?? clickPoint(of: NSApp.currentEvent), in: room)
    }

    /// Shows `user`'s profile: the profile card at `click`, a point of the window's content, when a click asked, naming
    /// them by the member event of `room`, the conversation they were clicked in (the shown one when none is given); the
    /// person page in the profile panel when none did.
    package func showProfile(_ user: UserId, of account: AccountKey, click: CGPoint?, in room: RoomId? = nil) {
        tasks.spawn { [weak self] in
            guard let self, let session = await self.session(of: account), session.ui.isLive else {
                Log.ui.notice("a user link named an account whose store cannot be read")
                return
            }
            if self.session !== session, !self.show(session: session) {
                return
            }
            self.parts.recording.record(.navigated(.profile(account, user)))
            if let click {
                self.showProfileCard(of: user, in: session, at: click, clickedIn: room)
            } else {
                self.openPersonPanel(of: user, in: session, namedIn: room)
            }
        }
    }

    /// Where `event` landed in the window's content, when it is a click in this window.
    private func clickPoint(of event: NSEvent?) -> CGPoint? {
        guard let event, event.type == .leftMouseUp || event.type == .leftMouseDown, let window, event.window === window,
            let content = window.contentView
        else {
            return nil
        }
        return content.convert(event.locationInWindow, from: nil)
    }

    /// Asks whether to join `room` of `session`'s account, which it is not in; once agreed, joins it through `via` and
    /// shows it (around `event` when the link named one); a refused join is said, worded for the account's access, and
    /// a join the store could not record is said as the `/join` command says it. Each answer is counted
    /// (`MainWindowStatistics.linkJoinAnswers`) once the join it started ended.
    private func askToJoin(
        _ room: RoomId, named target: FabricAPI.RoomOrAlias, of session: AccountSession, via: [ServerName], event: EventId?, listedName: UserText? = nil
    ) {
        let links = session.surface.links
        let access = session.capabilities.current.tokenAccess
        let account = session.surface.key
        let record: NavigationRecord = event.map { NavigationRecord.event(account, room, $0) } ?? .room(account, room)
        // The question names the room as the link did (its alias, which names its server, else its ID) and never by the
        // text the link showed, which the sender chose (the hostile-input audit's A7).
        let address: String =
            switch target {
            case .alias(let alias): alias.rawValue
            case .room(let id): id.rawValue
            }
        let question = Confirmation(
            message: L10n.joinLinkTitle(room: listedName ?? UserText(address)), detail: joinDetail(lines: [AppCopy.joinDetail], of: session), confirmTitle: AppCopy.joinConfirm)
        let ui = session.ui
        ui.confirm(question, on: window) { [weak self, weak ui] answer in
            guard case .confirmed = answer else {
                self?.statistics.linkJoinAnswers.append(.declined)
                return
            }
            ui?.spawn { [weak self] ui in
                let end = await links.join(room, via: via, access: access)
                switch end {
                case .joined:
                    if let event {
                        await self?.showStoredEvent(event, in: room, of: account)
                    } else {
                        self?.show(room, of: account, anchor: .liveEnd, thread: .main, record: record)
                    }
                case .refused(let refusal):
                    ui.inform(GuestCopy.joinRefusal(refusal), on: self?.window)
                case .notRecorded:
                    ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                case .stoppedWaiting:
                    break
                }
                self?.statistics.linkJoinAnswers.append(.agreed(end))
            }
        }
    }

    /// The session of `account`: the shown one, or the one opened for it; nil for an account whose store cannot be read,
    /// and for one not signed in on this Mac, which is refused and said so.
    func session(of account: AccountKey) async -> AccountSession? {
        if let session, session.surface.key == account {
            guard isSignedIn(account) else {
                refuseSignedOut(account)
                return nil
            }
            return session
        }
        switch await openAccount(account) {
        case .opened(let opened):
            return opened
        case .notSignedIn:
            refuseSignedOut(account)
            return nil
        case .accountsUnreadable:
            refuseUnreadableAccounts()
            return nil
        case .unreadable:
            return nil
        }
    }

    /// Puts a View Source window on screen through the account's scope and keeps it until it closes or its account
    /// leaves, whichever comes first: a closed window is let go at once, with the event's text; once the account left
    /// nothing opens.
    private func presentSource(_ controller: SourceWindowController, in ui: AccountUIScope) {
        let shown = ui.open(controller, as: .sourceWindow) { [weak self, weak controller] in
            self?.sources.removeAll { $0 === controller }
        }
        guard let shown else {
            return
        }
        controller.closed = { [weak self, weak controller, weak shown] in
            shown?.end()
            self?.sources.removeAll { $0 === controller }
        }
        sources.append(controller)
        statistics.sourcesShown += 1
    }
}
