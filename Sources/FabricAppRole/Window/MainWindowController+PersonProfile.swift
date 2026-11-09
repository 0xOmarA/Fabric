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
    /// offers Message, Verify, Shared Conversations and the ⋯ menu each under its gate. The panel is one of the
    /// account's: its scope closes it when the account leaves, and its lookup shows nothing after that.
    func openPersonPanel(of user: UserId, in session: AccountSession) {
        closeProfileCard()
        closeDetails()
        let slot = PresentationSlot()
        slot.presentation = session.ui.own(.profilePanel) { [weak self] in
            guard let self, let shown = slot.presentation, self.details.presentation === shown else {
                return
            }
            self.closeDetails()
        }
        guard let presentation = slot.presentation else {
            return
        }
        let room = session.shownRoom
        let me = session.surface.account.userId
        details.room = room
        details.account = session.surface.key
        details.owner = session
        details.presentation = presentation
        details.panelPerson = PanelPerson(user: user, name: user.rawValue, photo: nil)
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
        session.ui.spawn { [weak self, weak session] _ in
            guard let session else {
                return
            }
            let lookup = await session.profileLookup(of: user)
            let photo = (try? await readers.read { snapshot throws(StoreFailure) in try StoredMemberNames.avatar(of: user, in: snapshot) }.value)?.uri
            var facts: DetailsRoomFacts?
            if let room {
                facts = await Self.readDetails(of: room, for: me, readers: readers)
            }
            guard let self, self.details.ticket == ticket, self.details.panel === panel else {
                return
            }
            let name = RoomCopy.profileName(lookup) ?? user.rawValue
            self.details.panelPerson = PanelPerson(user: user, name: name, photo: photo)
            if let facts, let room {
                self.details.facts = facts
                self.details.watch = DetailsWatch(session: session, room: room, first: facts) { [weak self] facts in
                    self?.detailsChanged(facts, of: room)
                }
            }
            panel.show(self.personPanelContent(of: user, name: name, in: session))
            if let photo {
                self.statistics.profilePhotos.append(photo)
                self.requestProfilePhoto(photo, in: session)
            }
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

    /// The person page's content in the panel: the person's photo once it arrived (the default avatar until then and
    /// without one), Message where the account can start a direct chat, Verify where it can verify, no conversation
    /// rows.
    func personPanelContent(of user: UserId, name: String, in session: AccountSession) -> ProfileContent {
        let account = session.capabilities.current
        let photo = details.panelPerson.flatMap { $0.user == user ? $0.photo : nil }.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .full)] }
        return DetailsPlan.personPage(
            of: user, name: name, own: session.surface.account.userId, account: account, photo: photo,
            offersMessage: account.availability(of: .startDirectChat) == .offered)
    }

    /// The profile card of `user` at `point` of the window's content (3.13.3, Slack's `people/023`): the name the
    /// stored member events give, the presence and status the runtime holds, Message and View Profile; it asks the
    /// server nothing. Message opens the one-to-one conversation (or New Message), View Profile the person page in the
    /// profile panel; either closes the card. The card is one of the account's: its scope closes it when the account
    /// leaves, and a read that ends after that shows none.
    package func showProfileCard(of user: UserId, in session: AccountSession, at point: CGPoint) {
        closeProfileCard()
        let me = session.surface.account.userId
        let account = session.capabilities.current
        let report = session.surface.ephemeral.snapshot().presence[user]
        let readers = session.surface.readers
        let guest = account.tokenAccess == .guest
        session.ui.spawn { [weak self, weak session] ui in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in try StoredMemberNames.displayName(of: user, in: snapshot) }.value
            let photo = (try? await readers.read { snapshot throws(StoreFailure) in try StoredMemberNames.avatar(of: user, in: snapshot) }.value)?.uri
            guard let self, let session, self.session === session else {
                return
            }
            var name = user.rawValue
            if case .named(let named)? = stored, let shown = RoomCopy.profileName(.found(named)) {
                name = shown
            }
            let presence = Self.presenceMark(of: report, guest: guest)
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
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = card
            popover.contentSize = card.preferredContentSize
            let slot = PresentationSlot()
            let host = self.window?.contentView
            if host == nil || self.parts.presentation != .onScreen {
                _ = card.view
            }
            slot.presentation = ui.show(
                popover, relativeTo: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: host, edge: .maxX, as: .profileCard
            ) { [weak self] in
                guard let self, let shown = slot.presentation, self.details.cardPresentation === shown else {
                    return
                }
                self.closeProfileCard()
            }
            guard let presentation = slot.presentation else {
                return
            }
            self.details.card = card
            self.details.cardPopover = popover
            self.details.cardPresentation = presentation
            self.statistics.profileCards.append(user)
            if let photo {
                self.showCardPhoto(photo, on: card, in: session)
            }
        }
    }

    /// Closes the profile card, if one is open.
    package func closeProfileCard() {
        details.cardPresentation?.end()
        details.cardPresentation = nil
        details.cardPopover?.close()
        details.cardPopover = nil
        details.card = nil
        if let (source, token) = details.cardPhoto {
            source.release(token)
        }
        details.cardPhoto = nil
    }

    /// Shows the person's photo `uri` on `card` once it is decoded at the card's photo size, from the media repository of
    /// `session`, the account the card shows the person for, as every avatar is (MEDIA-05); the default avatar shows
    /// until then.
    private func showCardPhoto(_ uri: MxcUri, on card: ProfileCardController, in session: AccountSession) {
        statistics.profilePhotos.append(uri)
        if details.owner === session, let image = details.images[DetailsPhotoKey(uri: uri, size: .full)] {
            card.show(photo: image)
            return
        }
        let photos = session.profilePhotos
        let pixels = Int((ProfileCardController.photoSide * (window?.backingScaleFactor ?? 2)).rounded(.up))
        let token = photos.subscribe(uri, pixels: pixels) { [weak card] image in
            card?.show(photo: image)
        }
        details.cardPhoto = (photos, token)
    }
}

extension MainWindowController {
    /// The mark a person's presence `report` draws (C29): Slack's dot while online, its ring while away, nothing while
    /// offline, unreported, or seen by a guest, which receives no presence.
    static func presenceMark(of report: PresenceReport?, guest: Bool) -> PresenceMark? {
        PresenceMark(guest ? .guestAccount : .person(report?.state.map(PresenceState.init(wireValue:))))
    }

    /// The Members tab's presence for `session`'s account: each call reads the runtime's reports once and returns the
    /// lookup of a member's presence, the dot after their name; none for a guest's account.
    static func memberPresence(in session: AccountSession) -> @MainActor () -> (UserId) -> DetailsPresence? {
        let relay = session.surface.ephemeral
        let guest = session.capabilities.current.tokenAccess == .guest
        return {
            let reports = guest ? [:] : relay.snapshot().presence
            return { user in
                switch presenceMark(of: reports[user], guest: guest) {
                case .online?: .online
                case .away?: .away
                case nil: nil
                }
            }
        }
    }
}

/// Wakes `changed` after each batch of the account's presence and typing reports while it lives (the relay of
/// `AccountEphemeral`, which wakes on every lease's changes); its listener is counted in the account feed's census, so a
/// scene at rest has heard every report.
@MainActor
final class EphemeralWatch {
    /// The listener.
    private let tasks: ModelTasks

    /// Follows `session`'s account.
    init(session: AccountSession, changed: @escaping @MainActor () -> Void) {
        tasks = ModelTasks(census: session.surface.feed.census)
        let changes = session.surface.ephemeral.changes()
        tasks.spawn {
            for await _ in changes {
                changed()
            }
        }
    }
}

/// The person whose page the profile panel shows, when it shows one rather than the one-to-one conversation's person.
struct PanelPerson: Equatable {
    /// The person.
    let user: UserId
    /// Their name as last looked up, the user ID until then.
    let name: String
    /// Their photo, as a stored member event of theirs states it; nil until read and without one.
    let photo: MxcUri?
}
