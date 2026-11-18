internal import AppKit
internal import FabricCore
internal import FabricPlatform
internal import FabricPresentation
internal import FabricUI

/// The picture of the conversation pane the window lays over it while it switches conversations (the owner's report of
/// 2026-11-18, "the app seems to be full of these flickers"): the conversation shown before stays whole on screen, its
/// header over its rows over its composer, until the next one's header facts are read and its list draws its first
/// rows; then the picture goes and both show in the same turn. Before, the list emptied at once and the header followed
/// when its facts were read: a frame of an empty conversation under the old header, then one under the new.
final class PaneCurtain {
    /// The conversation whose header and rows lift it.
    var room: RoomId
    /// The picture, over the conversation pane.
    let view: NSView
    /// The bound past which it goes whatever is read (`MainWindowController.paneCurtainBound`).
    let bound: ModelTask

    /// A curtain waiting for `room`.
    init(room: RoomId, view: NSView, bound: ModelTask) {
        self.room = room
        self.view = view
        self.bound = bound
    }
}

/// The curtain's picture, which no click or pointer reaches: the pane under it takes them as it would. While the
/// in-app driver records drawn rows, it holds the rows of the pane as they were drawn when it was taken, which the driver
/// reads in place of the views under it, as the screen shows them (row B41).
final class PaneCurtainView: NSImageView, SuiteRowsPicture {
    /// The rows the picture shows, read when it was taken while a recording ran; none otherwise.
    var pictured: [[String: Any]] = []

    /// No point of the picture is hit: clicks and the pointer go to the pane under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

extension MainWindowController {
    /// How long the picture may stay at most: a read slower than this shows what is there rather than hold the
    /// conversation shown before any longer.
    static let paneCurtainBound = Duration.milliseconds(500)

    /// Lays the picture of the conversation pane over it as the window switches from the conversation it shows, with its
    /// rows, to `room`; nothing when nothing was shown, the same conversation is shown again, or the list showed no row.
    /// A picture already up stays (the conversation before the last switch), now waiting for `room`.
    func lowerPaneCurtain(switchingTo room: RoomId?) {
        guard let room, let before = shownFacts?.room, before != room, !timeline.displayed.isEmpty else {
            return
        }
        if let curtain = paneCurtain {
            curtain.room = room
            return
        }
        guard let view = pictureCovering(conversationCard.view) else {
            return
        }
        let clock = OpenedClock.continuous(of: parts.time)
        let bound = tasks.spawnCancellable { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: Self.paneCurtainBound)
            } catch {
                return
            }
            self?.liftPaneCurtain()
        }
        paneCurtain = PaneCurtain(room: room, view: view, bound: bound)
    }

    /// Lays a picture of `pane` as it is drawn now over it, and returns it; nil when the pane has no size.
    func pictureCovering(_ pane: NSView) -> PaneCurtainView? {
        guard pane.bounds.width > 0, pane.bounds.height > 0, let picture = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) else {
            return nil
        }
        pane.cacheDisplay(in: pane.bounds, to: picture)
        let image = NSImage(size: pane.bounds.size)
        image.addRepresentation(picture)
        let view = PaneCurtainView(frame: pane.bounds)
        if SuiteRows.isRecording, let window {
            view.pictured = SuiteRows.rows(under: pane, in: window)
        }
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.autoresizingMask = [.width, .height]
        view.hideFromVoiceOver()
        pane.addSubview(view, positioned: .above, relativeTo: nil)
        return view
    }

    /// Lifts the picture once the conversation it waits for is ready to show whole: its header facts read and its list
    /// drawing its first rows.
    func liftPaneCurtainIfReady() {
        guard let curtain = paneCurtain, session?.shownRoom == curtain.room, shownFacts?.room == curtain.room, timeline.model?.room == curtain.room,
            timeline.showsFirstRows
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
        curtain.view.removeFromSuperview()
    }

    /// Whether the picture of the conversation shown before covers the pane now (tests).
    package var paneCurtainShows: Bool {
        paneCurtain != nil
    }
}
