internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPlatform
internal import FabricPresentation
internal import FabricUI

/// A picture covering a room preview while its replacement gets ready.
final class PaneCurtain {
    /// The conversation whose header and rows lift it.
    var room: RoomId
    /// The picture, over the conversation pane.
    let view: ConversationTransitionCover
    /// The bound past which it goes whatever is read (`MainWindowController.paneCurtainBound`).
    var bound: ModelTask
    /// A curtain waiting for `room`.
    init(room: RoomId, view: ConversationTransitionCover, bound: ModelTask) {
        self.room = room
        self.view = view
        self.bound = bound
    }
}

/// The cover carries the previous room's recorded rows while its picture is in the window (B41).
final class PaneCurtainView: ConversationTransitionCover, SuiteRowsPicture {
    /// Rows read when the image was taken, if the recorder was active.
    var pictured: [[String: Any]] = []
}

extension MainWindowController {
    /// How long the picture may stay at most: a read slower than this shows what is there rather than hold the
    /// conversation shown before any longer.
    static let paneCurtainBound = Duration.milliseconds(500)

    /// Lays the picture of the conversation pane over it as the window switches from the conversation it shows, with its
    /// rows, to `room`; nothing when nothing was shown, the same conversation is shown again, or the list showed no row.
    /// A picture already up stays (the conversation before the last switch), now waiting for `room`.
    func coverRoomPreview(switchingTo room: RoomId?, allowingEmptyPane: Bool = false) {
        let before = shownFacts?.room
        guard !showsActivityFeedOnly, let room, before != room,
              allowingEmptyPane || (before != nil && !timeline.displayed.isEmpty) else {
            return
        }
        if let curtain = paneCurtain {
            curtain.room = room
            return
        }
        guard let view = pictureConversationPane() else {
            return
        }
        // The list keeps the conversation the picture shows selected until the next one shows (Motion rule 4).
        session?.list.holdSelectionLook(on: before)
        paneCurtain = PaneCurtain(room: room, view: view, bound: curtainBound(Self.paneCurtainBound))
    }

    /// Lays a picture of the conversation pane as it shows now over it, taking pointer, keys and accessibility from it.
    private func pictureConversationPane() -> PaneCurtainView? {
        let pane = conversationCard.view
        guard pane.bounds.width > 0, pane.bounds.height > 0, let picture = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) else {
            return nil
        }
        // The pinned date's glass is not drawn by cacheDisplay: it is painted as its opaque capsule for the picture.
        timeline.stickyDate.paintingOpaque {
            pane.cacheDisplay(in: pane.bounds, to: picture)
        }
        let image = NSImage(size: pane.bounds.size)
        image.addRepresentation(picture)
        let appearance = DesignAppearance(pane.effectiveAppearance, contrast: shell.options.options.contrast)
        let backing = FabricColor.resolved(.cardBackground, in: appearance).color
        let view = PaneCurtainView(frame: pane.bounds, backing: backing)
        if SuiteRows.isRecording, let window {
            view.pictured = SuiteRows.rows(under: pane, in: window)
        }
        view.image = image
        view.cover(pane, in: window)
        (window as? ShellWindow)?.conversationCover = view
        return view
    }

    /// A curtain's bound on the window's clock, past which it lifts whatever is read.
    private func curtainBound(_ bound: Duration) -> ModelTask {
        let clock = OpenedClock.continuous(of: parts.time)
        return tasks.spawnCancellable { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: bound)
            } catch {
                return
            }
            self?.liftPaneCurtain()
        }
    }

    /// Lifts the picture once the conversation it waits for is ready to show whole: its header facts read and its list's
    /// first screen whole (`TimelineViewController.firstScreenWhole`: its first rows, and nothing still on its way to the
    /// top of a short conversation); the picture's bound lifts it anyway.
    func liftPaneCurtainIfReady() {
        guard let curtain = paneCurtain, session?.shownRoom == curtain.room, shownFacts?.room == curtain.room, timeline.model?.room == curtain.room,
            timeline.firstScreenWhole
        else {
            return
        }
        liftPaneCurtain()
    }

    /// Lifts the picture now.
    func liftPaneCurtain() {
        guard let curtain = paneCurtain else {
            return
        }
        paneCurtain = nil
        curtain.bound.cancel()
        (window as? ShellWindow)?.conversationCover = nil
        curtain.view.lift()
        session?.list.releaseSelectionLook()
        parts.recording.record(.paneShown(room: curtain.room, rows: timeline.displayed.count, loading: timeline.drawsLoading, .now()))
    }

    /// Whether the picture of the conversation shown before covers the pane now (tests).
    package var paneCurtainShows: Bool {
        paneCurtain != nil
    }
}
