internal import FabricComponents
internal import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricSearch
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout
package import FabricUI
internal import FabricWork
internal import Foundation

/// What the New Message pane shows under its header.
@MainActor
enum NewMessageBody {
    /// Nobody chosen or an unknown chip. The pane can hold a local draft without any destination.
    case nothing
    /// The conversation the chosen people already share: its history and its own composer.
    case conversation(RoomId)
    /// No conversation with exactly them exists: a composer whose first send creates it.
    case newConversation(ComposerController, NewConversationStarter, NewConversationHost, line: String)
}

/// The New Message pane the window shows over its conversation card (DESIGN.md 3.17.1), with what it opened over and
/// what it shows under its header.
@MainActor
package struct NewMessagePresence {
    /// Session-only. Resolve the original recipients again before showing a conversation.
    struct Draft {
        let id = UUID()
        let message: ComposerController.FirstDraft
        let recipients: [PersonToken]
        let unfinishedName: String
    }

    weak var draftOwner: AccountSession?
    package let pane: NewMessagePaneController
    /// Its suggestions' and chips' pictures.
    let photos: SuggestionPhotoSource
    /// The account it belongs to.
    let account: AccountKey
    /// The sidebar whose room selection the draft covers.
    let list: RoomListViewController
    /// The conversation shown when it opened, shown again when it closes without a send.
    let previous: RoomId?
    /// The original timeline and offset before the recipient pane or its new conversation changes the card.
    let previousPlace: ReadingPlace?
    /// The page to reveal on cancellation. The history entry itself stays put
    /// while the user is comparing recipients.
    enum Origin {
        case conversation(HeaderTab)
        case thread(HistoryEntry)
        case activity
        case page(HistoryPage)
    }
    let origin: Origin
    let returnsToResults: Bool
    /// The focus the person had before the recipient field took it.
    let previousFocus: WeakView?
    /// The room the window shows under the pane now: any other means the person moved on.
    var expected: RoomId?
    /// What shows under the header.
    var body: NewMessageBody
    /// Counts the people lookups, so only the newest one's answer shows.
    var ticket = 0
    /// The recipient list the current lookup or composer belongs to.
    var recipients: [UserId] = []
    /// Last resolved recipients, before an addition or deletion that might be cancelled.
    var resolvedTokens: [PersonToken] = []
    /// What was in the matched room before this composition. A prior draft never silently
    /// becomes a group message, even when the room was already on screen.
    var originalDraft: ComposerController.RecipientDraft?
    /// Hides the old conversation while resolving a changed recipient list.
    var resolving = false
    /// The text of a held new conversation reopened from the list's top (DESIGN 3.12.3), which the first composer the
    /// pane shows takes: the new conversation's, or the existing conversation's when one with the people exists by now.
    var heldText: String?
    /// A first message and an existing conversation's draft stay separate until the user agrees.
    var combineDraft: ShownPrompt?
    /// Text entered before a recipient was chosen, including a second Return during the lookup.
    var unaddressed: (composer: ComposerController, host: NewConversationHost)?
    /// Keep the previous editor alive until the field finishes committing its chip.
    var transferring: ComposerController?

    /// The composer under the pane's header: the shown conversation's, or the new conversation's.
    package var composerUnder: ComposerController? {
        if case .newConversation(let composer, _, _, _) = body {
            return composer
        }
        return nil
    }

    /// A room composer can save its own draft. A first message has no room key yet,
    /// so replacing this pane would lose the only copy.
    var hasUnsavedFirstMessage: Bool {
        if heldText != nil { return true }
        guard let editor = composerUnder ?? unaddressed?.composer ?? transferring else { return false }
        return !editor.textView.string.isEmpty || !editor.attachments.isEmpty || editor.pollDraft != nil || editor.model.phase != .editing
    }
}

extension MainWindowController {
    /// File › New Message, the list header's New Message button and the rail's: the card's header becomes New Message's
    /// title and To rows with the cursor in the To field, and the right card closes. As people are chosen the card shows
    /// the conversation with exactly them under the pane: its history and composer when it exists, otherwise a composer
    /// whose first send creates it. Nothing is created on the server before that send. The pane closes on Escape (the
    /// conversation shown before shows again), when the window shows another conversation or account, when the
    /// account is locked, and once a message was sent, when it becomes that conversation.
    func showNewMessage(in session: AccountSession, choosingPeople: Bool = true, resumeDraft: Bool = true) {
        if toasts.showing?.toast == .resumeInNewMessage { toasts.dismiss() }
        let results = search?.isOpen == true
        if results {
            searchGivesWay()
            searchField.giveWay()
        }
        if choosingPeople, let shown = newMessage, shown.account == session.surface.key, shown.list === session.list, shown.hasUnsavedFirstMessage {
            if let editor = shown.composerUnder {
                window?.makeFirstResponder(editor.textView)
            } else {
                shown.pane.focus()
            }
            return
        }
        saveHistoryPlace()
        let origin: NewMessagePresence.Origin
        if let page = visiblePagePlace { origin = .page(page) }
        else if case .thread = inspector.content, let entry = history.current, entry.threadPlace != nil { origin = .thread(entry) }
        else if session.listView.tab == .mentions { origin = .activity }
        else { origin = .conversation(header.selectedTab) }
        let previousPlace = timeline.readingPlace()
        let previousFocus = (window?.firstResponder as? NSView).map(WeakView.init)
        let prior = newMessage.flatMap { $0.account == session.surface.key && $0.list === session.list ? $0 : nil }
        closeRoomBrowser()
        closeNewMessage(restoring: false)
        if case .thread = inspector.content { closeThread(returningToActivity: false) }
        leaveActivityForConversation(in: session)
        if header.selectedTab != .messages { showMessagesTab() }
        closeDetailsOrRightCard()
        let people = PeopleSuggestionsModel(finder: session.surface.admin.people(for: session.capabilities.current), time: parts.time)
        let photos = SuggestionPhotoSource(images: session.avatars)
        let shown = NewMessagePaneController(
            people: people, server: session.surface.account.userId.server.rawValue, photos: photos,
            recent: recentRecipients(in: session))
        shown.conversationFooterHeight = { [weak pane] in pane?.draftFooterHeight ?? 0 }
        shown.onRequest = { [weak self, weak session, weak shown] request in
            guard let self, let session, let shown, self.newMessage?.pane === shown, self.session === session else {
                return
            }
            self.answer(request, in: session)
        }
        shown.onHeaderHeightChange = { [weak self, weak shown] in
            guard let self, let shown, self.newMessage?.pane === shown else {
                return
            }
            self.conversationCard.overlayReach = .inPlaceOfHeader(shown.headerHeight)
        }
        newMessage = NewMessagePresence(
            pane: shown, photos: photos, account: session.surface.key, list: session.list, previous: prior?.previous ?? session.shownRoom,
            previousPlace: prior?.previousPlace ?? previousPlace, origin: prior?.origin ?? origin, returnsToResults: results || prior?.returnsToResults == true,
            previousFocus: prior?.previousFocus ?? previousFocus, expected: session.shownRoom, body: .nothing)
        shown.view.frame = conversationCard.view.bounds
        shown.restriction = Self.startRestriction(of: session)
        pane.setConversationCover(true)
        session.list.selectionCovered = true
        conversationCard.slots.fill(.overlay, with: shown)
        conversationCard.overlayReach = .inPlaceOfHeader(shown.headerHeight)
        if choosingPeople {
            completeRoomChoices(in: shown, session: session)
            offerUnaddressedDraft(in: session)
            if resumeDraft { newMessage?.draftOwner = session }
        }
        if newMessage?.draftOwner?.interruptedFirstMessages.isEmpty == false { shown.offerResume() }
        conversationCard.view.layoutSubtreeIfNeeded()
        shown.focus(suggesting: choosingPeople)
        refreshWindowTitle()
        refreshNavigation()
    }

    /// Use the same joined destinations as the sidebar, with the most recently active ones first.
    /// Nothing is read over the network when the recipient field opens.
    private func recentRecipients(in session: AccountSession) -> [ForwardRecipient] {
        session.listModel.content.items.filter(Self.offeredRecipient).sorted { $0.activity > $1.activity }.compactMap { item in
            let face: ForwardRecipient.Face
            switch item.face {
            case .person(let peer): face = .person(peer, photo: item.personAvatar)
            case .room: face = .room(item.access)
            case .group, .personNotKnown: return nil
            }
            return ForwardRecipient(
                room: item.id, name: RoomListText.title(item.title, locale: parts.locale), face: face,
                identity: item.addressLabel, addresses: item.addresses)
        }
    }

    nonisolated private static func offeredRecipient(_ item: RoomListItem) -> Bool {
        item.kind == .room && item.standing == .member && item.section != .invites && item.section != .serverNotices
    }

    /// The DMs tab, a space and a partially loaded Home are not the account's room directory.
    /// Keep first paint local to the page and fill in the other rooms without changing that page.
    private func completeRoomChoices(in editor: NewMessagePaneController, session: AccountSession) {
        let list = session.listModel
        if list.filter == .all, list.hasCurrentPage, case .loaded(let page) = list.content, page.value.more == .complete { return }
        let user = session.surface.account.userId
        let readers = session.surface.readers
        let locale = parts.locale
        editor.picker.loadingRooms = true
        session.ui.spawn { [weak self, weak editor] ui in
            let rooms = try? await readers.read { snapshot throws(StoreFailure) in
                try Self.messageRooms(of: user, locale: locale, in: snapshot)
            }.value
            guard ui.isLive, let editor, self?.newMessage?.pane === editor else { return }
            editor.picker.finishLoadingRooms(rooms)
        }
    }

    nonisolated private static func messageRoom(_ room: RoomId, of user: UserId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> RoomSummaryRecord?
    {
        guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot),
            summary.kind == .room, ServerNoticeRoom(summary.tags) == .untagged,
            try ConversationFaces.face(of: room, own: user, summary: summary, in: snapshot) == .room else { return nil }
        return summary
    }

    nonisolated private static func messageRooms(of user: UserId, locale: Locale, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [ForwardRecipient]
    {
        let facts = RoomFacts(account: user)
        var rooms: [(id: RoomId, activity: ActivityKey, name: String, access: RoomAccessGlyph, aliases: [RoomAlias])] = []
        for id in try ConversationMenuReads.joinedRooms(in: snapshot) {
            guard let summary = try messageRoom(id, of: user, in: snapshot) else { continue }
            let name = RoomListText.title(RoomTitle(summary.displayName, locale: locale), locale: locale)
            let access = RoomAccessGlyph(joinRule: try facts.joinRule(of: id, in: snapshot))
            rooms.append((id, summary.activity, name, access, try facts.publishedAddresses(of: id, in: snapshot)))
        }
        let shared = DisplayNames.ambiguousIDs(rooms.map { ($0.id, $0.name) })
        let aliases = RoomListItem.distinguishingAddresses(rooms.filter { shared.contains($0.id) }.map { ($0.id, $0.aliases.first?.rawValue) })
        let labels = RoomListItem.addressLabels(aliases, own: user)
        return rooms.sorted { $0.activity > $1.activity }.map {
            ForwardRecipient(room: $0.id, name: $0.name, face: .room($0.access), identity: labels[$0.id], addresses: $0.aliases)
        }
    }

    /// A held new conversation of the list's top was opened (DESIGN 3.12.3): its held creation is removed, so nothing of it
    /// goes by itself, and New Message opens with its people in "To:" and its text in the box, where Send sends it now.
    func openHeldConversation(_ held: HeldConversation, in session: AccountSession) {
        let actions = session.actions
        session.ui.spawn { _ in
            await actions.answerHeldAct(held.intent, .drop)
        }
        showNewMessage(to: held.people, in: session)
        newMessage?.heldText = held.body
    }

    /// New Message with `people` already in "To:" (a profile's or a person page's Message): the pane opens as
    /// `showNewMessage(in:)` opens it, then their chips are added, named and pictured as the account's stored member
    /// events show them, and the card shows the conversation with exactly them (the existing one) or a composer whose
    /// first send creates it. Nothing is created before that send.
    func showNewMessage(to people: [UserId], in session: AccountSession, continuing input: ReturningComposer? = nil) {
        showNewMessage(in: session, choosingPeople: people.isEmpty, resumeDraft: false)
        guard let shown = newMessage?.pane, !people.isEmpty else {
            return
        }
        if let input, let shell = window as? ShellWindow {
            newMessage?.draftOwner = session
            offerUnaddressedDraft(in: session)
            if let first = newMessage?.unaddressed?.composer, shell.makeFirstResponder(first.textView) {
                input.resumeFirstMessage(in: shell, account: session.surface.key, composer: first)
            }
        }
        let readers = session.surface.readers
        session.ui.spawn { [weak self, weak shown] _ in
            let profiles = try? await readers.read { snapshot throws(StoreFailure) in
                try StoredMemberNames.profiles(of: people, in: snapshot)
            }.value
            let tokens = people.map { person in
                let stored = profiles?[person]
                var name: String?
                if case .named(let named)? = stored?.name {
                    name = RoomCopy.profileName(.found(named))
                }
                return PersonToken(user: person, name: name, photo: stored?.photo.uri)
            }
            guard let self, let shown, self.newMessage?.pane === shown else {
                return
            }
            shown.field.add(tokens)
        }
    }

    /// Gives the held conversation's text, if the pane carries one, to `composer`, once: after the conversation's draft,
    /// never in its place.
    private func giveHeldText(to composer: ComposerController, in session: AccountSession) {
        guard let text = newMessage?.heldText else {
            return
        }
        newMessage?.heldText = nil
        session.ui.spawn { [weak composer] _ in
            await composer?.giveBack(RichContent.document(plainBody: text))
        }
    }

    /// Does what the pane asked.
    private func answer(_ request: NewMessageRequest, in session: AccountSession) {
        switch request {
        case .resumeDraft:
            guard let shown = newMessage, shown.draftOwner === session, !shown.hasUnsavedFirstMessage,
                shown.pane.field.tokens.isEmpty, shown.pane.field.text.isEmpty, !shown.resolving, let editor = shown.unaddressed?.composer,
                let interrupted = session.interruptedFirstMessages.popLast() else { return }
            editor.resumeFirstDraft(interrupted.message)
            if !interrupted.recipients.isEmpty { shown.pane.field.add(interrupted.recipients) }
            shown.pane.field.text = interrupted.unfinishedName
            shown.pane.focus(suggesting: false)
        case .cancel:
            closeNewMessage(restoring: true)
        case .room(let room):
            guard let editor = newMessage?.pane, editor.field.tokens.isEmpty else { return }
            newMessage?.ticket += 1
            if session.listModel.hasCurrentPage, session.listModel.content.items.contains(where: {
                $0.id == room && Self.offeredRecipient($0) && $0.face == .room
            }) {
                chooseExisting(room, in: session, fromRoomPicker: true)
                return
            }
            // An off-page choice may have been left while the field was open.
            let ticket = newMessage?.ticket
            let query = editor.field.text
            let user = session.surface.account.userId
            let readers = session.surface.readers
            session.ui.spawn { [weak self, weak session, weak editor] ui in
                let available = try? await readers.read { snapshot throws(StoreFailure) in
                    guard case .known(.joined) = try RoomFacts(account: user).ownMembership(of: room, in: snapshot) else { return false }
                    return try Self.messageRoom(room, of: user, in: snapshot) != nil
                }.value
                guard let self, let session, let editor, ui.isLive, self.session === session, newMessage?.pane === editor,
                    newMessage?.ticket == ticket, editor.field.text == query, editor.field.tokens.isEmpty else { return }
                guard available == true else {
                    editor.picker.roomUnavailable(room)
                    return
                }
                chooseExisting(room, in: session, fromRoomPicker: true)
            }
        case .focusComposer:
            if newMessage?.resolving == true {
                offerUnaddressedDraft(in: session)
                if let draft = newMessage?.unaddressed?.composer {
                    window?.makeFirstResponder(draft.textView)
                }
                return
            }
            guard !pane.view.isHidden, let composer = newMessage?.composerUnder ?? pane.composer,
                !composer.textView.isHiddenOrHasHiddenAncestor
            else {
                return
            }
            window?.makeFirstResponder(composer.textView)
        case .people(let people, let unknown):
            showConversation(with: unknown ? [] : people, in: session)
        }
    }

    /// Shows under the pane the conversation with exactly `people`: nothing for nobody; the existing conversation; or a
    /// composer for a new one. Only the newest lookup's answer shows.
    private func showConversation(with people: [UserId], in session: AccountSession, moveExisting: Bool = false) {
        guard var shown = newMessage, shown.recipients != people, shown.combineDraft?.isShown != true else { return }
        if case .conversation(let room) = shown.body, let previous = pane.composer, previous.model.room == room {
            if let original = shown.originalDraft, let current = previous.recipientDraft, !current.isEmpty {
                if original.matches(current) {
                    shown.pane.notePrivateDraft()
                } else if original.isEmpty || moveExisting {
                    shown.transferring = previous
                } else {
                    confirmMovingDraft(with: people, in: session, from: shown)
                    return
                }
            }
            previous.onSent = nil
            shown.body = .nothing
        }
        let firstDraft = shown.composerUnder
        if let firstDraft, window?.firstResponder === firstDraft.textView {
            shown.pane.focus(suggesting: false)
        }
        if case .newConversation(_, let starter, _, _) = shown.body {
            starter.dismissConfirmation()
            if shown.hasUnsavedFirstMessage { shown.transferring = firstDraft }
            shown.body = .nothing
        }
        shown.ticket += 1
        shown.recipients = people
        if people.isEmpty { shown.resolvedTokens = [] }
        shown.resolving = !people.isEmpty
        shown.pane.showNotEncrypted(false, contrast: parts.displayOptions.options.contrast)
        let ticket = shown.ticket
        newMessage = shown
        guard !people.isEmpty else {
            show(.nothing, in: session)
            return
        }
        pane.setConversationCover(true)
        session.list.selectionCovered = true
        let links = session.surface.links
        let landing = newMessageLookup
        session.ui.spawn { [weak self, weak session, weak editor = shown.pane] _ in
            // Constructing a replacement editor inside an accessibility value change
            // makes AppKit report a failed edit even though it accepted the chip.
            // Return can still request this draft synchronously before the lookup.
            if let session, self?.newMessage?.pane === editor, self?.newMessage?.ticket == ticket, self?.newMessage?.transferring != nil {
                self?.offerUnaddressedDraft(in: session)
            }
            let lookup = await links.conversation(with: people)
            await landing(people)
            guard let self, let session, let editor, self.session === session, self.newMessage?.pane === editor,
                self.newMessage?.ticket == ticket
            else {
                return
            }
            switch lookup {
            case .existing(let room):
                self.chooseExisting(room, in: session, fromRoomPicker: false)
            case .none:
                // A suspended account cannot start a conversation: the pane says so and offers no composer for one.
                if let line = Self.startRestriction(of: session) {
                    self.newMessage?.pane.restriction = line
                    self.show(.nothing, in: session)
                } else {
                    self.showNewConversation(with: people, in: session)
                }
            case .unreadable:
                self.show(.nothing, in: session)
                session.ui.inform(RoomAdminCopy.failure(.storage), on: self.window)
            }
        }
    }

    /// The user edited content which predates New Message. Widening its audience needs
    /// a deliberate choice. Cancel restores the original chips and the current revision.
    private func confirmMovingDraft(with people: [UserId], in session: AccountSession, from shown: NewMessagePresence) {
        let question = Confirmation(
            message: L10n.newMessageMoveDraft(), detail: L10n.newMessageMoveDraftDetail(),
            confirmTitle: L10n.newMessageMove(), defaultButton: .cancel)
        let ticket = shown.ticket
        let tokens = shown.resolvedTokens
        let prompt = session.ui.confirm(question, on: window) { [weak self, weak session, weak editor = shown.pane] answer in
            guard let self, let session, let editor, self.session === session,
                newMessage?.pane === editor, newMessage?.ticket == ticket else { return }
            newMessage?.combineDraft = nil
            if answer == .confirmed {
                showConversation(with: people, in: session, moveExisting: true)
            } else {
                editor.restoreRecipients(tokens)
            }
        }
        if let prompt, prompt.isShown { newMessage?.combineDraft = prompt }
    }

    /// Keep the first message in its own editor while a saved draft loads. A later lookup or
    /// navigation invalidates this handoff, so a late answer cannot put text in another room.
    private func chooseExisting(_ room: RoomId, in session: AccountSession, fromRoomPicker: Bool) {
        guard let shown = newMessage, shown.combineDraft?.isShown != true else { return }
        newMessage?.expected = room
        let current = timeline.model?.key
        if current?.room != room || current?.thread != .main || pane.composer == nil {
            session.show(room, anchor: .liveEnd, thread: .main, recordingVisit: false)
        }
        guard let composer = pane.composer, composer.model.room == room, newMessage?.pane === shown.pane else { return }
        let ticket = shown.ticket
        // Determine whether the room had a private draft before any new input reaches it.
        if !composer.draftRestored {
            composer.draftRestoredChanged = { [weak self, weak session, weak composer, weak editor = shown.pane] in
                composer?.draftRestoredChanged = {}
                guard let self, let session, let composer, let editor, newMessage?.pane === editor,
                    newMessage?.ticket == ticket, pane.composer === composer
                else { return }
                chooseExisting(room, in: session, fromRoomPicker: fromRoomPicker)
            }
            return
        }
        if let first = shown.unaddressed?.composer, !first.textView.string.isEmpty || !first.attachments.isEmpty {
            if !composer.textView.string.isEmpty || !composer.attachments.isEmpty {
                let question = Confirmation(
                    message: L10n.newMessageCombineDraft(), detail: L10n.newMessageCombineDraftDetail(),
                    confirmTitle: L10n.newMessageAddToDraft(), defaultButton: .cancel)
                let prompt = session.ui.confirm(question, on: window) { [weak self, weak session, weak composer, weak editor = shown.pane] answer in
                    guard let self, let session, let editor, let composer, newMessage?.pane === editor,
                        newMessage?.ticket == ticket, pane.composer === composer
                    else { return }
                    newMessage?.combineDraft = nil
                    if answer == .confirmed {
                        revealConversation(room, in: session, fromRoomPicker: fromRoomPicker)
                    } else {
                        let tokens = newMessage?.resolvedTokens ?? []
                        editor.restoreRecipients(tokens)
                        let earlier = tokens.compactMap(\.user)
                        if earlier.isEmpty {
                            newMessage?.recipients = []
                            show(.nothing, in: session)
                        } else {
                            showConversation(with: earlier, in: session)
                        }
                    }
                }
                if let prompt, prompt.isShown { newMessage?.combineDraft = prompt }
                return
            }
        }
        revealConversation(room, in: session, fromRoomPicker: fromRoomPicker)
    }

    private func revealConversation(_ room: RoomId, in session: AccountSession, fromRoomPicker: Bool) {
        show(.conversation(room), in: session)
        if fromRoomPicker {
            closeNewMessage(restoring: false)
            session.acceptRecipient(room, fromRoomPicker: true)
            focus.focus(.mainComposer(room))
        }
    }

    /// Shows `body` under the pane.
    private func show(_ body: NewMessageBody, in session: AccountSession) {
        guard var shown = newMessage else {
            return
        }
        let pending = shown.unaddressed
        let wasWriting = pending.map { window?.firstResponder === $0.composer.textView } ?? false
        shown.unaddressed = nil
        shown.resolving = false
        shown.body = body
        switch body {
        case .nothing:
            shown.unaddressed = pending
            newMessage = shown
            pane.setConversationCover(true)
            session.list.selectionCovered = true
            offerUnaddressedDraft(in: session)
            return
        case .conversation(let room):
            shown.originalDraft = pane.composer?.recipientDraft
            shown.resolvedTokens = shown.pane.field.tokens
            newMessage = shown
            let unencrypted = header.content?.conversation == room.rawValue && header.content?.notEncrypted == true
            shown.pane.showNotEncrypted(unencrypted, contrast: parts.displayOptions.options.contrast)
            pane.setConversationCover(false)
            session.list.selectionCovered = false
            pane.composer?.onSent = { [weak self] in self?.newMessageSent() }
            if let composer = pane.composer {
                giveHeldText(to: composer, in: session)
                if let draft = pending?.composer { composer.recoverFirstDraft(from: draft) }
                if wasWriting { window?.makeFirstResponder(composer.textView) }
            }
        case .newConversation(let composer, _, let host, let line):
            shown.originalDraft = nil
            shown.resolvedTokens = shown.pane.field.tokens
            newMessage = shown
            if let draft = pending?.composer { composer.recoverFirstDraft(from: draft) }
            pane.showNewConversation(composer: composer, host: host, line: line)
            pane.setConversationCover(false)
            if wasWriting { window?.makeFirstResponder(composer.textView) }
        }
        shown.pane.showDraft(nil)
        conversationCard.view.needsLayout = true
    }

    /// A second jump can supersede a person's lookup after typing began.
    /// Finish those edits in a private first-message box with no send path.
    func keepInterruptedContact(_ input: ReturningComposer, in session: AccountSession) {
        guard input.hasInput, session.ui.isLive else { return }
        let editor = firstMessageEditor(in: session)
        input.resumeFirstMessage(in: nil, account: session.surface.key, composer: editor)
        if let draft = editor.interruptedFirstDraft { keepUnaddressed(draft, in: session) }
    }

    func keepUnaddressed(_ draft: ComposerController.FirstDraft, in session: AccountSession) {
        guard session.ui.isLive else { return }
        let saved = NewMessagePresence.Draft(message: draft, recipients: [], unfinishedName: "")
        session.interruptedFirstMessages.append(saved)
        guard self.session === session else { return }
        if let shown = newMessage, shown.draftOwner === session, !shown.hasUnsavedFirstMessage,
            shown.pane.field.tokens.isEmpty, !shown.resolving {
            shown.pane.offerResume()
        } else if newMessage == nil {
            showToast(.resumeInNewMessage) { [weak self, weak session, id = saved.id] in
                guard let self, let session, self.session === session, session.drawsInWindow,
                    lockedSlots.state == .active, newMessage == nil, session.interruptedFirstMessages.last?.id == id else { return }
                showNewMessage(in: session)
                newMessage?.pane.resumePressed()
            }
        } else {
            showToast(.resumeInNewMessage)
        }
    }

    /// This field has no room, typing sink or draft key until the user chooses a destination.
    private func firstMessageEditor(in session: AccountSession) -> ComposerController {
        let model = ComposerModel(newConversationOf: session.surface.account.userId, capabilities: session.capabilities)
        return ComposerController(
            configuration: ComposerConfiguration(
                model: model, draftKey: nil, drafts: UnsavedDrafts(), suggestions: SlashCommandSuggestions(),
                typography: session.composerTypography(pointSize: textLayout.style.textSize.points), time: session.surface.time,
                presentation: parts.presentation))
    }

    private func offerUnaddressedDraft(in session: AccountSession) {
        guard let shown = newMessage, shown.unaddressed == nil, shown.pane.restriction == nil else { return }
        let draft = firstMessageEditor(in: session)
        let host = NewConversationHost(window: self)
        draft.host = host
        draft.window = window
        draft.prompts = pane
        draft.needsRecipient = { [weak editor = shown.pane] in editor?.focus() }
        let surface = ComposerSurfaceView(formatting: parts.formatting)
        surface.choose = pane.composerSurface.choose
        surface.bind(draft)
        newMessage?.unaddressed = (draft, host)
        shown.pane.showDraft(surface)
        if let previous = shown.transferring {
            newMessage?.transferring = nil
            draft.recoverFirstDraft(from: previous, restoring: previous.draftKey == nil ? nil : shown.originalDraft)
            newMessage?.originalDraft = nil
        }
    }

    /// The draft of the conversation with `people` (DESIGN 3.17.1). Only its confirmed first send
    /// creates the conversation or invites anyone.
    private func showNewConversation(with people: [UserId], in session: AccountSession) {
        guard let shown = newMessage else { return }
        let composer = firstMessageEditor(in: session)
        giveHeldText(to: composer, in: session)
        let starter = NewConversationStarter(window: self, session: session, people: people, draft: composer)
        let host = NewConversationHost(window: self)
        composer.starter = starter
        let subject = shown.pane.draftSubject(for: people)
        let line = people.count > 1 ? L10n.newMessageDraftLineGroup() : L10n.newMessageDraftLineOne()
        show(.newConversation(composer, starter, host, line: line), in: session)
        pane.composerSurface.show(subject: subject)
    }

    /// Use only the names of these recipients. A late lookup can change the chips while a send is pending.
    private static func recipientHeading(_ people: [UserId], tokens: [PersonToken]) -> CreatedConversationHeading {
        var labels: [UserId: String] = [:]
        for token in tokens {
            if let user = token.user { labels[user] = token.name }
        }
        let name = ListFormatter.localizedString(byJoining: people.map { labels[$0] ?? $0.rawValue })
        return CreatedConversationHeading(name: name, peer: people.count == 1 ? people.first : nil)
    }

    /// The first send from New Message's composer: the conversation with `people` is made now (or the one that came to
    /// exist meanwhile is used), with `message` as its first message, and the pane becomes it, `attachments` sent from its
    /// composer. Nothing was created before; when the server does not make it, the pane stays and the composer gets the
    /// text and the chips back with the reason.
    func startConversation(
        with people: [UserId], message: FirstMessage?, attachments: [ComposerAttachment], draft: ComposerController, in session: AccountSession
    ) async -> ConversationStart {
        guard isCurrentDraft(draft, in: session) else { return .cancelled }
        if let line = Self.startRestriction(of: session) {
            newMessage?.pane.restriction = line
            return .notStarted(line)
        }
        let room: RoomId
        let lookup = await session.surface.links.conversation(with: people)
        guard isCurrentDraft(draft, in: session) else { return .cancelled }
        switch lookup {
        case .unreadable:
            return .notStarted(RoomAdminCopy.failure(.storage))
        case .existing(let existing):
            if let message {
                do throws(CommandSubmitFailure) {
                    let send = SendRoomEventCommand(
                        room: existing, transaction: message.transaction, eventType: try FabricSync.ComposerContent.messageType(), content: message.content)
                    _ = try await session.surface.sends.submit(send, origin: .ui)
                } catch {
                    return .notRecorded(error)
                }
            }
            room = existing
        case .none:
            switch await create(with: people, message: message, in: session) {
            case .success(let created): room = created
            case .failure(let failure): return failure.end
            }
            if let message {
                // The creation queues the first message in its own step after the room is known; the sends pressed
                // meanwhile go after it, so they wait until it is queued.
                await firstMessageQueued(message, in: room, of: session)
            }
        }
        guard isCurrentDraft(draft, in: session) else {
            await finishInBackground(draft, attachments: attachments, room: room, in: session)
            return .started
        }
        let heading = Self.recipientHeading(people, tokens: newMessage?.pane.field.tokens ?? [])
        closeNewMessage(restoring: false)
        session.showCreatedRoom(room, direct: people.count == 1, heading: heading)
        parts.recording.record(.navigated(.room(session.surface.key, room)))
        if let composer = pane.composer {
            carry(draft, attachments: attachments, into: composer)
        }
        return .started
    }

    /// Whether this account and recipient draft still own the conversation pane.
    fileprivate func isCurrentDraft(_ draft: ComposerController, in session: AccountSession) -> Bool {
        self.session === session && session.drawsInWindow && newMessage?.resolving == false && newMessage?.composerUnder === draft
    }

    /// Creation outlived New Message. The confirmed first text is already queued. Route the remaining sends
    /// to their original account and room, without opening it or running commands against the current pane.
    private func finishInBackground(
        _ draft: ComposerController, attachments: [ComposerAttachment], room: RoomId, in session: AccountSession
    ) async {
        let surface = session.surface
        let key = TimelineKey(account: surface.key, room: room, thread: .main)
        if let live = pane.composer, live.draftKey == key {
            carry(draft, attachments: attachments, into: live)
            return
        }
        let waiting = draft.takeWaitingSends()
        func submit(_ files: [ComposerAttachment]) async {
            guard !files.isEmpty else { return }
            let planned = RoomPaneController.filesToSend(files).map { PlannedFileSend(file: $0, transaction: .generate()) }
            await recordFiles(planned, in: room, placement: .main, from: session) { _ in }
        }
        await submit(attachments)
        if !waiting.isEmpty {
            let model = ComposerModel(
                room: room, own: surface.account.userId, timeline: .main, sender: surface.sends,
                fallback: StoredThreadFallback(readers: surface.readers), capabilities: session.capabilities)
            for (index, send) in waiting.enumerated() {
                if !send.document.blocks.isEmpty {
                    guard case .sent = await model.send(send.document) else {
                        // Only the room's composer can ask about a command or resolve a failure.
                        draft.recoverQueuedText(RichDocument(blocks: []), waiting: Array(waiting[index...]))
                        break
                    }
                }
                await submit(send.attachments)
            }
        }
        if let draftKeeper { draft.keepFollowUp(for: key, in: draftKeeper) }
    }

    /// Carries what New Message's draft holds into `room`, the composer of the conversation it became, so nothing typed is
    /// lost (DESIGN.md 3.17.1): the first send's `attachments` and the sends pressed while the conversation was being
    /// created go in the order pressed, and the text still in the draft's box (with the cursor where it was) and its
    /// chips move into `room`'s box.
    private func carry(_ draft: ComposerController, attachments: [ComposerAttachment], into room: ComposerController) {
        var waiting: [QueuedComposerSend] = []
        if !attachments.isEmpty {
            waiting.append(QueuedComposerSend(document: RichDocument(blocks: []), attachments: attachments, mode: room.model.restingMode))
        }
        waiting += draft.takeWaitingSends()
        let leftover = draft.textView.document
        let selection = draft.textView.selectedRange()
        let chips = draft.attachments
        if !leftover.blocks.isEmpty {
            room.textView.setDocument(RichDocument(blocks: leftover.blocks + room.textView.document.blocks))
            if NSMaxRange(selection) <= (room.textView.string as NSString).length {
                room.textView.setSelectedRange(selection)
            }
        }
        if !chips.isEmpty {
            room.attach(chips, recordingUndo: false)
        }
        draft.textView.setDocument(RichDocument(blocks: []))
        room.sendWaiting(waiting)
    }

    /// Returns once `message`, the first message of `room`, a conversation just created, is queued in the account's store
    /// (its send's intent or its outgoing row exists); or once the store shows the account joined to `room`, which the
    /// server's sync brings even when the creation's step that queues the message failed, so the wait never outlasts
    /// the creation; or when the store cannot be read or the wait is cancelled.
    private func firstMessageQueued(_ message: FirstMessage, in room: RoomId, of session: AccountSession) async {
        let readers = session.surface.readers
        let subscription = session.surface.feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            let queued =
                (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                    if case .found = try OutgoingRows.record(of: message.transaction, in: snapshot) {
                        return true
                    }
                    if case .found = try IntentRecords.header(of: IntentID(message.send), in: snapshot) {
                        return true
                    }
                    guard case .interned(let nid) = try snapshot.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) else {
                        return false
                    }
                    return meta.ownMembership == .joined
                }.value) ?? true
            guard !queued, await wakeups.next() != nil else {
                return
            }
            _ = subscription.drain()
        }
    }

    /// Creates the conversation with `people`: one person's direct chat (encrypted, marked direct), or several people's
    /// private, encrypted group; `message` goes with the creation, so it is sent once the room exists.
    private func create(with people: [UserId], message: FirstMessage?, in session: AccountSession) async -> Result<RoomId, NewConversationFailure> {
        guard people.count > 1 else {
            guard let person = people.first else {
                return .failure(NewConversationFailure(.notStarted(RoomAdminCopy.failure(.storage))))
            }
            let intent: IntentID
            do {
                intent = try await session.actions.openDirectMessage(with: person, firstMessage: message)
            } catch {
                return .failure(NewConversationFailure(.notRecorded(error)))
            }
            switch await IntentFollower(readers: session.surface.readers, feed: session.surface.feed).createdRoom(of: intent) {
            case .created(let room): return .success(room)
            case .ended(.heldNoConnection): return .failure(NewConversationFailure(.notStarted(L10n.newConversationHeldNoConnection())))
            case .ended(let failure): return .failure(NewConversationFailure(.notStarted(RoomAdminCopy.failure(failure))))
            }
        }
        let spec = CreateRoomSpec(
            name: "", topic: nil, visibility: .privateRoom, encrypted: true, addressLocalPart: nil, invitees: people, isSpace: false, firstMessage: message)
        switch await session.surface.forms.creator.create(spec) {
        case .created(let room): return .success(room)
        case .failed(.heldNoConnection): return .failure(NewConversationFailure(.notStarted(L10n.newConversationHeldNoConnection())))
        case .failed(let failure): return .failure(NewConversationFailure(.notStarted(RoomAdminCopy.failure(failure))))
        case .refused(let refusal): return .failure(NewConversationFailure(.notStarted(RoomCopy.problem(.refused(refusal)))))
        }
    }

    /// Why `session`'s account cannot start a conversation now: the server reported it suspended (DESIGN 3.20.5), so a
    /// new conversation would only be refused; nil when nothing stops it.
    static func startRestriction(of session: AccountSession) -> String? {
        guard case .restricted(.suspended, _) = session.health.restriction else {
            return nil
        }
        return L10n.newMessageSuspendedLine(server: session.surface.account.userId.server.rawValue)
    }

    /// A message went out from the shown conversation's composer while the pane showed it: the pane becomes that
    /// conversation.
    private func newMessageSent() {
        guard let shown = newMessage, !shown.resolving, case .conversation(let room) = shown.body else {
            return
        }
        closeNewMessage(restoring: false)
        session?.acceptRecipient(room)
    }

    /// Takes the New Message pane down, if one shows. `restoring` (Escape) shows the conversation shown before it opened
    /// again; otherwise the card keeps what it shows now.
    func closeNewMessage(restoring: Bool, keepFirstDraft: Bool = false) {
        guard let shown = newMessage else {
            return
        }
        newMessage = nil
        if !restoring || keepFirstDraft, let owner = shown.draftOwner, owner.ui.isLive,
            let editor = shown.composerUnder ?? shown.unaddressed?.composer ?? shown.transferring,
            let draft = editor.interruptedFirstDraft
        {
            owner.interruptedFirstMessages.append(NewMessagePresence.Draft(
                message: draft, recipients: shown.pane.field.tokens, unfinishedName: shown.pane.field.text))
        }
        defer {
            refreshWindowTitle()
            refreshNavigation()
        }
        shown.combineDraft?.dismiss()
        if case .newConversation(_, let starter, _, _) = shown.body {
            starter.dismissConfirmation()
        }
        shown.list.selectionCovered = false
        shown.pane.picker.panel.releasePhotos()
        shown.pane.field.releasePhotos()
        shown.photos.releaseAll()
        pane.composer?.onSent = nil
        timeline.keepingReadingPlace(of: timeline.model) {
            conversationCard.slots.clear(.overlay)
            conversationCard.overlayReach = .belowHeader
            pane.setConversationCover(false)
            conversationCard.view.layoutSubtreeIfNeeded()
        }
        guard restoring, let session, session.surface.key == shown.account, session.drawsInWindow else {
            return
        }
        if case .thread(let entry) = shown.origin, !shown.returnsToResults {
            // A click on Cancel can leave the field editor detached. Route the next
            // keys to the original reply, even while its stored thread is loading.
            window?.makeFirstResponder(nil)
            showHistoryEntry(entry, direction: .back, resumingInput: true)
            return
        }
        if let previous = shown.previous {
            let place = shown.previousPlace
            let thread = place?.timeline.thread ?? .main
            if timeline.model?.key.room != previous || timeline.model?.key.thread != thread || pane.composer == nil {
                let anchor = place.flatMap { $0.pinned ? nil : $0.event }.map(TimelineAnchor.around) ?? .liveEnd
                session.show(previous, anchor: anchor, thread: thread, resuming: place, recordingVisit: false)
            }
        } else if session.shownRoom != nil || pane.newConversationComposer != nil {
            session.showNoRoom()
        }
        switch shown.origin {
        case .conversation(let tab):
            if tab != .messages { header.select(tab) }
        case .thread: break
        case .activity:
            if let entry = history.current, entry.activity != nil { restoreActivityLayout(for: entry) }
            else { showActivityView() }
        case .page(let page): restoreSidebarPage(page)
        }
        if shown.returnsToResults, stepSearch(.back) {
            if case .thread(let entry) = shown.origin { search?.returnFocus = .interruptedThread(entry) }
            return
        }
        guard case .conversation(.messages) = shown.origin, let previous = shown.previous else { return }
        if let first = shown.previousFocus?.view, let window, let root = window.contentView,
            first.isDescendant(of: root), !first.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(first) {
            return
        }
        if focus.focus(.mainComposer(previous)) == .focused {
            ReturningComposer.waitForDraft(in: pane.composer)
        }
    }

    /// Closes the New Message pane when the window moved on from where it stood: another account or conversation is
    /// shown, or the account is locked.
    func closeNewMessageIfMovedOn() {
        guard let shown = newMessage else {
            return
        }
        guard let session, session.surface.key == shown.account, session.shownRoom == shown.expected, lockedSlots.state == .active else {
            closeNewMessage(restoring: false)
            return
        }
    }
}

/// Why starting a new conversation stopped, as the composer hears it.
struct NewConversationFailure: Error {
    /// The answer to the composer.
    let end: ConversationStart

    /// A failure answering `end`.
    init(_ end: ConversationStart) {
        self.end = end
    }
}

/// New Message's starter: the window starts the conversation with the chosen people when the composer first sends.
@MainActor
final class NewConversationStarter: ConversationStarting {
    private weak var window: MainWindowController?
    private weak var session: AccountSession?
    /// The people chosen.
    private let people: [UserId]
    /// The composer that owns this destination and its pending sends.
    private weak var draft: ComposerController?
    /// The first send's confirmation, owned by this recipient selection.
    private var confirmation: ShownPrompt?

    init(window: MainWindowController, session: AccountSession, people: [UserId], draft: ComposerController) {
        self.window = window
        self.session = session
        self.people = people
        self.draft = draft
    }

    /// Keeps the draft intact until the sender confirms the conversation and its invitations.
    func confirmCreation(_ proceed: @escaping @MainActor () -> Void) {
        guard confirmation?.isShown != true, let window, let session, let draft, window.isCurrentDraft(draft, in: session) else { return }
        let title: String
        let detail: String
        if people.count == 1, let person = people.first {
            title = L10n.newMessageConfirmDirect()
            detail = L10n.newMessageConfirmInvites(recipients: person.rawValue)
        } else {
            title = L10n.newMessageConfirmGroup()
            detail = L10n.newMessageGroupAudience(count: people.count)
        }
        let question = Confirmation(
            message: title, detail: detail, confirmTitle: L10n.newMessageCreateAndSend(), defaultButton: .cancel,
            recipients: people.count > 1 ? people.map(\.rawValue) : [])
        confirmation = session.ui.confirm(question, on: window.window) { [weak self] answer in
            guard let self else { return }
            self.confirmation = nil
            guard answer == .confirmed, let window = self.window, let session = self.session, let draft = self.draft,
                  window.isCurrentDraft(draft, in: session) else { return }
            proceed()
        }
    }

    /// Closes the question when the user leaves the draft or changes its recipients.
    func dismissConfirmation() {
        confirmation?.dismiss()
        confirmation = nil
    }

    /// Starts the conversation; with the window or the account gone, nothing is started.
    func start(with message: FirstMessage?, attachments: [ComposerAttachment]) async -> ConversationStart {
        guard let window, let session, let draft else {
            return .notStarted(RoomAdminCopy.failure(.connection(.cancelled)))
        }
        return await window.startConversation(with: people, message: message, attachments: attachments, draft: draft, in: session)
    }
}

/// The host of New Message's composer before its conversation exists: there is no history to edit or reply to and no
/// room for a command, so it only moves focus, lays the card out again and explains what a guest may not do.
@MainActor
final class NewConversationHost: ComposerHost {
    private weak var window: MainWindowController?

    init(window: MainWindowController) {
        self.window = window
    }

    /// No own message exists yet.
    func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        .none
    }

    /// A room command has no room yet: nothing is done.
    func composer(_ composer: ComposerController, perform action: SlashAction) {}

    /// Escape with nothing to cancel: back to the To field.
    func composerReturnFocus(_ composer: ComposerController) {
        window?.newMessage?.pane.focus()
    }

    /// Tab and Shift-Tab move along the window's key-view loop.
    func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) {
        switch direction {
        case .forward: window?.window?.selectNextKeyView(nil)
        case .backward: window?.window?.selectPreviousKeyView(nil)
        }
    }

    /// Long pasted text sent as a file needs a conversation; it waits as a chip would not, so nothing is sent.
    func composer(_ composer: ComposerController, sendAsFile text: String) {}

    /// The chips changed: the composer grows or shrinks.
    func composerAttachmentsChanged(_ composer: ComposerController) {
        window?.pane.view.needsLayout = true
    }

    /// The first send hands its chips to the starter, never here.
    func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {}

    /// A guest reached for an upload: the window explains.
    func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        window?.explainNeedsFullAccount(action)
    }

    /// No message to edit yet.
    func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {}
}

/// The pictures of New Message's suggestions and chips: the one the server's directory named, else the one the
/// account's stored member events give the person (a room they share), through the account's avatar images.
@MainActor
final class SuggestionPhotoSource: SuggestionPhotos {
    /// The account's avatar source also supplies local member addresses.
    private let images: any RoomAvatarImages
    /// The last token's number.
    private var last = 0
    /// The current picture observations, indexed by the field's tokens.
    private var pictures: [SuggestionPhotoToken: PersonPicture] = [:]

    /// Pictures and local member reads from the account source.
    init(images: any RoomAvatarImages) {
        self.images = images
    }

    /// Binds a known address or looks it up in the account's local member records.
    func subscribe(_ user: UserId, known: MxcUri?, pixels: Int, deliver: @escaping (CGImage) -> Void) -> SuggestionPhotoToken {
        last += 1
        let token = SuggestionPhotoToken(last)
        let picture = PersonPicture()
        pictures[token] = picture
        picture.changed = { state in
            if let image = state.pixels {
                deliver(image)
            }
        }
        picture.observe(user, photo: known, from: images, pixels: pixels)
        return token
    }

    /// Releases this field request, including its local address read.
    func release(_ token: SuggestionPhotoToken) {
        pictures.removeValue(forKey: token)?.cancel()
    }

    /// Releases all the field's picture observations.
    func releaseAll() {
        for picture in pictures.values {
            picture.cancel()
        }
        pictures.removeAll()
    }
}
