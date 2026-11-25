internal import AppKit
internal import FabricAccount
package import FabricCore
internal import FabricJSON
internal import FabricPresentation
internal import FabricRichText
internal import FabricStore
internal import FabricStrings
package import FabricSync
internal import FabricUI
internal import FabricWork
internal import os

/// The menu bar's items the shell answers over features the window already has (DESIGN.md 3.29): View › Unread and
/// Show Joins and Leaves, Conversation › Mark as Read or Unread, Edit Last Message, Copy Link to Conversation, Go to
/// Pinned 1 to 9 and First Unpinned, Verify… and Forget Conversation….
///
/// | Item | Enabled when | Does |
/// |------|--------------|------|
/// | Unread | an account is shown and not locked; checked while the list's Unread switch is on | flips the switch |
/// | Show Joins and Leaves | a joined or held conversation is shown; checked while its switch is on | flips the switch the details show |
/// | Mark as Read or Unread | a joined conversation is shown | marks it unread when it is read, read otherwise |
/// | Edit Last Message | a joined conversation is shown with an own message that can be edited | edit in place on it |
/// | Copy Link to Conversation | a joined or held conversation is shown | its `matrix.to` link on the pasteboard |
/// | Go to Pinned n | the Favourites section holds n conversations | opens the n-th |
/// | First Unpinned | the list shows a conversation after the favourites | opens it |
/// | Verify… | a one-to-one conversation whose person the account may verify and the user has not verified | asks to verify them |
/// | Forget Conversation… | a held conversation on an account offered Forget | asks, then forgets it |
///
/// Every one is disabled while the account is locked, which hides the list and the conversation (3.20.6), and none
/// names what the page hides: Go to Favourite holds no conversation and Verify… is not offered.
extension MainWindowController {
    /// Whether the shell's menu item `command` of this file applies now.
    func canPerformMenuItem(_ command: MenuCommand) -> Bool {
        guard let session, lockedSlots.state == .active else {
            return false
        }
        switch command {
        case .unread:
            return true
        case .joinsAndLeaves:
            return parts.activityLinesOffered && session.capabilities.current.availability(of: .chooseActivityLines) == .offered
        case .copyConversationLink:
            return shownConversationRoom != nil
        case .markAsRead:
            if case .joined = conversation {
                return session.shownRoom != nil
            }
            return false
        case .editLastMessage:
            guard case .joined = conversation else {
                return false
            }
            return lastOwnMessageToEdit() != nil
        case .goToFavourite(let place):
            return favouriteRows.count >= place.rawValue
        case .firstAfterFavourites:
            return firstRowAfterFavourites != nil
        case .verifyPerson:
            guard case .joined = conversation else {
                return false
            }
            return verifiablePerson != nil
        case .forgetConversation:
            guard case .held = conversation else {
                return false
            }
            return session.capabilities.current.availability(of: .forget) == .offered
        default:
            return false
        }
    }

    /// Carries out the shell's menu item `command` of this file.
    func performMenuItem(_ command: MenuCommand) {
        guard let session else {
            return
        }
        switch command {
        case .unread:
            let filter = session.list.filter
            session.list.setFilter(SidebarFilter(unread: !filter.unread, tag: filter.tag))
        case .joinsAndLeaves:
            toggleJoinsAndLeaves(in: session)
        case .markAsRead:
            toggleRead(in: session)
        case .editLastMessage:
            guard let (message, inThread) = lastOwnMessageToEdit() else {
                Log.ui.notice("Edit Last Message opened nothing: no own message shown can be edited")
                return
            }
            if inThread {
                threadCard.editInPlace(message)
            } else {
                pane.editInPlace(message)
            }
        case .copyConversationLink:
            copyConversationLink(in: session)
        case .goToFavourite(let place):
            let rows = favouriteRows
            if rows.count >= place.rawValue {
                goTo(rows[place.rawValue - 1], in: .favourites, of: session)
            }
        case .firstAfterFavourites:
            if let (room, section) = firstRowAfterFavourites {
                goTo(room, in: section, of: session)
            }
        case .verifyPerson:
            if let person = verifiablePerson {
                verify(person.user, name: person.name ?? person.user.rawValue, in: session)
            }
        case .forgetConversation:
            if let room = session.shownRoom {
                let name = shownFacts.flatMap { $0.room == room ? conversationName(of: room, facts: $0, in: session) : nil } ?? L10n.roomTitleUnnamed()
                confirmForget(room, named: name, in: session)
            }
        default:
            return
        }
    }

    /// Whether the item of `command` of this file is checked: Unread while the list's switch is on, Show Joins and
    /// Leaves while Settings show people joining and leaving.
    func isMenuItemChecked(_ command: MenuCommand) -> Bool {
        switch command {
        case .unread:
            return session?.list.filter.unread == true
        case .joinsAndLeaves:
            guard let session else {
                return false
            }
            return !session.activityLines.settingsHide(.joinsAndLeaves)
        default:
            return false
        }
    }

    /// The shown conversation when it is joined or held: the one whose switches and link the items act on.
    private var shownConversationRoom: RoomId? {
        switch conversation {
        case .joined, .held: session?.shownRoom
        case .none, .invited: nil
        }
    }

    /// The shown conversation's read state as the store holds it (its counts and `m.marked_unread` flag, read with its
    /// other facts), the same whatever the list's scope, view or filter lists: unknown until read or while not counted.
    package var shownReadState: ShownReadState {
        guard let session, let room = session.shownRoom, let facts = shownFacts, facts.room == room else {
            return .unknown
        }
        return facts.read
    }

    /// The one-to-one conversation's person the account may verify (3.29.3, [S14]): its sole other joined member, with
    /// the name the header shows, while the user has not verified them; nil elsewhere, for a verified person, where the
    /// account is not offered verification, and while the account is locked, whose page shows no name of the account
    /// (3.20.6), so Verify… names no one.
    package var verifiablePerson: StoredHeaderMember? {
        guard let session, lockedSlots.state == .active, session.capabilities.current.availability(of: .verifyOtherDevice) == .offered,
            let facts = shownFacts, facts.room == session.shownRoom, facts.peerIdentity != .verified
        else {
            return nil
        }
        return Self.directPeer(of: facts, me: session.surface.account.userId)
    }

    /// The conversations of the Favourites section in the list's order, the rows Go to Pinned 1 to 9 open.
    package var favouriteRows: [RoomId] {
        session?.list.rows.compactMap { row in
            if case .room(let item, .favourites) = row { item.id } else { nil }
        } ?? []
    }

    /// The titles of the first nine conversations of the Favourites section, as the list draws them, which the Go to
    /// Favourite items take; none while the account is locked: its page draws no row, so no menu names a conversation
    /// (3.20.6), though the list keeps its rows under the page.
    var favouriteNames: [String] {
        guard lockedSlots.state == .active else {
            return []
        }
        let locale = parts.locale
        let rows = session?.list.rows.compactMap { row -> String? in
            if case .room(let item, .favourites) = row { RoomListText.title(item.title, locale: locale) } else { nil }
        } ?? []
        return Array(rows.prefix(PinnedShortcut.allCases.count))
    }

    /// The first conversation the list shows after the favourites (3.4.10), with its section.
    private var firstRowAfterFavourites: (RoomId, SidebarSectionID)? {
        session?.list.rows.lazy.compactMap { row -> (RoomId, SidebarSectionID)? in
            guard case .room(let item, let section) = row, section > .favourites else {
                return nil
            }
            return (item.id, section)
        }.first
    }

    /// Opens `room`'s row in `section`: focus stays in the list when it is there, and goes to the conversation's
    /// composer otherwise, as a quick switch does (ES 1.8.7).
    private func goTo(_ room: RoomId, in section: SidebarSectionID, of session: AccountSession) {
        let inList = (window?.firstResponder as? NSView).map { $0 === session.list.table || $0.isDescendant(of: session.list.table) } ?? false
        session.list.select(room, in: section)
        session.open(room, origin: inList ? .keyboard : .pointer)
    }

    /// View › Show Joins and Leaves: turns Settings' choice for people joining and leaving (DESIGN 3.8.8.4), as the
    /// Messages & media checkbox does; every conversation that does not choose for itself follows at once, and a refusal
    /// leaves the choice as it was.
    private func toggleJoinsAndLeaves(in session: AccountSession) {
        let backend = session.surface.activityLines
        let capabilities = session.capabilities.current
        let setting: ActivityLineSetting = session.activityLines.settingsHide(.joinsAndLeaves) ? .show : .hide
        session.ui.spawn { _ in
            if case .queued(let change) = await backend.set(.joinsAndLeaves, to: setting, capabilities: capabilities) {
                _ = await backend.follow(change)
            }
        }
    }

    /// Conversation › Mark as Read or Mark as Unread: marks the shown conversation unread when it is read, and read
    /// otherwise (3.29.3).
    private func toggleRead(in session: AccountSession) {
        guard let room = session.shownRoom else {
            return
        }
        let actions = session.actions
        let read = shownReadState == .read
        session.ui.spawn { [weak self] ui in
            await PressRecording.record(read ? .markUnread : .markRead, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                if read {
                    try await actions.markUnread(room)
                } else {
                    try await actions.markRead(room)
                }
            }
        }
    }

    /// The bar's Mark as Read and Escape in the transcript (R10): the conversation of `timeline` is marked read as
    /// Conversation › Mark as Read marks it, by the account that shows it.
    func markConversationRead(_ timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        session.ui.spawn { [weak self] ui in
            await PressRecording.record(.markRead, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                try await actions.markRead(timeline.room)
            }
        }
    }

    /// Mark Unread from Here on a message of `timeline`: the conversation is unread from `event` for the account that
    /// shows it, as Mark as Unread marks it, with its New line moved above the message at once.
    func markConversationUnread(from event: EventId, _ timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        if self.timeline.model?.key == timeline {
            self.timeline.conversationMarkedUnread()
        }
        let actions = session.actions
        session.ui.spawn { [weak self] ui in
            await PressRecording.record(.markUnread, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                try await actions.markUnread(timeline.room, from: event)
            }
        }
    }

    /// Conversation › Copy Link to Conversation: the conversation's `matrix.to` link by its canonical alias, or by its
    /// ID with the servers that route to it (`Permalink.room`), on the window's pasteboard. The reads are work of the
    /// account's scope: a link read after the account left writes nothing.
    private func copyConversationLink(in session: AccountSession) {
        guard let room = shownConversationRoom else {
            return
        }
        let readers = session.surface.readers
        let user = session.surface.account.userId
        let links = session.surface.links
        session.ui.spawn { [weak self] _ in
            let alias = await Self.canonicalAlias(of: room, for: user, readers: readers)
            let via = alias == nil ? await links.permalinkServers(of: room) : []
            guard let self else {
                return
            }
            self.pane.pasteboard.clearContents()
            self.pane.pasteboard.setString(Permalink.room(room, canonicalAlias: alias, via: via), forType: .string)
            self.statistics.conversationLinksCopied += 1
        }
    }

    /// The canonical alias of `room` as the store holds it; nil without one or when the store cannot be read.
    nonisolated static func canonicalAlias(of room: RoomId, for user: UserId, readers: ReaderPool) async -> RoomAlias? {
        let facts = RoomFacts(account: user)
        do {
            let text = try await readers.read { snapshot throws(StoreFailure) -> String? in
                guard case .content(let view) = try facts.state("m.room.canonical_alias", of: room, in: snapshot) else {
                    return nil
                }
                return try? view.decode(String.self, at: JSONKey("alias"))
            }.value
            return text.flatMap { try? RoomAlias($0) }
        } catch {
            Log.ui.error("a conversation's alias could not be read: \(cases: error)")
            return nil
        }
    }
}

/// The shown conversation's read state, which Mark as Read or Unread's title follows (3.29.3).
nonisolated package enum ShownReadState: Sendable, Equatable {
    /// Nothing unread: the item reads Mark as Unread.
    case read
    /// Something unread, or marked unread: the item reads Mark as Read.
    case unread
    /// Not counted yet: the item reads Mark as Read.
    case unknown
}
