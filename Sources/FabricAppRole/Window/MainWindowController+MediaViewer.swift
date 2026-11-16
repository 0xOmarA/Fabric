internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricUI
internal import FabricVoIP

/// Images and video open in Fabric's own media viewer inside the main window (DESIGN.md C71, the owner's order of
/// 2026-11-16): never Quick Look and never a window of their own. The viewer opens at once with the picture the row
/// draws, asks the account's media for the original at the person's priority, pages through the conversation's
/// pictures as the timeline holds them, and closes back onto the row it came from.
extension MainWindowController {
    /// Opens `item` of `timeline` in the media viewer when it is an image or a video; false for anything else (a sticker,
    /// audio, a file), which the viewer never shows.
    @discardableResult
    func openViewer(_ item: MediaItem, in timeline: TimelineKey) -> Bool {
        guard let session, session.surface.key == timeline.account, let window, MediaViewerKind(item.kind) != nil else {
            return false
        }
        let rows = timelineController(showing: timeline)?.displayed ?? []
        let sequence =
            MediaViewerSequence.conversation(rows, opening: item.header.event)
            ?? MediaViewerItem(item).flatMap { MediaViewerSequence(items: [$0], index: 0) }
        guard let sequence else {
            return false
        }
        statistics.mediaOpens += 1
        let source = WindowMediaViewerSource(window: self, timeline: timeline)
        mediaViewerSource = source
        MediaViewer.show(sequence, in: window, source: source) { [weak self, weak source] in
            if let self, self.mediaViewerSource === source {
                self.mediaViewerSource = nil
            }
        }
        return true
    }

    /// Closes the media viewer, letting its original go: the account it showed left the window.
    func closeViewer() {
        MediaViewer.showing(in: window)?.close()
    }

    /// Closes the media viewer when the conversation shown is not the one its pictures came from any more (C71: switching
    /// conversation closes it).
    func closeViewerOutsideShownRoom() {
        guard let source = mediaViewerSource, source.timeline.room != session?.shownRoom || source.timeline.account != session?.surface.key else {
            return
        }
        closeViewer()
    }

    /// The timeline view showing `key`: the conversation's or the thread card's.
    func timelineController(showing key: TimelineKey) -> TimelineViewController? {
        [pane.timeline, threadCard.timeline].first { $0.model?.key == key }
    }

    /// Whether a call of the shown account is connected now, so a video opens paused (C71).
    var callConnected: Bool {
        session?.calls.live.values.contains { snapshot in
            let phase = CallPhaseName(snapshot.phase)
            return phase == .connected || phase == .renegotiating
        } ?? false
    }
}

/// What the window gives its media viewer: each row's drawn picture, the account's originals, the window's Save…, Copy,
/// Share and Show in Conversation, and the account's calls.
@MainActor
final class WindowMediaViewerSource: MediaViewerSource {
    /// The window.
    private weak var window: MainWindowController?
    /// The timeline the viewer opened from.
    let timeline: TimelineKey

    /// A source for a viewer opened from `timeline` in `window`.
    init(window: MainWindowController, timeline: TimelineKey) {
        self.window = window
        self.timeline = timeline
    }

    /// The picture the row of `item` draws now, from the timeline's media interest.
    func preview(of item: MediaViewerItem) -> CGImage? {
        window?.timelineController(showing: timeline)?.environment.media?.image(for: .item(.event(item.id)))
    }

    /// The original, through the account's opener at the person's priority; web content is refused as Quick Look's was.
    func original(of item: MediaViewerItem, progress: @escaping @MainActor (MediaViewerProgress) -> Void) async -> Result<OpenedFile, MediaOpenFailure> {
        guard let window, let session = window.session, session.surface.key == timeline.account else {
            return .failure(.interrupted)
        }
        let opener = session.mediaOpener
        do throws(MediaOpenFailure) {
            let file = try await opener.openToView(GalleryEntry(item.media), progress: progress)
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
        let entry = GalleryEntry(item.media)
        switch action {
        case .save:
            window.saveMedia(item.media, in: timeline)
        case .copy:
            window.copyImage(entry, account: timeline.account)
        case .showInConversation:
            window.showPinnedMessage(item.id, in: timeline.room, of: timeline.account)
        case .share, .openInApp:
            break
        }
    }

    /// Save…, Copy and Show in Conversation; Share and Open in Preview wait for the window's share path (the Files tab's,
    /// branch `files-share-menu`), so they are not shown yet.
    func offers(_ action: MediaViewerAction) -> Bool {
        switch action {
        case .save, .copy, .showInConversation: true
        case .share, .openInApp: false
        }
    }

    /// Whether a call is connected.
    var callConnected: Bool {
        window?.callConnected ?? false
    }
}
