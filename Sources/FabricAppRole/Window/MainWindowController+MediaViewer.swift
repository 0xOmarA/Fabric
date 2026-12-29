internal import AppKit
internal import FabricAPI
internal import FabricComponents
package import FabricCore
internal import FabricE2EE
internal import FabricMedia
package import FabricPresentation
internal import FabricRichText
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricVoIP

/// Images and video open in Fabric's own media viewer inside the main window (DESIGN.md C71, the owner's order of
/// 2026-11-16): never Quick Look and never a window of their own, from a message (the conversation and the thread
/// card), the Files tab and search's files. The viewer opens at once with the picture the row or tile draws, asks the
/// account's media for the original at the person's priority, pages through the conversation's pictures as the room's
/// gallery reads them (older pictures fetched as the gallery goes back through history), and closes back onto the
/// view it came from.
extension MainWindowController {
    /// Opens `item` of `timeline` in the media viewer when it is an image or a video; false for anything else (a sticker,
    /// audio, a file), which the viewer never shows.
    @discardableResult
    func openViewer(_ item: MediaItem, in timeline: TimelineKey) -> Bool {
        let conversation = TimelineKey(account: timeline.account, room: timeline.room, thread: .main)
        guard let opening = MediaViewerItem(item) else { return false }
        let reply = timeline.thread == .main ? nil : opening
        let rows = timelineController(showing: conversation)?.displayed ?? []
        let sequence = MediaViewerSequence.conversation(rows, opening: opening.id, including: reply)
            ?? MediaViewerSequence(items: [opening], index: 0)
        return showViewer(sequence, room: timeline.room, account: timeline.account, reply: reply?.id)
    }

    /// Timeline rows, search and Files supply the pictures they already have. A link
    /// preview stays on its own, without subscribing to the room's gallery.
    @discardableResult
    private func showViewer(
        _ sequence: MediaViewerSequence?, room: RoomId, account: AccountKey, reply: EventId? = nil,
        linkPicture: Bool = false, drawn: CGImage? = nil, files: FilesTabViewController? = nil
    ) -> Bool {
        guard let session, session.surface.key == account, let window, let sequence else { return false }
        statistics.mediaOpens += 1
        let followsRoom = !linkPicture && files == nil && sequence.current.searchOrigin == nil
        let source = WindowMediaViewerSource(
            window: self, room: room, account: account, gallery: followsRoom ? galleryContext(of: session) : nil,
            drawn: drawn, openingThreadReply: reply)
        mediaViewerSource = source
        let viewer = MediaViewer.show(sequence, in: window, source: source, avatars: session.avatars, room: room) { [weak self, weak source, weak files] in
            files?.followViewer(nil)
            guard let self, mediaViewerSource === source else { return }
            mediaViewerSource = nil
            // The closing viewer is still in the window during this callback.
            tasks.onNextTurn { [weak self] in self?.toolbarFollowsViewer() }
        }
        source.follow(viewer)
        files?.followViewer(viewer)
        toolbarFollowsViewer()
        return true
    }

    func openLinkPicture(_ picture: MediaItem, in timeline: TimelineKey, drawn: CGImage?) {
        guard let item = MediaViewerItem(picture) else { return }
        showViewer(MediaViewerSequence(items: [item], index: 0), room: timeline.room, account: timeline.account, linkPicture: true, drawn: drawn)
    }

    func openSearchPictures(_ sequence: MediaViewerSequence) {
        guard let first = sequence.current.searchOrigin, session?.surface.key == first.account, search?.isOpen == true else { return }
        showViewer(sequence, room: first.room, account: first.account)
    }

    /// The toolbar rests while a media viewer shows in the window and works again once none does (B-120).
    private func toolbarFollowsViewer() {
        toolbar.restsUnderViewer = MediaViewer.showing(in: window) != nil
    }

    /// The Files tab's open (DESIGN.md 3.13.8): a photo or a video in the media viewer, a document in Quick Look over the
    /// tab's documents.
    func openFilesTabItem(_ entries: [MediaItem], at index: Int, room: RoomId, account: AccountKey) {
        guard entries.indices.contains(index) else {
            return
        }
        if MediaViewerKind(entries[index].kind) != nil {
            let visual = entries.compactMap(MediaViewerItem.init)
            guard let start = visual.firstIndex(where: { $0.id == entries[index].id }) else { return }
            showViewer(MediaViewerSequence(items: visual, index: start), room: room, account: account, files: filesTab)
            return
        }
        let documents = entries.filter { MediaViewerKind($0.kind) == nil }
        openQuickLook(documents, at: documents.firstIndex { $0.id == entries[index].id } ?? 0, account: account)
    }

    /// Search's files (3.6): a photo or a video in the media viewer over its own conversation's pictures; false for any
    /// other file, which keeps search's Quick Look.
    package func openSearchResult(_ item: MediaItem, room: RoomId, account: AccountKey) -> Bool {
        guard let opening = MediaViewerItem(item) else { return false }
        return showViewer(MediaViewerSequence(items: [opening], index: 0), room: room, account: account)
    }

    /// The messages whose pictures or files the media viewer and the Quick Look series show now.
    func mediaEventsShown() -> [EventId] {
        (MediaViewer.showing(in: window)?.sequence.items.map(\.id) ?? []) + quickLooks.flatMap { $0.series.entries.map(\.id) }
    }

    /// Takes the media of `events`, messages someone deleted, off the window (DC 8.7): the media viewer drops their
    /// pictures and the Quick Look series drops their documents. Each keeps its current item if it still exists, moves
    /// to a neighbour if it was removed, and closes when its last item is gone.
    func removeDeletedMedia(_ events: Set<EventId>) {
        if let viewer = MediaViewer.showing(in: window) {
            for event in events {
                viewer.remove(event)
            }
        }
        for series in quickLooks {
            series.remove(events)
        }
    }

    /// Closes the media viewer immediately when the main window has another destination.
    func closeViewer() {
        MediaViewer.showing(in: window)?.close()
    }

    /// Closes the media viewer when the conversation shown changes (C71: switching conversation closes it).
    func closeViewerOutsideShownRoom() {
        guard let source = mediaViewerSource, source.room != session?.shownRoom || source.account != session?.surface.key else {
            return
        }
        closeViewer()
    }

    /// The timeline view showing `key`: the conversation's or the thread card's.
    func timelineController(showing key: TimelineKey) -> TimelineViewController? {
        [pane.timeline, threadCard.timeline].first { $0.model?.key == key }
    }

    /// What a gallery of `session`'s account reads from, as the Files tab's does.
    func galleryContext(of session: AccountSession) -> GalleryContext {
        let surface = session.surface
        return GalleryContext(
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), reader: surface.readers, feed: surface.feed,
            scheduler: scheduler, pagination: surface.pagination, eviction: surface.media.repository,
            formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale))
    }

    /// Whether a call of the shown account is connected now, so a video opens paused (C71).
    var callConnected: Bool {
        session?.calls.live.values.contains { snapshot in
            let phase = CallPhaseName(snapshot.phase)
            return phase == .connected || phase == .renegotiating
        } ?? false
    }

    /// The picture a view of the window draws for `event` now: a row of the conversation or the thread card, or a tile
    /// of the Files tab.
    func drawnPicture(of event: EventId) -> CGImage? {
        for timeline in [pane.timeline, threadCard.timeline] {
            // An own picture is named by the transaction this device sent it under; the row's own name finds its image.
            let row = TimelineItem.row(.item(.event(event)), in: timeline.displayed)?.id ?? .item(.event(event))
            if let image = timeline.environment.media?.image(for: row) {
                return image
            }
        }
        return filesTab?.thumbnail(of: event)
    }
}

/// Decides which commands can keep the viewer as the main window’s focus layer.
extension MenuCommand {
    /// Viewer's zoom and the separate app or call windows can keep the current picture.
    var keepsMediaViewerOpen: Bool {
        switch self {
        case .bigger, .smaller, .actualSize, .settings, .help, .showMainWindow, .showCallWindow, .answerCall, .declineCall:
            true
        default:
            false
        }
    }
}

/// What the window gives its media viewer: each row's drawn picture, the account's originals, the room's gallery, the
/// window's Save…, Copy, Share and Show in Conversation, and the account's calls.
@MainActor
final class WindowMediaViewerSource: MediaViewerSource {
    private weak var window: MainWindowController?
    /// The room the pictures are of.
    let room: RoomId
    let account: AccountKey
    /// The room's pictures, newest first, read through history; nil for a picture that opens alone (a link's).
    let gallery: GalleryModel?
    /// The picture the opening view draws, for a picture no row or tile draws (a link preview's).
    private let drawn: CGImage?
    /// The thread reply that opened alongside the room's gallery.
    private let openingThreadReply: EventId?
    /// The viewer the gallery's pages go to.
    private weak var viewer: MediaViewer?
    /// Whether the gallery has held the shown picture, so its pages now decide the viewer's pictures.
    private var galleryLeads = false
    /// The rows whose picture the window keeps while the viewer shows it, with the timeline interest that keeps each.
    private var kept: [(media: TimelineMediaInterest, row: TimelineRowID)] = []
    /// The viewer-size pictures asked for.
    private let tasks = ModelTasks()
    /// The side of a viewer-size picture, in pixels (the picture-loading branch's `viewer-asks`: 1440).
    static let viewerPixels = 1440

    /// The room the header shows, as Slack's viewer names it; a direct message names none.
    var place: MediaViewerPlace? {
        guard let shown = window?.header.content, shown.conversation == room.rawValue else {
            return nil
        }
        switch shown.kind {
        case .person: return nil
        case .publicRoom: return MediaViewerPlace(name: shown.name, isPrivate: false)
        case .privateRoom: return MediaViewerPlace(name: shown.name, isPrivate: true)
        }
    }

    /// A source for a viewer of `room`'s pictures of `account` in `window`, reading the room's gallery through `context`
    /// (none for a picture that opens alone), its first picture's preview `drawn` when no row or tile draws it.
    init(
        window: MainWindowController, room: RoomId, account: AccountKey, gallery context: GalleryContext?,
        drawn: CGImage? = nil, openingThreadReply: EventId? = nil
    ) {
        self.window = window
        self.room = room
        self.account = account
        self.drawn = drawn
        self.openingThreadReply = openingThreadReply
        gallery = context.map { GalleryModel(context: $0, room: room, filter: .photosAndVideos) }
    }

    /// Hands the gallery's pages to `viewer` from now on, and the pages read already.
    func follow(_ viewer: MediaViewer?) {
        self.viewer = viewer
        gallery?.onUpdate = { [weak self] in
            self?.galleryChanged()
        }
        galleryChanged()
    }

    /// The gallery read again: its pictures, oldest first, replace the viewer's.
    private func galleryChanged() {
        guard let entries = gallery?.content.displayed?.entries, let viewer else { return }
        var items = MediaViewerSequence.gallery(newestFirst: entries)
        // Keep the opening reply with the room's pictures while it remains in the viewer.
        if let openingThreadReply, let reply = viewer.sequence.items.first(where: { $0.id == openingThreadReply }) {
            MediaViewerSequence.place(reply, among: &items)
        }
        guard !items.isEmpty else {
            return
        }
        if !galleryLeads {
            guard items.contains(where: { $0.id == viewer.sequence.current.id }) else {
                return
            }
            galleryLeads = true
        }
        viewer.replaceItems(items)
    }

    /// The picture a row or tile draws now, else the one the opening view drew.
    func preview(of item: MediaViewerItem) -> CGImage? {
        window?.drawnPicture(of: item.id) ?? drawn
    }

    /// The original, through the account's opener at the person's priority; web content is refused as Quick Look's was.
    func original(of item: MediaViewerItem, progress: @escaping @MainActor (MediaViewerProgress) -> Void) async -> Result<OpenedFile, MediaOpenFailure> {
        guard let window, let session = window.session, session.surface.key == account else {
            return .failure(.interrupted)
        }
        let opener = session.mediaOpener
        do throws(MediaOpenFailure) {
            let file = try await opener.openToView(item.media, progress: progress)
            window.statistics.mediaFilesOpened += 1
            return .success(file)
        } catch {
            window.statistics.mediaOpenFailures += 1
            return .failure(error)
        }
    }

    /// The window's own path for each action.
    func perform(_ action: MediaViewerAction, on item: MediaViewerItem, from control: NSView) {
        guard let window else {
            return
        }
        let entry = item.media
        switch action {
        case .save:
            window.saveMedia(entry, account: account)
        case .copy:
            window.copyImage(entry, account: account)
        case .showInConversation:
            if let origin = item.searchOrigin {
                guard origin.account == account, window.session?.surface.key == account else { return }
                window.commitSearchResult(.event(account, origin.room, item.id, origin.thread))
            } else {
                window.showPinnedMessage(item.id, in: room, of: account)
            }
        case .openInApp:
            window.openInApp(entry, account: account)
        case .share:
            break
        }
    }

    /// One menu for sharing the message in Fabric or its original with a macOS service.
    /// A search sequence may contain pictures from more than one conversation.
    func shareItem(for item: MediaViewerItem) -> NSMenuItem? {
        guard let window = currentWindow(for: item), let session = window.session else { return nil }
        let origin = item.searchOrigin ?? TimelineKey(account: account, room: room, thread: .main)
        let share = NSMenuItem(title: L10n.mediaViewerShare(), action: nil, keyEquivalent: "")
        let menu = NSMenu(title: share.title)
        share.submenu = menu
        if Permalink.linkable(item.id, in: origin.room) {
            if let reply = replyDestination(in: window, for: item) {
                menu.addItem(NSMenuItem(title: L10n.mediaViewerAddToReply()) { [weak self, weak reply] in
                    if let reply { self?.addLink(to: item, in: reply) }
                })
            }
            menu.addItem(NSMenuItem(title: L10n.actionCopyLink()) { [weak self] in
                self?.currentWindow(for: item)?.pane.copyLink(to: item.id, in: origin.room)
            })
        }
        if let reach = session.forwardReach(), reach.current != .unreachable {
            menu.addItem(NSMenuItem(title: L10n.actionsMenuForward()) { [weak self] in
                guard let window = self?.currentWindow(for: item), reach.current != .unreachable else { return }
                window.closeViewer()
                window.forwardEvent(item.id, in: origin, showing: item.media)
            })
        }
        if let services = window.shareMenuItem(for: item.media, account: account) {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            services.title = L10n.mediaViewerShareViaSystem()
            menu.addItem(services)
        }
        return menu.items.isEmpty ? nil : share
    }

    /// Recheck both ends after the local routing lookup. A different picture,
    /// thread, draft or active account must never receive this action.
    private func addLink(to item: MediaViewerItem, in reply: ComposerController) {
        guard let window = currentWindow(for: item), let session = window.session else { return }
        let servers = window.pane.permalinkServers
        session.ui.spawn { [weak self, weak reply, room] _ in
            let via = await servers(room)
            guard let self, let reply, let window = currentWindow(for: item),
                  replyDestination(in: window, for: item) === reply,
                  let address = Permalink.event(item.id, in: room, via: via), let url = try? LinkURL(address) else { return }
            window.closeViewer()
            guard window.window?.makeFirstResponder(reply.textView) == true else { return }
            reply.textView.appendMessageLink(url)
        }
    }

    private func currentWindow(for item: MediaViewerItem) -> MainWindowController? {
        guard let window, window.mediaViewerSource === self, window.lockedSlots.state == .active,
              let session = window.session, session.surface.key == account, session.ui.isLive,
              (item.searchOrigin?.account ?? account) == account,
              let viewer, viewer.isShown, viewer.sequence.current == item else { return nil }
        return window
    }

    private func replyDestination(in window: MainWindowController, for item: MediaViewerItem) -> ComposerController? {
        guard item.searchOrigin == nil, window.session?.shownRoom == room, window.split.isRightCardShown,
              case .thread = window.inspector.content, let reply = window.threadCard.composer,
              let key = reply.draftKey, key.room == room, key.account == account, case .thread = key.thread,
              reply.draftRestored, reply.notice == nil, reply.pollDraft == nil, reply.textView.isEditable,
              !reply.textView.hasMarkedText(), !reply.textView.isHiddenOrHasHiddenAncestor else { return nil }
        return reply
    }

    /// Save…, Copy and Show in Conversation here; Open in Preview while Preview and QuickTime Player are on this Mac;
    /// Share through `shareItem(for:)`.
    func offers(_ action: MediaViewerAction) -> Bool {
        switch action {
        case .save, .copy, .showInConversation: true
        case .openInApp: window?.opensInApp ?? false
        case .share: window?.session?.surface.key == account
        }
    }

    /// Uses the same effective choice as inline animations.
    var animationOptions: DisplayOptionsSource { window?.parts.displayOptions ?? .shared }

    /// Measures manual playback on the role's clock.
    var animationTime: TimeSource { window?.parts.time ?? .system }

    var callConnected: Bool {
        window?.callConnected ?? false
    }

    /// The viewer shows `item`: the conversation's and the thread card's rows that draw it keep their picture however far
    /// the person scrolls while the viewer shows it, and the rows kept before let theirs go (C71).
    func showing(_ item: MediaViewerItem?) {
        for (media, row) in kept {
            media.letGo(row)
        }
        kept = []
        guard let item, let window else {
            return
        }
        if item.searchOrigin?.account == account, window.session?.surface.key == account, window.search?.isOpen == true {
            window.search?.page.revealFile(item.id)
        }
        for timeline in [window.pane.timeline, window.threadCard.timeline] {
            if let media = timeline.environment.media {
                let row = TimelineItem.row(.item(.event(item.id)), in: timeline.displayed)?.id ?? .item(.event(item.id))
                media.keep(row)
                kept.append((media, row))
            }
        }
    }

    /// A 1440-pixel picture of `item` asked at the person's priority, for a picture no row or tile draws (one the viewer
    /// paged to): the sender's thumbnail, or the original only within the automatic download limit, as the gallery asks.
    func viewerPicture(of item: MediaViewerItem, deliver: @escaping @MainActor (CGImage) -> Void) -> ModelTask? {
        // A visible row may already be asking for the server thumbnail. Don't leave the viewer empty
        // until the full file arrives when that smaller picture is ready first.
        if item.kind == .image {
            for (media, row) in kept {
                media.whenKeptPictureArrives(for: row, showing: item.media, deliver: deliver)
            }
        }
        guard let window, let session = window.session, session.surface.key == account, let pixels = try? TargetPixels(Self.viewerPixels),
            case .request(let request) = GalleryMediaRequests.thumbnail(
                of: item.media, pixels: pixels, automaticLimit: window.downloadLimit.bytes, priority: .userInitiated)
        else {
            return nil
        }
        let files = session.surface.media.repository
        return tasks.spawnCancellable {
            let subscription = await files.subscribe(request, for: MediaConsumer())
            for await state in subscription.states {
                if case .ready(.still(let decoded)) = state {
                    deliver(decoded.image)
                    break
                }
            }
            await files.release(subscription)
        }
    }
}
