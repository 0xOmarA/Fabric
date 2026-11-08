internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricUI

/// Scrolls the window's timeline to an undelivered message's row once it shows it (DESIGN.md 3.28.2): the Dock's Not
/// Delivered item opens its conversation at the oldest message still not delivered, whose row's red state carries the
/// reason and the fixes, even with messages queued behind it filling the viewport.
///
/// The row is an echo after the window's live end, which the model reads after the window, so the watch waits for the
/// model's rows to change rather than for every frame, then for the frame at which the table shows the row.
///
/// ```swift
/// let watch = UndeliveredScrollWatch(scheduler: scheduler, timeline: timeline, room: room, transaction: txn) { done() }
/// watch.arm()
/// ```
final class UndeliveredScrollWatch: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The re-arms after the model's rows change, on a later main-actor turn.
    private let tasks = ModelTasks()
    /// The window's timeline.
    private let timeline: TimelineViewController
    /// The room.
    private let room: RoomId
    /// The message's row.
    private let row: TimelineRowID
    /// Called once the row is scrolled to.
    private let scrolled: () -> Void

    /// A watch for `transaction`'s row of `room` in `timeline`.
    init(scheduler: any FrameScheduling, timeline: TimelineViewController, room: RoomId, transaction: TransactionId, scrolled: @escaping () -> Void) {
        self.scheduler = scheduler
        self.timeline = timeline
        self.room = room
        self.row = .item(.outgoing(transaction))
        self.scrolled = scrolled
    }

    /// Starts watching at the next frame.
    func arm() {
        scheduler.requestFrame(for: self)
    }

    /// One frame: scrolls to the row, waits for the table to show a row the model holds, or for the model to hold it.
    func frame(_ tick: FrameTick) {
        guard let model = timeline.model, model.room == room else {
            return
        }
        if timeline.scrollToTop(of: row) {
            scrolled()
            return
        }
        if model.rows.contains(where: { $0.id == row }) {
            scheduler.requestFrame(for: self)
        } else {
            armOnRowsChange(of: model)
        }
    }

    /// Arms again once `model`'s rows change (the window loaded, the echoes were read).
    private func armOnRowsChange(of model: TimelineModel) {
        _ = withObservationTracking {
            model.rows
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.arm()
                }
            }
        }
    }
}
