internal import AppKit
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricAccount
internal import FabricSync
internal import FabricPresentation
package import FabricUI

/// The editor and list belong to the account; only the page currently mounted belongs to the window.
struct RoomBrowserPresence {
    /// The account whose content the browser is covering.
    let session: AccountSession
    /// The keyboard target to restore when the browser closes.
    let previousFocus: WeakView?
    /// The previously focused copy of a conversation in the sidebar.
    let previousSection: SidebarSectionID?
    /// Whether closing a preview reopens the directory.
    let returnToDirectory: Bool
    /// The only browser controller mounted in the card.
    let page: Page

    /// The types of page the conversation card can show while browsing rooms.
    enum Page {
        /// The account's public directory.
        case directory(DirectoryPageController)
        /// A read-only look at an unjoined room.
        case preview(RoomPreviewPageController)
        /// A space's conversations (Browse Conversations, 3.16.3).
        case space(SpaceBrowserPageController)
        /// The threads the account took part in (the Home list's Threads link, 3.4.3).
        case threads(ThreadsPageController)
        /// The account's unsent drafts and sent messages (the Home list's Drafts & sent link, 3.4.3).
        case drafts(DraftsPageController)

        /// Whether the page is a destination of its own, which Escape does not leave and Back never returns to a directory from.
        var isDestination: Bool {
            switch self {
            case .threads, .drafts: true
            case .directory, .preview, .space: false
            }
        }
    }

    /// Whether the directory is the destination shown, which the Home list's Directories link marks.
    var fromDirectory: Bool {
        if case .directory = page { return true }
        return returnToDirectory
    }

    /// The Home list's link whose page this is, which the link marks as the current one while it shows.
    var link: SidebarLink? {
        if case .threads = page { return .threads }
        if case .drafts = page { return .draftsAndSent }
        return fromDirectory ? .directories : nil
    }
}

extension MainWindowController {
    /// The mounted directory, while it is the active page.
    package var directoryPage: DirectoryPageController? {
        if case .directory(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted preview, while it is the active page.
    package var roomPreviewPage: RoomPreviewPageController? {
        if case .preview(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted space browser, while it is the active page.
    package var spaceBrowserPage: SpaceBrowserPageController? {
        if case .space(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted Threads page, while it is the active page.
    package var threadsPage: ThreadsPageController? {
        if case .threads(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted Drafts & sent page, while it is the active page.
    package var draftsPage: DraftsPageController? {
        if case .drafts(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// File and the rail's Browse command both reveal the account's retained directory.
    func presentDirectory() {
        guard let session, session.drawsInWindow else { return }
        if directoryPage != nil {
            directoryPage?.focus()
            return
        }
        let page: DirectoryPageController
        if let retained = session.directoryPage {
            page = retained
        } else {
            let model = DirectoryModel(
                directory: session.surface.forms.rooms(access: session.capabilities.current.tokenAccess),
                capabilities: session.capabilities, time: parts.time)
            let account = session.surface.key
            page = DirectoryPageController(model: model, server: session.surface.account.userId.server.rawValue, presentation: parts.presentation)
            page.openRoom = { [weak self, weak page] link in
                guard let self, let page, directoryPage === page else { return }
                openLink(link, of: account, keepingRoomBrowser: true)
            }
            page.openPreview = mayPreview(in: session) ? { [weak self, weak session, weak page] room in
                guard let self, let session, let page, directoryPage === page else { return }
                let via = page.model.state.query?.server.map { [$0] } ?? []
                presentRoomPreview(.room(room.id), via: via, in: session, listed: room)
            } : nil
            if let upgrades = processParts?.guestUpgrades, upgrades.isFilled {
                page.createAccount = { [weak self] in
                    self?.closeRoomBrowser(restoringFocus: true)
                    upgrades.present(for: account)
                }
            }
            page.close = { [weak self] in self?.leaveRoomBrowserPage() }
            page.previewsUnjoinedRows = true
            session.directoryPage = page
        }
        mountRoomBrowser(.directory(page), in: session)
    }

    /// Replaces the conversation card’s overlay while leaving the sidebar interactive.
    func mountRoomBrowser(_ page: RoomBrowserPresence.Page, in session: AccountSession) {
        guard self.session === session, session.drawsInWindow else { return }
        let before = roomBrowser
        let sectionBefore = before?.previousSection ?? session.list.selectedSection
        let focusBefore = before?.previousFocus ?? (window?.firstResponder as? NSView).map(WeakView.init)
        if before == nil {
            _ = startNavigation()
            closeSearch()
            closeNewMessage(restoring: false)
            closeDetailsOrRightCard()
            if split.isRightCardShown { closeRightCard() }
            liftPaneCurtain()
            session.composing.releaseAll()
        }
        directoryPage?.keepFieldEdits()
        roomPreviewPage?.model.close()
        threadsPage?.threads.letGoOfReply()
        // The Threads and Drafts & sent pages are destinations: Back from one never returns to a directory shown before it.
        let returnToDirectory = before?.fromDirectory == true && !page.isDestination
        roomBrowser = RoomBrowserPresence(
            session: session, previousFocus: focusBefore, previousSection: sectionBefore, returnToDirectory: returnToDirectory, page: page)
        session.list.select(nil)
        session.list.currentLink = roomBrowser?.link
        pane.setConversationCover(true)
        conversationCard.overlayReach = .inPlaceOfHeader(0)
        switch page {
        case .directory(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .preview(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .space(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .threads(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .drafts(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        }
    }

    /// Escape and Back cancel a space's Join All question first, and return a result preview (or a space browser opened
    /// over the directory) to its directory. Closing the directory reveals the conversation.
    @discardableResult
    func leaveRoomBrowserPage() -> Bool {
        guard let roomBrowser else { return false }
        if let space = spaceBrowserPage, space.question != nil {
            space.model.cancelJoinAll()
            return true
        }
        if directoryPage == nil, roomBrowser.returnToDirectory {
            presentDirectory()
        } else {
            closeRoomBrowser(restoringFocus: true)
            _ = startNavigation()
            dropLinkSheets()
        }
        return true
    }

    /// Unmounts the browser and reveals the conversation without reopening it.
    func closeRoomBrowser(restoringFocus: Bool = false) {
        guard let browser = roomBrowser else { return }
        directoryPage?.keepFieldEdits()
        roomPreviewPage?.model.close()
        threadsPage?.threads.letGoOfReply()
        roomBrowser = nil
        conversationCard.slots.clear(.overlay)
        conversationCard.overlayReach = .belowHeader
        pane.setConversationCover(false)
        browser.session.list.currentLink = nil
        if browser.session.list.selectedRoom == nil {
            browser.session.list.select(browser.session.shownRoom ?? browser.session.keptSelection, in: browser.previousSection)
        }
        if restoringFocus {
            if let view = browser.previousFocus?.view, let window, let content = window.contentView,
               view.isDescendant(of: content), window.makeFirstResponder(view) {
                return
            }
            focus.focus(.roomList)
        }
    }
}
