internal import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricUI

/// The links atop the Home list (DESIGN.md 3.4.3), Slack's sidebar links to its account pages: each opens its page in
/// the conversation card, and the list marks the link of the page that shows.
extension MainWindowController {
    /// The links the Home list shows, in Slack's order.
    static let sidebarLinks: [SidebarLink] = [.threads, .directories]

    /// Opens `link`'s page: Threads shows the threads the account took part in, Directories the account's public
    /// directory, as File › Browse Public Rooms does.
    func openSidebarLink(_ link: SidebarLink) {
        switch link {
        case .threads: presentThreadsPage()
        case .directories: presentDirectory()
        case .draftsAndSent: break
        }
    }

    /// Shows the Threads page, or puts the keyboard in it while it shows: every thread the account took part in, across
    /// its conversations, as Slack's Threads view lists them. A card's message opens its thread at that message, and its
    /// More line the thread, in the thread's conversation, leaving the page; its time goes to the message in the
    /// conversation. A card's reply box replies in its thread from the page, which reads the thread up to the reply.
    func presentThreadsPage() {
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
            now: { [time = parts.time] in time.mac.now() })
        let threads = ThreadListViewController(
            scheduler: scheduler, locale: parts.locale, rows: services, clock: parts.time.continuous, formatting: parts.formatting
        ) { [weak self] root in
            self?.openThreadFromPage(root, at: nil)
        }
        threads.copyLink = { [weak self, weak threads] root in
            guard let self, let room = threads?.room(of: root) else { return }
            pane.copyLink(to: root, in: room)
        }
        threads.makeReplyComposer = { [weak session, weak threads] root in
            guard let session, let room = threads?.room(of: root) else { return nil }
            return session.makeThread(root: root, in: room)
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
            showPinnedMessage(event, in: room, of: account)
        }
        threads.show(
            ThreadListModel(
                scope: .participated, own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: account),
                reader: surface.readers, feed: surface.feed, scheduler: scheduler,
                formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale), history: nil, events: surface.events,
                clock: parts.time.continuous, cardReplies: ThreadListViewController.cardReplies))
        mountRoomBrowser(.threads(ThreadsPageController(threads: threads)), in: session)
    }

    /// Opens the thread of `root` from a card of the Threads page, at `event` when a message of the card was clicked, in
    /// the thread's conversation: the page gives way, as any navigation makes it.
    private func openThreadFromPage(_ root: EventId, at event: EventId?) {
        guard let session, let threads = threadsPage?.threads, let room = threads.room(of: root) else { return }
        let conversation = TimelineKey(account: session.surface.key, room: room, thread: .main)
        threads.letGoOfReply(for: root)
        _ = startNavigation()
        if let event {
            openThreadEvent(event, root: root, in: conversation)
        } else {
            openThread(root, in: conversation)
        }
    }
}
