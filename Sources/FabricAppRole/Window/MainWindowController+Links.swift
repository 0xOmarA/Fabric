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
    /// Remove… asks for one). When the server refuses the redaction, the window says so once ("This message couldn't be
    /// unsent." or "…removed.", with the refusal's reason and OK) and dismisses the refusal (DESIGN 3.8.5).
    func deleteEvent(_ event: EventId, in timeline: TimelineKey, recorded: @escaping () -> Void = {}) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        let preview = deletePreview(of: event)
        ask(about: timeline.room, of: timeline.account) { reply in
            let prompt = session.ui.confirmDelete(preview, on: window, answer: reply)
            if prompt != nil {
                DeleteMessageModal.showing(in: window)?.card.showSender(in: timeline.room, from: session.avatars)
            }
            return prompt
        } answer: { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            let ui = session.ui
            self?.tasks.spawn { [weak self] in
                let removal = await PressRecording.record(.deleteMessage, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                    try await actions.redact(event, in: timeline.room, reason: .none)
                }
                guard let removal else {
                    return
                }
                recorded()
                await MainWindowController.sayRefusal(of: removal, removed: .message, actions: actions) { ui.inform($0, detail: $1, on: self?.window) }
            }
        }
    }

    /// Waits for `removal`'s end; when the server refused it, hands the alert's title and reason to `tell` once (DESIGN
    /// 3.8.5: "This message couldn't be removed.", "…unsent." or "This reaction couldn't be removed.", with OK) and
    /// dismisses the refusal sync kept for it. The message keeps its row and a reaction its pill.
    static func sayRefusal(
        of removal: SubmittedRemoval, removed: RemovalRefusalWords.Removed, actions: RoomActions, tell: (String, String) -> Void
    ) async {
        guard let refusal = await actions.refusal(of: removal) else {
            return
        }
        let words = RemovalRefusalWords(refusal, of: removed)
        tell(words.title, words.reason)
        _ = try? await actions.discardOutgoing(refusal.transaction, in: removal.room)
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

    /// What a sheet about `event` shows of it (the delete modal, Forward…): its row's sender, time and words, read from the
    /// card that shows it.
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

    /// Opens a current holder of the selected message in the order the row named its people.
    func reviewHeldDevices(of transaction: TransactionId, holding shown: [HeldPerson], in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else { return }
        let holding = HeldSendNames(room: timeline.room, account: session.surface.account.userId, reader: session.surface.readers)
        session.ui.spawn { [weak self, weak session] ui in
            do throws(StoreFailure) {
                let first = try await holding.reviewTarget(for: transaction, shown: shown)
                guard ui.isLive, let self, let session, self.session === session,
                    [self.timeline, self.threadCard.timeline].contains(where: { $0.model?.key == timeline })
                else { return }
                guard let first else {
                    ui.inform(L10n.timelineReviewDevicesChanged(), on: window)
                    return
                }
                statistics.heldDeviceReviews += 1
                showProfile(first, of: timeline.account)
            } catch {
                guard ui.isLive else { return }
                Log.ui.error("the selected message's holders could not be read: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }

    /// Review Devices… on the composer's trust row (DESIGN 3.11.8, 3.12.2, 3.14.6): the profile of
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
        session.ui.spawn { [weak self] ui in
            do throws(CommandSubmitFailure) {
                try await actions.sendAnyway(transaction, in: timeline.room, accepting: people)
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
        let controller = SourceWindowController(event: event.rawValue, account: timeline.account)
        let actions = session.actions
        let read = sourceRead
        controller.retry = { [weak session, weak controller] in
            guard let session, let controller, !controller.ended else { return }
            controller.beginReading()
            session.ui.spawn { [weak controller] ui in
                let answer = await read(actions, event)
                guard ui.isLive else { return }
                controller?.show(answer)
            }
        }
        controller.retry?()
        presentSource(controller, in: session.ui)
    }

    /// Opens the room or event `link` names (ES 1.8.2, RoomLinks), asking no server anything before the person agreed
    /// (the owner's rule: nothing another party can see happens because someone opened something). Every signed-in
    /// account's store is read first, the account the link was pressed in (`shownAccount`) first, and decides:
    /// - an account that is in the conversation (joined, invited, or refused) opens it at once, around the linked message
    ///   (fetched from its own server when not stored): the account pressed in, for a link pressed in the window, when it
    ///   is in it; else the only account that is; else the one the person picks ("Open this link in which account?");
    /// - none is: a room by its ID whose link names a message, or one the account may not preview, asks to join it, the
    ///   join question being the consent; any other is looked up only after "This link points to a conversation on … Look
    ///   it up?" (Cancel, the default, asks nobody), in the account pressed in or, for a link from outside Fabric with
    ///   several accounts signed in, the one picked in that question; then a joined room opens, an invite shows, a room
    ///   opens as its preview (3.15.4), whose Join joins it through the link's `via`, and an alias the server does not
    ///   know is said so.
    /// One link at a time: a newer link takes the older one's question down, and the older one's reading lands nowhere.
    func openLink(_ link: RoomLink, of shownAccount: AccountKey, origin: LinkOrigin = .window, keepingRoomBrowser: Bool = false) {
        let ticket = startNavigation(keepingRoomBrowser: keepingRoomBrowser)
        dropLinkSheets()
        tasks.spawn { [weak self] in
            guard let self, let shown = await self.session(of: shownAccount) else {
                Log.ui.notice("a room link named an account whose store cannot be read")
                return
            }
            var readings = [LinkReading(account: shownAccount, session: shown, state: await shown.surface.links.localState(of: link))]
            for other in self.signedInAccounts.map(\.key) where other != shownAccount {
                guard self.isLatestNavigation(ticket) else {
                    return
                }
                guard case .opened(let session) = await self.openAccount(other) else {
                    continue
                }
                readings.append(LinkReading(account: other, session: session, state: await session.surface.links.localState(of: link)))
            }
            guard self.isLatestNavigation(ticket) else {
                return
            }
            await self.decide(link, readings: readings, origin: origin, ticket: ticket)
        }
    }

    /// Lands `link` where the accounts' stores say (`openLink`'s rules), `readings` holding the account pressed in first.
    private func decide(_ link: RoomLink, readings: [LinkReading], origin: LinkOrigin, ticket: Int) async {
        guard let pressedIn = readings.first else {
            return
        }
        let holding = readings.filter { $0.state.held != nil }
        if origin == .window, let state = pressedIn.state.held {
            await follow(link, state: state, in: pressedIn, origin: origin, ticket: ticket)
            return
        }
        if holding.count == 1, let only = holding.first, let state = only.state.held {
            if only.account != pressedIn.account {
                statistics.linksOpenedInAnotherAccount += 1
            }
            await follow(link, state: state, in: only, origin: origin, ticket: ticket)
            return
        }
        guard holding.isEmpty else {
            askForAccount(link, among: holding, origin: origin, ticket: ticket)
            return
        }
        let candidates = origin == .outside ? readings : [pressedIn]
        if candidates.count == 1, case .notJoined(let room, let via) = pressedIn.state, link.event != nil || !mayPreview(in: pressedIn.session) {
            // Nothing is asked of any server before Join: the join question is the consent.
            askToJoin(room, named: link.room, of: pressedIn.session, via: via, event: link.event, origin: origin)
            return
        }
        if candidates.count == 1, Self.asksOnlyOwnServer(link, own: pressedIn.session.surface.account.userId.server) {
            // Only the account's own server is asked: no question (the lead's clarification of 2026-11-17).
            let state = await pressedIn.session.surface.links.state(of: link)
            guard isLatestNavigation(ticket) else {
                return
            }
            await follow(link, state: state, in: pressedIn, origin: origin, ticket: ticket)
            return
        }
        askToLookUp(link, among: candidates, origin: origin, ticket: ticket)
    }

    /// Lands `link` in `reading`'s account by `state`, read from its store or from its server once the person agreed.
    private func follow(_ link: RoomLink, state: LinkedRoomState, in reading: LinkReading, origin: LinkOrigin, ticket: Int) async {
        let account = reading.account
        let session = reading.session
        switch state {
        case .joined(let room):
            if let event = link.event {
                await showStoredEvent(event, in: room, of: account, navigation: ticket)
            } else {
                show(room, of: account, anchor: .readPosition, thread: .main, record: .room(account, room), navigation: ticket)
            }
        case .invited(let room):
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: ticket)
            if link.intent == .join, link.event == nil {
                // DESIGN 3.15.5: an invite opened by an `action=join` link asks 'Join "…"?' over it.
                askToJoin(room, named: link.room, of: session, via: link.via, event: nil, listedName: Self.listedName(of: room, in: session), origin: origin)
            }
        case .requestRefused(let room), .requestPending(let room):
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: ticket)
        case .notJoined(let room, let via) where link.event == nil && mayPreview(in: session):
            presentRoomPreview(.room(room), via: via, in: session, intent: link.intent, address: link.room)
        case .notJoined(let room, let via):
            askToJoin(room, named: link.room, of: session, via: via, event: link.event, origin: origin)
        case .unresolved:
            statistics.unresolvedLinks += 1
            session.ui.inform(AppCopy.aliasUnknown, on: window)
        }
    }

    /// Asks before `link`, whose conversation none of `readings`' accounts is in, is looked up; with several accounts the
    /// question picks the one that asks. Look Up reads the link through that account's server and lands it; Cancel asks
    /// nobody.
    private func askToLookUp(_ link: RoomLink, among readings: [LinkReading], origin: LinkOrigin, ticket: Int) {
        guard let pressedIn = readings.first else {
            return
        }
        statistics.linkLookUpQuestions += 1
        let question = AppCopy.lookUpQuestion(server: Self.server(of: link), address: Self.address(of: link), action: Self.action(of: link), origin: origin)
        let chosen: @MainActor (LinkReading?) -> Void = { [weak self] reading in
            guard let self, self.isLatestNavigation(ticket) else {
                return
            }
            self.linkQuestion = nil
            guard let reading else {
                self.statistics.linkLookUpsCancelled += 1
                return
            }
            self.tasks.spawn { [weak self] in
                let state = await reading.session.surface.links.state(of: link)
                guard let self, self.isLatestNavigation(ticket) else {
                    return
                }
                await self.follow(link, state: state, in: reading, origin: origin, ticket: ticket)
            }
        }
        let shown: ShownPrompt?
        if readings.count > 1 {
            shown = pressedIn.session.ui.chooseOption(question, options: Self.labels(of: readings.map(\.session)), selected: 0, on: window) { answer in
                guard case .chosen(let index) = answer, readings.indices.contains(index) else {
                    chosen(nil)
                    return
                }
                chosen(readings[index])
            }
        } else {
            shown = pressedIn.session.ui.confirm(question, on: window) { answer in
                chosen(answer == .confirmed ? pressedIn : nil)
            }
        }
        keep(shown, of: ticket)
    }

    /// Asks which of `readings`' accounts, each in `link`'s conversation, opens it, and lands it there.
    private func askForAccount(_ link: RoomLink, among readings: [LinkReading], origin: LinkOrigin, ticket: Int) {
        guard let first = readings.first else {
            return
        }
        statistics.linkAccountQuestions += 1
        let question = AppCopy.accountQuestion(address: Self.address(of: link), origin: origin)
        let shown = first.session.ui.chooseOption(question, options: Self.labels(of: readings.map(\.session)), selected: 0, on: window) { [weak self] answer in
            guard let self, self.isLatestNavigation(ticket) else {
                return
            }
            self.linkQuestion = nil
            guard case .chosen(let index) = answer, readings.indices.contains(index), let state = readings[index].state.held else {
                return
            }
            let reading = readings[index]
            self.tasks.spawn { [weak self] in
                await self?.follow(link, state: state, in: reading, origin: origin, ticket: ticket)
            }
        }
        keep(shown, of: ticket)
    }

    /// Keeps `shown` as the link question while navigation `ticket` is the latest, so a newer link takes it down.
    private func keep(_ shown: ShownPrompt?, of ticket: Int) {
        guard let shown, shown.isShown, isCurrentNavigation(ticket) else {
            return
        }
        linkQuestion = shown
    }

    /// The server a question about `link` names: its alias's, else the first it routes through, else its room ID's.
    static func server(of link: RoomLink) -> String? {
        switch link.room {
        case .alias(let alias):
            return alias.server.rawValue
        case .room(let room):
            if let via = link.via.first {
                return via.rawValue
            }
            guard let colon = room.rawValue.firstIndex(of: ":") else {
                return nil
            }
            return String(room.rawValue[room.rawValue.index(after: colon)...])
        }
    }

    /// The address of `link` as it gave it: its room's alias or ID, and the message it names.
    static func address(of link: RoomLink) -> String {
        [link.room.rawValue, link.event?.rawValue].compactMap(\.self).joined(separator: " ")
    }

    /// What `link` would do once agreed.
    static func action(of link: RoomLink) -> LinkAction {
        if link.intent == .join {
            return .join
        }
        return link.event == nil ? .openConversation : .openMessage
    }

    /// A person link from outside Fabric (no action): the profile opens at once in the account shown, or another signed
    /// in, that has met the person (a member event of theirs in its store); when none has, "This link points to a person
    /// on … Look them up?" (Cancel the default) comes first, picking the account when several are signed in, since
    /// opening the profile asks the person's server for it.
    func openProfileFromOutside(_ user: UserId, of shownAccount: AccountKey) {
        let ticket = startNavigation()
        dropLinkSheets()
        tasks.spawn { [weak self] in
            guard let self, let shown = await self.session(of: shownAccount) else {
                Log.ui.notice("a person link named an account whose store cannot be read")
                return
            }
            var opened = [shown]
            for other in self.signedInAccounts.map(\.key) where other != shownAccount {
                guard self.isLatestNavigation(ticket) else {
                    return
                }
                if case .opened(let session) = await self.openAccount(other) {
                    opened.append(session)
                }
            }
            var knowing: AccountSession?
            for session in opened where knowing == nil {
                if await session.surface.links.knows(user) {
                    knowing = session
                }
            }
            let sessions = opened
            guard self.isLatestNavigation(ticket) else {
                return
            }
            if let knowing {
                self.showProfile(user, of: knowing.surface.key, click: nil)
                return
            }
            self.statistics.personQuestions += 1
            let question = AppCopy.personLookUpQuestion(user)
            let answered: @MainActor (AccountSession?) -> Void = { [weak self] session in
                guard let self, self.isLatestNavigation(ticket) else {
                    return
                }
                self.linkQuestion = nil
                if let session {
                    self.showProfile(user, of: session.surface.key, click: nil)
                }
            }
            let prompt: ShownPrompt?
            if sessions.count > 1 {
                prompt = shown.ui.chooseOption(
                    question, options: Self.labels(of: sessions), selected: 0, on: self.window
                ) { answer in
                    guard case .chosen(let index) = answer, sessions.indices.contains(index) else {
                        answered(nil)
                        return
                    }
                    answered(sessions[index])
                }
            } else {
                prompt = shown.ui.confirm(question, on: self.window) { answer in
                    answered(answer == .confirmed ? shown : nil)
                }
            }
            self.keep(prompt, of: ticket)
        }
    }

    /// How a question about a link names the accounts of `sessions`, in order: by user ID, and by user ID and device
    /// where two signed-in accounts are the same person ("@me:example.org (ABCDEFGH)"), so the menu never offers two
    /// items that read alike.
    static func labels(of sessions: [AccountSession]) -> [String] {
        let users = sessions.map(\.surface.account.userId.rawValue)
        return zip(users, sessions).map { user, session in
            users.count { $0 == user } > 1 ? "\(user) (\(session.surface.account.deviceId.rawValue))" : user
        }
    }

    /// Whether looking `link` up asks no server but the account's own, `own`: an alias on it, or a room whose servers to
    /// ask (the link's `via`, else the room ID's server) are all it. The owner's rule asks only before another server
    /// is contacted (the lead's clarification of 2026-11-17).
    static func asksOnlyOwnServer(_ link: RoomLink, own: ServerName) -> Bool {
        switch link.room {
        case .alias(let alias):
            return alias.server == own
        case .room(let room):
            guard link.via.isEmpty else {
                return link.via.allSatisfy { $0 == own }
            }
            guard let colon = room.rawValue.firstIndex(of: ":") else {
                return false
            }
            return String(room.rawValue[room.rawValue.index(after: colon)...]) == own.rawValue
        }
    }

    /// A chat link from outside Fabric (`action=chat`), which never acts by itself: every signed-in account's store is
    /// read, the shown one first; the one account with a direct chat with `user` opens it, several ask which; with none,
    /// "Start a conversation with …?" (Cancel the default), picking the account in it when several are signed in, comes
    /// before New Message, where nothing is sent before the first message.
    private func openChatFromOutside(with user: UserId, shownAccount: AccountKey, ticket: Int) async {
        guard let shown = await session(of: shownAccount) else {
            Log.ui.notice("a chat link named an account whose store cannot be read")
            return
        }
        var opened = [shown]
        for other in signedInAccounts.map(\.key) where other != shownAccount {
            guard isLatestNavigation(ticket) else {
                return
            }
            if case .opened(let session) = await openAccount(other) {
                opened.append(session)
            }
        }
        var found: [(session: AccountSession, room: RoomId)] = []
        for session in opened {
            if case .existing(let room) = await session.surface.links.directChat(with: user) {
                found.append((session, room))
            }
        }
        // The closures below keep copies, never the variables the loops built.
        let sessions = opened
        let chats = found
        guard isLatestNavigation(ticket) else {
            return
        }
        let open: @MainActor (AccountSession, RoomId) -> Void = { [weak self] session, room in
            let account = session.surface.key
            self?.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room), navigation: ticket)
        }
        if chats.count == 1, let only = chats.first {
            open(only.session, only.room)
            return
        }
        let question: Confirmation
        let labels: [String]
        let picked: @MainActor (Int) -> Void
        if chats.count > 1 {
            statistics.linkAccountQuestions += 1
            question = AppCopy.accountQuestion(address: user.rawValue, origin: .outside)
            labels = Self.labels(of: chats.map(\.session))
            picked = { index in
                open(chats[index].session, chats[index].room)
            }
        } else {
            statistics.chatQuestions += 1
            question = AppCopy.chatQuestion(user)
            labels = Self.labels(of: sessions)
            picked = { [weak self] index in
                let session = sessions[index]
                guard let self, self.offered(.startDirectChat, in: session) else {
                    return
                }
                if self.session !== session {
                    _ = self.show(session: session, restoring: false)
                }
                self.showNewMessage(to: [user], in: session)
            }
        }
        let answered: @MainActor (Int?) -> Void = { [weak self] index in
            guard let self, self.isLatestNavigation(ticket) else {
                return
            }
            self.linkQuestion = nil
            if let index {
                picked(index)
            }
        }
        let prompt: ShownPrompt?
        if labels.count > 1 {
            prompt = shown.ui.chooseOption(question, options: labels, selected: 0, on: window) { answer in
                guard case .chosen(let index) = answer, labels.indices.contains(index) else {
                    answered(nil)
                    return
                }
                answered(index)
            }
        } else {
            prompt = shown.ui.confirm(question, on: window) { answer in
                answered(answer == .confirmed ? 0 : nil)
            }
        }
        keep(prompt, of: ticket)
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
    func openChat(with user: UserId, of account: AccountKey, origin: LinkOrigin = .window) {
        let ticket = startNavigation()
        dropLinkSheets()
        guard origin == .window else {
            tasks.spawn { [weak self] in
                await self?.openChatFromOutside(with: user, shownAccount: account, ticket: ticket)
            }
            return
        }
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
            if self.session !== session {
                guard self.show(session: session) else {
                    return
                }
                // The person asked for this profile: a navigation still pending for the account would close it.
                self.supersedePendingNavigation()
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
        _ room: RoomId, named target: FabricAPI.RoomOrAlias, of session: AccountSession, via: [ServerName], event: EventId?, listedName: UserText? = nil,
        origin: LinkOrigin = .window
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
            message: L10n.joinLinkTitle(room: listedName ?? UserText(address)),
            detail: joinDetail(lines: AppCopy.outsideLines(address: address, origin: origin) + [AppCopy.joinDetail], of: session), confirmTitle: AppCopy.joinConfirm)
        let ui = session.ui
        let server = session.surface.account.userId.server.rawValue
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
                    ui.inform(GuestCopy.joinRefusal(refusal, server: server), on: self?.window)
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
        case .unreadable, .busy:
            return nil
        }
    }

    /// Puts a View Source window on screen through the account's scope and keeps it until it closes or its account
    /// leaves, whichever comes first: a closed window is let go at once, with the event's text; once the account left
    /// nothing opens.
    private func presentSource(_ controller: SourceWindowController, in ui: AccountUIScope) {
        let positioned = positionSource(controller)
        let shown = ui.open(controller, as: .sourceWindow, usesDefaultPlacement: !positioned) { [weak self, weak controller] in
            self?.sources.removeAll { $0 === controller }
        }
        guard let shown else {
            return
        }
        controller.closed = { [weak self, weak controller, weak shown] in
            if let self, let source = controller?.window, let display = source.screen?.visibleFrame {
                self.lastSourcePosition = (display, source.frame.origin)
            }
            shown?.end()
            self?.sources.removeAll { $0 === controller }
        }
        sources.append(controller)
        statistics.sourcesShown += 1
    }

    /// Positions the source on the invoking conversation's display before it orders forward.
    private func positionSource(_ controller: SourceWindowController) -> Bool {
        guard let window, let source = controller.window, let display = window.screen?.visibleFrame ?? parts.screen.targetVisibleFrame else {
            return false
        }
        let openOnDisplay = sources.reversed().compactMap(\.window).first { $0.screen?.visibleFrame == display }
        let previous = openOnDisplay?.frame.origin ?? lastSourcePosition.flatMap { $0.display == display ? $0.origin : nil }
        let frame = SourceWindowPlacement.frame(size: source.frame.size, near: window.frame, display: display, previous: previous)
        source.setFrame(frame, display: false)
        lastSourcePosition = (display, frame.origin)
        return true
    }
}

/// What one signed-in account's store says about a link, before any server is asked.
@MainActor
struct LinkReading {
    /// The account.
    let account: AccountKey
    /// Its session.
    let session: AccountSession
    /// The link's state in its store.
    let state: LocalLinkState
}
