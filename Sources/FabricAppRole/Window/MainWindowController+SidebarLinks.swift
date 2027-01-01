internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricE2EE
internal import FabricMedia
internal import FabricPresentation
internal import FabricRichText
internal import FabricStrings
internal import FabricSync
internal import FabricUI

/// The links atop the Home list (DESIGN.md 3.4.3), Slack's sidebar links to its account pages: each opens its page in
/// the conversation card, and the list marks the link of the page that shows.
extension MainWindowController {
    /// The links the Home list shows, in Slack's order.
    static let sidebarLinks: [SidebarLink] = [.threads, .draftsAndSent, .directories]

    /// Opens `link`'s page: Threads shows the threads the account took part in, Drafts & sent its unsent drafts and sent
    /// messages, Directories the account's public directory, as File › Browse Public Rooms does.
    func openSidebarLink(_ link: SidebarLink) {
        switch link {
        case .threads: presentThreadsPage()
        case .directories: presentDirectory()
        case .draftsAndSent: presentDraftsPage()
        }
    }

    /// Shows the Threads page, or puts the keyboard in it while it shows: every thread the account took part in, across
    /// its conversations, as Slack's Threads view lists them. A card's message opens its thread at that message, and its
    /// More line the thread, in the thread's conversation, leaving the page; its time goes to the message in the
    /// conversation. A card's reply box replies in its thread from the page, which reads the thread up to the reply.
    func presentThreadsPage(restoring place: ThreadsPagePlace? = nil) {
        guard let session, session.drawsInWindow else { return }
        if let threadsPage {
            threadsPage.focus()
            return
        }
        let surface = session.surface
        let account = surface.key
        let services = ThreadsTabRowServices(
            account: account, textLayout: textLayout, people: TimelinePeoplePhotos(source: peoplePhotos),
            room: { [weak self] root in self?.threadsPage?.threads.room(of: root) }, title: { "" },
            now: { [time = parts.time] in time.mac.now() }, media: TimelineMediaInterest(source: mediaInterest))
        let threads = ThreadListViewController(
            scheduler: scheduler, locale: parts.locale, rows: services, clock: parts.time.continuous, formatting: parts.formatting
        ) { [weak self] root in
            self?.openThreadFromPage(root, at: nil)
        }
        configureThreadRows(in: threads, session: session)
        threads.openLink = { [weak self] target, timeline in self?.pane.open(target, in: timeline) }
        threads.copyLink = { [weak self, weak threads] root in
            guard let self, let room = threads?.room(of: root) else { return }
            pane.copyLink(to: root, in: room)
        }
        threads.makeReplyComposer = { [weak session, weak threads] root, handles in
            guard let session, let room = threads?.room(of: root) else { return nil }
            return session.makeThread(root: root, in: room, mentionHandles: handles)
        }
        threads.replied = { [weak self, weak threads] root, event in
            guard let self, let room = threads?.room(of: root) else { return }
            markThreadReadAfterCardReply(root, at: event, in: room)
        }
        threads.openThreadAt = { [weak self] root, event in
            self?.openThreadFromPage(root, at: event)
        }
        threads.goToMessage = { [weak self, weak threads] event in
            guard let self, let room = threads?.room(ofCardShowing: event) else { return }
            showPinnedMessage(event, in: room, of: account, fromPage: threadsPage)
        }
        threads.act = { [weak self, weak threads] action, item, root, anchor in
            guard let self, let room = threads?.room(of: root) else { return }
            actOnCardMessage(action, item, anchor: anchor, in: TimelineKey(account: account, room: room, thread: .main))
        }
        threads.performRowAction = { [weak self, weak threads] action, item, root in
            guard let self, let room = threads?.room(of: root) else { return }
            actOnCardMessage(action, item, anchor: nil, root: root, in: TimelineKey(account: account, room: room, thread: .main))
        }
        threads.repliesNotificationItem = { [weak self, weak threads] root in
            guard let room = threads?.room(of: root) else { return nil }
            return await self?.repliesNotificationItem(root: root, in: TimelineKey(account: account, room: room, thread: .main))
        }
        threads.show(
            ThreadListModel(
                scope: .participated, own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: account),
                reader: surface.readers, feed: surface.feed, scheduler: scheduler,
                formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale), history: nil, events: surface.events,
                clock: parts.time.continuous, cardReplies: ThreadListViewController.cardReplies, expandedReplies: place?.expanded ?? [:]))
        threads.returningTo = place
        mountRoomBrowser(.threads(ThreadsPageController(threads: threads)), in: session)
    }

    /// Opens the thread of `root` from a card of the Threads page, at `event` when a message of the card was clicked, in
    /// the thread's conversation: the page gives way, as any navigation makes it.
    private func openThreadFromPage(_ root: EventId, at event: EventId?) {
        guard let session, let page = threadsPage, let room = page.threads.room(of: root) else { return }
        let conversation = TimelineKey(account: session.surface.key, room: room, thread: .main)
        openPageThread(root, at: event, in: conversation, from: page)
    }

    /// Shows the Drafts & sent page, or puts the keyboard in it while it shows: the account's unsent drafts and the
    /// messages it sent, as Slack's Drafts & sent view lists them. A draft opens its conversation or thread with the draft
    /// in the message box; a sent message opens at the message, in its thread for a reply; the page gives way.
    func presentDraftsPage(restoring place: DraftsPagePlace? = nil, selecting tab: DraftsPageController.Tab? = nil) {
        guard let session, session.drawsInWindow, let keeper = draftKeeper else { return }
        if let draftsPage {
            if let tab, tab != draftsPage.tab { draftsPage.show(tab) }
            draftsPage.focus()
            return
        }
        pane.composer?.keepDraftNow()
        let surface = session.surface
        let account = surface.key
        let formatter = TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale)
        let own = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: account)
        let sent: SentMessagesModel
        if let previous = session.heldSent, previous.requestedRows == (place?.sentRows ?? PageRows(clamping: SentMessagesModel.pageRows)) {
            previous.reopen()
            sent = previous
        } else {
            sent = SentMessagesModel(
                own: own, reader: surface.readers, feed: surface.feed,
                scheduler: scheduler, formatter: formatter, restoringRows: place?.sentRows)
        }
        session.heldSent = nil
        let today = ClockTranscriptDay(clock: parts.echoClock)
        let sources = DraftsPageController.Sources(
            own: own, capabilities: session.capabilities, drafts: keeper, sent: sent, reader: surface.readers, feed: surface.feed,
            people: peoplePhotos, formatter: formatter, today: { today.today() }, tasks: tasks, textLayout: textLayout,
            rooms: { [weak session] in session?.list.displayed ?? [] })
        let actions = DraftsPageController.Actions(
            openDraft: { [weak self] draft, index in
                self?.openDraft(draft.key, choice: .draftCard(draft, offset: index))
            },
            reviewDraft: { [weak self] draft, name, standing in self?.reviewDraft(draft, in: name, standing: standing) },
            openSent: { [weak self] message in self?.openSentFromPage(message) },
            newMessage: { [weak self] in
                guard let self, let session = self.session else { return }
                showNewMessage(in: session)
            },
            sendDraft: { [weak self] draft in self?.sendDraftFromPage(draft) },
            discarded: { [weak self] draft, offsets in self?.pane.composer?.discardIfShowing(draft, offsets: offsets) },
            confirmDelete: { [weak self, weak session] question, confirmed in
                guard let self, let session, self.session === session else { return nil }
                return session.ui.confirm(question, on: window) { answer in
                    if case .confirmed = answer { confirmed() }
                }
            })
        let page = DraftsPageController(sources: sources, actions: actions)
        if let place { page.restore(place) }
        else if tab == .sent { page.restore(DraftsPagePlace(showingSent: true)) }
        mountRoomBrowser(.drafts(page), in: session)
    }

    /// An account-owned, local copy of unsent work. No composer, file access, room join or typing signals.
    private func reviewDraft(_ draft: DraftListing, in name: String, standing: RoomStanding) {
        guard let session, session.surface.key == draft.key.account else { return }
        let title = L10n.draftsPageReviewTitle(room: UserText(name))
        let text = DraftsPageController.copyText(of: draft)
        let files = draft.fileNames.joined(separator: "\n")
        let controls = FormKit.column([], spacing: 8)
        func add(_ body: String, named label: String, font: NSFont, height: CGFloat) -> NSView? {
            let box = ReferenceTextView(
                text: body, title: label, font: font, size: CGSize(width: 432, height: height), inset: NSSize(width: 10, height: 8), jsonBreaks: false)
            box.translatesAutoresizingMaskIntoConstraints = false
            controls.addArrangedSubview(box)
            box.heightAnchor.constraint(equalToConstant: height).isActive = true
            box.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true
            box.drawsBackground = true
            box.backgroundColor = FabricColor.color(.threadsField)
            return box.documentView
        }
        var first: NSView?
        if !text.isEmpty {
            let measured = (text as NSString).boundingRect(
                with: NSSize(width: 400, height: 184), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: FormKit.bodyFont])
            let height = min(190, max(56, measured.height.rounded(.up) + 22))
            first = add(text, named: L10n.draftsPageReview(), font: FormKit.bodyFont, height: height)
        }
        if !files.isEmpty {
            let heading = "\(L10n.searchTabFiles()) (\(draft.fileNames.count))"
            controls.addArrangedSubview(FormKit.label(heading, font: FormKit.fieldLabelFont, ink: .bodyText))
            let height: CGFloat = 18 + CGFloat(min(draft.fileNames.count, 3)) * 18
            let list = add(files, named: heading, font: FormKit.metaFont, height: height)
            if first == nil { first = list }
        }
        let offerConversation: Bool = switch standing {
        case .left(_, .none): false
        case .left, .notJoined, .invited, .encryptionChangeFailed, .replaced: true
        default: false
        }
        if offerConversation {
            let open = FormKit.button(L10n.draftsPageViewRoom(), style: .plain, ink: .link)
            open.target = self
            open.action = #selector(viewDraftConversation)
            controls.addArrangedSubview(open)
        }
        let detail: String = switch standing {
        case .left, .notJoined, .invited: L10n.draftsPageReviewExplanation()
        default: L10n.draftsPageUnavailable()
        }
        let copy = text.isEmpty ? L10n.draftsPageCopyNames() : L10n.draftsPageCopyText()
        let question = PromptQuestion(
            title: title, detail: detail, confirm: copy, cancel: L10n.draftsPageDone(),
            defaultButton: .cancel, reach: .onlyHere)
        let sheet = PromptSheet(question: question, control: controls, focus: first)
        sheet.onEnd = { [weak self, weak sheet] answer in
            guard let self, let sheet, self.form?.window.contentViewController === sheet else { return }
            if answer == .alertFirstButtonReturn {
                self.pane.pasteboard.clearContents()
                self.pane.pasteboard.setString(text.isEmpty ? files : text, forType: .string)
            }
            self.closeForm()
        }
        present(.reviewDraft(draft.key.room), in: session.ui, controller: sheet)
    }

    /// This opens the conversation's normal join or recovery choices. It never joins by itself.
    @objc private func viewDraftConversation() {
        guard case .reviewDraft(let room) = form?.kind, let session, session.surface.key == form?.account else { return }
        closeForm()
        openDraft(TimelineKey(account: session.surface.key, room: room, thread: .main))
    }

    /// One pencil can stand for a conversation, a thread, or several separate messages.
    /// Only resume directly when the writer has made an unambiguous choice.
    func resumeSidebarDraft(in room: RoomId, session: AccountSession) {
        guard self.session === session, session.drawsInWindow, lockedSlots.state == .active,
              session.list.draftRooms.contains(room) else { return }
        let matches = session.draftCounts.filter { $0.key.room == room }
        if matches.count == 1, let (key, count) = matches.first, count == 1 {
            openDraft(key, fromSidebar: true)
            return
        }
        // Read excerpts only on an explicit request. Never put draft text on a
        // hover or announce other rooms' drafts when reading the sidebar.
        guard let keeper = draftKeeper, let index = session.list.row(of: room),
              let row = session.list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView else { return }
        let ticket = navigationTicket
        tasks.spawn { [weak self, weak session, weak row] in
            guard let session, let drafts = try? await keeper.drafts(of: session.surface.key),
                  let self, let row, row.item?.id == room, row.item?.standing == .member,
                  !row.isHiddenOrHasHiddenAncestor, self.session === session, session.drawsInWindow,
                  isLatestNavigation(ticket), lockedSlots.state == .active, MenuCard.showing(in: window) == nil else { return }
            let menu = NSMenu()
            // Main messages stay first even just after editing a thread reply.
            let choices = drafts.filter { $0.key.room == room }.sorted { $0.key.thread == .main && $1.key.thread != .main }
            for draft in choices {
                for offset in 0...draft.earlierCount {
                    guard let note = keeper.message(offset, in: draft) else { continue }
                    let text = ComposerReplyPreview.excerpt(note.document, files: note.fileNames)
                    let words = note.poll == nil ? text.revealForDisplay() : L10n.previewPoll(question: text)
                    let preview = words.isEmpty ? L10n.draftsPageEditDraft() : words
                    let title = draft.key.thread == .main ? preview : L10n.searchIsThread() + " · " + preview
                    menu.addItem(DetailsMenuItem(title: title) { [weak self, weak session] in
                        guard let self, let session, self.session === session, session.drawsInWindow,
                              isLatestNavigation(ticket), lockedSlots.state == .active, session.draftCounts[draft.key] != nil else { return }
                        openDraft(draft.key, fromSidebar: true, choice: .draftCard(draft, offset: offset))
                    })
                }
            }
            MenuCard.show(menu, from: row, placement: .besideAvatar)
        }
    }

    /// A pencil and a draft card resume the same editor. Only the card belongs
    /// to a particular Drafts & sent visit that can be restored with Back.
    private func openDraft(_ key: TimelineKey, fromSidebar: Bool = false, choice: ReturningComposer.Intent = .resume) {
        guard let session, session.surface.key == key.account else { return }
        let page = fromSidebar ? nil : draftsPage
        switch key.thread {
        case .main:
            openPickedRoom(key.room, in: session, resumeDraft: true, fromPage: page, choice: choice)
        case .thread(let root):
            let conversation = TimelineKey(account: key.account, room: key.room, thread: .main)
            let source: NSViewController = page ?? session.list
            openPageThread(root, at: nil, in: conversation, from: source)
        }
    }

    /// Send on a Drafts & sent card: `document`, the draft of `key`, goes as its conversation's message box would send it
    /// while the page stays, and the draft is deleted once the send is recorded. A draft the box would not send as it
    /// stands (a room command, an unknown command, a refused or failed send) opens in its conversation instead, where
    /// the box says why.
    private func sendDraftFromPage(_ draft: DraftListing) {
        let key = draft.key
        let document = draft.document
        guard let session, session.surface.key == key.account, let keeper = draftKeeper else { return }
        let surface = session.surface
        let live = pane.composer.flatMap { $0.draftKey == key ? $0 : nil }
        if draft.poll != nil || live?.pollDraft != nil || draft.attachments.contains(where: \.needsFile) {
            openDraft(key)
            return
        }
        if let files = draft.files {
            guard session.capabilities.offers(.sendAttachment) else {
                openDraft(key)
                return
            }
            // Check before even reading sizes. A file may have disappeared,
            // and its reminder belongs in the editor with the rest of the draft.
            if let live {
                guard live.requireCurrentFiles() else {
                    openDraft(key)
                    return
                }
            } else if let checked = ComposerAttachment.markingChanges(in: files.items) {
                keeper.keepFiles(checked, for: key)
                openDraft(key)
                return
            }
            let limit = surface.media.uploadLimit
            for item in files.items {
                let chip = ComposerChipContent(attachment: item, size: pane.composerSurface.fileSize)
                guard let bytes = chip.bytes else {
                    session.ui.inform(chip.name + ": " + AppCopy.fileNotSent(.unreadable), on: window)
                    return
                }
                if let limit, bytes > limit {
                    openDraft(key)
                    return
                }
            }
        }
        // This room's actual box is still mounted behind the page. Sending it through
        // a second model leaves the sent words and chips waiting for another Return.
        if let live {
            guard live.textView.document == document, live.attachments == draft.attachments, live.model.mode == live.model.restingMode else {
                openDraft(key)
                return
            }
            live.send()
            if live.attachments.contains(where: \.needsFile) { openDraft(key) }
            return
        }
        let model = ComposerModel(
            room: key.room, own: surface.account.userId, timeline: key.thread, sender: surface.sends,
            fallback: StoredThreadFallback(readers: surface.readers), names: mentionNames, capabilities: session.capabilities)
        if let files = draft.files {
            let planned = RoomPaneController.filesToSend(files.items).map { PlannedFileSend(file: $0, transaction: .generate()) }
            keeper.keepFiles([], for: key)
            sendFiles(planned, in: key.room, placement: model.placement) { _ in }
            if document.blocks.isEmpty {
                keeper.hold(.empty, position: nil, for: key, retryingOn: surface.time)
                return
            }
        }
        model.beforeSubmitting = { transaction in
            try? await keeper.markSending(document, position: DraftEditingPosition.including(draft.fileNames), as: transaction, for: key)
        }
        session.ui.spawn { [weak self] _ in
            let outcome = await model.send(document)
            if case .sent = outcome {
                try? await keeper.delete(key)
                return
            }
            self?.openDraft(key)
        }
    }

    /// Opens `message` of the Drafts & sent page in its conversation, in its thread for a reply.
    private func openSentFromPage(_ message: SentMessage) {
        guard let session else { return }
        let account = session.surface.key
        if let root = message.root, let page = draftsPage {
            openPageThread(root, at: message.id, in: TimelineKey(account: account, room: message.room, thread: .main), from: page)
        } else {
            openPickedRoom(message.room, in: session, at: message.id, fromPage: draftsPage)
        }
    }
}
