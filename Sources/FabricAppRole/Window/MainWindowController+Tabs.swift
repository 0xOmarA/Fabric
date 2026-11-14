internal import AppKit
internal import FabricCore
internal import FabricE2EE
internal import FabricPresentation
internal import FabricSync
package import FabricUI

/// The conversation header's tabs (DESIGN.md 3.7.3, C35): Messages shows the transcript and the composer, Threads the
/// room's threads list in their place (C54's Threads list), Pins its pinned messages (3.13.7), and Files its photos,
/// videos and documents (3.13.8). Choosing another conversation, or opening one from a link, a search result or a
/// notification, shows its Messages tab. View › Threads chooses the Threads tab as a click on it does.
extension MainWindowController {
    /// The tabs whose content the window shows: Messages, Threads and Files. Pins is left out until its list is
    /// connected, so the header never shows a tab that only changes its highlight.
    static let servedTabs: Set<HeaderTab> = [.messages, .threads, .files]

    /// Gives the header's tabs their action and the tabs the window serves.
    func configureTabs() {
        header.servedTabs = Self.servedTabs
        header.onTab = { [weak self] tab in
            self?.showTab(tab)
        }
    }

    /// The tab the conversation card shows.
    package var shownTab: HeaderTab {
        header.selectedTab
    }

    /// The Files tab while it shows (tests and the acceptance checks read it).
    package var filesTab: FilesTabViewController? {
        pane.tabContent as? FilesTabViewController
    }

    /// The Threads tab's list while it shows (tests and the acceptance checks read it).
    package var threadsTab: ThreadListViewController? {
        pane.tabContent as? ThreadListViewController
    }

    /// Whether the header offers its tabs beyond Messages for the shown conversation: a joined or held conversation
    /// whose header is up (3.7.4), with the account not locked.
    var offersConversationTabs: Bool {
        guard let room = session?.shownRoom, lockedSlots.state == .active, let content = header.content else {
            return false
        }
        return content.conversation == room.rawValue && header.shows(.threads)
    }

    /// Chooses `tab` in the header, which shows its content (View › Threads).
    func chooseTab(_ tab: HeaderTab) {
        header.select(tab)
    }

    /// Shows the content of `tab`, which the header has just selected. Each tab is its own case, so a tab's content is
    /// connected without touching another's.
    private func showTab(_ tab: HeaderTab) {
        switch tab {
        case .messages:
            pane.showTabContent(nil)
        case .threads:
            showThreadsTab()
        case .pins:
            // Not served yet (`servedTabs`): the header never selects it.
            pane.showTabContent(nil)
        case .files:
            showFilesTab()
        }
    }

    /// Shows the Messages tab again: another conversation, or a destination in the same one, is shown (3.7.3).
    func showMessagesTab() {
        guard header.selectedTab != .messages || pane.tabContent != nil else {
            return
        }
        header.select(.messages)
    }

    /// The Threads tab: the shown room's threads, most recently active first, the server's thread list fetched through
    /// the lease for what the store does not hold; choosing one opens it in the thread card beside the list (C54).
    private func showThreadsTab() {
        guard let session, let room = session.shownRoom else {
            return
        }
        if let shown = threadsTab, shown.model?.room == room {
            return
        }
        let conversation = TimelineKey(account: session.surface.key, room: room, thread: .main)
        let threads = ThreadListViewController(scheduler: scheduler, locale: parts.locale) { [weak self] root in
            self?.openThread(root, in: conversation)
        }
        threads.show(
            ThreadListModel(
                room: room,
                own: OwnDevice(user: session.surface.account.userId, device: session.surface.account.deviceId, account: session.surface.key),
                reader: session.surface.readers, feed: session.surface.feed,
                scheduler: scheduler, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale), history: session.surface.threads,
                events: session.surface.events))
        pane.showTabContent(threads)
    }

    /// The Files tab (DESIGN.md 3.13.8): the shown room's photos, videos and documents from the gallery query, opened
    /// in Quick Look over the tab's items through the path a message's photo group takes. Showing it reads the store
    /// and asks for history; the timeline is set aside meanwhile, so no read receipt goes out for the messages its files
    /// came from.
    private func showFilesTab() {
        guard let session, let room = session.shownRoom else {
            return
        }
        if let shown = filesTab, shown.model.room == room {
            return
        }
        let surface = session.surface
        let account = surface.key
        let formatter = TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale)
        let context = GalleryContext(
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: account), reader: surface.readers, feed: surface.feed,
            scheduler: scheduler, pagination: surface.pagination, eviction: surface.media.repository, formatter: formatter)
        let reach = ForwardReachModel(own: surface.account.userId, reader: surface.readers, feed: surface.feed, scheduler: scheduler)
        let actions = FilesTabActions(
            open: { [weak self] entries, index in self?.openQuickLook(entries, at: index, account: account) },
            save: { [weak self] entry in self?.saveMedia(entry, account: account) },
            forward: { [weak self] entry in self?.forwardEvent(entry.id, in: TimelineKey(account: account, room: room, thread: .main)) },
            show: { [weak self] entry in self?.showEvent(entry.id, in: room, of: account, thread: .main) },
            copyImage: { [weak self] entry in self?.copyImage(entry, account: account) },
            canForward: { reach.current != .unreachable })
        let files = FilesTabViewController(
            model: GalleryModel(context: context, room: room, filter: .photosAndVideos), files: surface.media.repository, limit: downloadLimit,
            formatter: formatter, clock: parts.clock, actions: actions)
        pane.showTabContent(files)
    }
}
