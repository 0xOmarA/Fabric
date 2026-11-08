package import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricPresentation
internal import FabricProtocol
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import FabricUI

/// A person reached outside a conversation's own details (DESIGN.md 3.13.3): a click on a person (a user pill, a
/// sender) opens the profile card there, and a user link or the card's View Profile opens the person page in the
/// profile panel, the right card slot the thread card uses, beside the shown conversation.
extension MainWindowController {
    /// The person page of `user` in the profile panel, beside the shown conversation (if any), which the panel belongs
    /// to and closes with: it opens at once under the user's ID, names the person once the profile lookup answers, and
    /// offers Message, Verify, Shared Conversations and the ⋯ menu each under its gate.
    func openPersonPanel(of user: UserId, in session: AccountSession) {
        closeProfileCard()
        closeDetails()
        let room = session.shownRoom
        let me = session.surface.account.userId
        details.room = room
        details.owner = session
        details.panelPerson = PanelPerson(user: user, name: user.rawValue)
        let panel = ProfilePanelController(content: personPanelContent(of: user, name: user.rawValue, in: session), embedsHeader: false) {
            [weak self, weak session] command in
            guard let self, let session else {
                return
            }
            self.handlePersonPanel(command, of: user, in: session)
        }
        panel.body.overflowMenu = { [weak self] in
            self?.personMenu(of: user, in: room)
        }
        details.panel = panel
        releaseThreadForOtherContent()
        inspector.show(.profile(user), controller: panel)
        sideCard.slots.fill(.header, with: panel.headerController)
        split.showRightCard(true)
        let ticket = details.ticket
        let readers = session.surface.readers
        tasks.spawn { [weak self, weak session] in
            guard let session else {
                return
            }
            let lookup = await session.profileLookup(of: user)
            let facts = await room.asyncMap { await Self.readDetails(of: $0, for: me, readers: readers) } ?? nil
            guard let self, self.details.ticket == ticket, self.details.panel === panel else {
                return
            }
            let name = RoomCopy.profileName(lookup) ?? user.rawValue
            self.details.panelPerson = PanelPerson(user: user, name: name)
            if let facts, let room {
                self.details.facts = facts
                self.details.watch = DetailsWatch(session: session, room: room, first: facts) { [weak self] facts in
                    self?.detailsChanged(facts, of: room)
                }
            }
            panel.show(self.personPanelContent(of: user, name: name, in: session))
        }
    }

    /// What a control of the person panel asks: Message, Verify and the panel's close and back act on the person here;
    /// the rest go to the details of the conversation the panel belongs to, where there is one.
    private func handlePersonPanel(_ command: DetailsCommand, of user: UserId, in session: AccountSession) {
        switch command {
        case .close:
            closeDetails()
        case .back:
            details.panel?.pop()
        case .message:
            closeDetails()
            openDirectMessage(with: user, in: session)
        case .verify:
            verify(user, in: session)
        default:
            if let room = details.room {
                handleDetails(command, room: room, person: user)
            }
        }
    }

    /// The person page's content in the panel: Message where the account can start a direct chat, Verify where it can
    /// verify, no conversation rows.
    func personPanelContent(of user: UserId, name: String, in session: AccountSession) -> ProfileContent {
        let account = session.capabilities.current
        return DetailsPlan.personPage(
            of: user, name: name, own: session.surface.account.userId, account: account,
            offersMessage: account.availability(of: .startDirectChat) == .offered)
    }

    /// The profile card of `user` at `point` of the window's content (3.13.3, Slack's `people/023`): the name the
    /// stored member events give, the presence and status the runtime holds, Message and View Profile; it asks the
    /// server nothing. Message opens the one-to-one conversation (or New Message), View Profile the person page in the
    /// profile panel; either closes the card.
    package func showProfileCard(of user: UserId, in session: AccountSession, at point: CGPoint) {
        closeProfileCard()
        let me = session.surface.account.userId
        let account = session.capabilities.current
        let report = session.surface.ephemeral.snapshot().presence[user]
        let readers = session.surface.readers
        let guest = account.tokenAccess == .guest
        tasks.spawn { [weak self, weak session] in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in try StoredMemberNames.displayName(of: user, in: snapshot) }.value
            guard let self, let session, self.session === session else {
                return
            }
            var name = user.rawValue
            if case .named(let named)? = stored {
                name = named.revealForDisplay()
            }
            var presence: PresenceMark?
            if !guest, let state = report?.state {
                switch PresenceState(wireValue: state) {
                case .online: presence = .online
                case .unavailable: presence = .away
                default: presence = nil
                }
            }
            let content = ProfileCardContent(
                name: name, userID: user.rawValue, avatar: .defaultAvatar(userID: user.rawValue), isVerified: false, presence: presence,
                status: guest ? nil : report?.statusMessage, localTime: nil,
                offersMessage: user != me && account.availability(of: .startDirectChat) == .offered)
            let card = ProfileCardController(content: content) { [weak self, weak session] command in
                guard let self, let session else {
                    return
                }
                self.closeProfileCard()
                switch command {
                case .message: self.openDirectMessage(with: user, in: session)
                case .viewProfile: self.openPersonPanel(of: user, in: session)
                }
            }
            self.details.card = card
            self.statistics.profileCards.append(user)
            guard case .onScreen = self.parts.presentation, let host = self.window?.contentView else {
                _ = card.view
                return
            }
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = card
            popover.contentSize = card.preferredContentSize
            self.details.cardPopover = popover
            popover.show(relativeTo: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: host, preferredEdge: .maxX)
        }
    }

    /// Closes the profile card, if one is open.
    func closeProfileCard() {
        details.cardPopover?.close()
        details.cardPopover = nil
        details.card = nil
    }
}

extension Optional {
    /// `transform` of the value, awaited, or nil.
    fileprivate func asyncMap<Result>(_ transform: (Wrapped) async -> Result) async -> Result? {
        guard let value = self else {
            return nil
        }
        return await transform(value)
    }
}

/// The person whose page the profile panel shows, when it shows one rather than the one-to-one conversation's person.
struct PanelPerson: Equatable {
    /// The person.
    let user: UserId
    /// Their name as last looked up, the user ID until then.
    let name: String
}
