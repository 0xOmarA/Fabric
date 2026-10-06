import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricUI
import Foundation

/// A real window holding the room list over a `ListsStore`, with a hand-driven frame scheduler, a stepped clock and
/// a recorder for posts and opened rooms. Never ordered on screen.
@MainActor
final class RoomListWindow {
    /// The window's content size.
    static let size = NSSize(width: 320, height: 600)

    /// The store read.
    let store: ListsStore
    /// The frame source the test drives.
    let frames = HandFrameSource()
    /// The scheduler over it.
    let scheduler: FrameScheduler
    /// The stepped clock.
    let clock: SteppedClock
    /// Recorded accessibility posts.
    let poster = RecordingPoster()
    /// The freshness board the model reads.
    let board = FreshnessBoard()
    /// The rooms opened, with how they were chosen.
    private(set) var opened: [OpenedRoom] = []
    /// The window.
    let window: NSWindow
    /// The room list controller.
    let list: RoomListViewController
    /// The model shown.
    let model: RoomListModel

    /// A window showing `store`'s room list.
    init(store: ListsStore, clock: SteppedClock = SteppedClock()) {
        _ = NSApplication.shared
        self.store = store
        self.clock = clock
        scheduler = FrameScheduler(source: frames)
        var opened: (RoomId, OpenOrigin) -> Void = { _, _ in }
        let environment = RoomListEnvironment(
            scheduler: scheduler, clock: clock, poster: poster, locale: Locale(identifier: "en_US_POSIX"), density: .comfortable,
            open: { room, origin in opened(room, origin) })
        list = RoomListViewController(environment: environment)
        model = RoomListModel(
            account: ListsStore.account, reader: store.readers, feed: store.feed, scheduler: scheduler, freshness: board,
            locale: Locale(identifier: "en_US_POSIX"))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(Self.size)
        opened = { [weak self] room, origin in
            self?.opened.append(OpenedRoom(room: room, origin: origin))
        }
        list.show(model)
        window.layoutIfNeeded()
    }

    /// Runs frames until `done` holds, then lays the window out.
    func run(until done: () -> Bool) async {
        await frames.run(until: done)
        window.layoutIfNeeded()
        list.view.layoutSubtreeIfNeeded()
    }

    /// The rooms the table shows, in order.
    var shownRooms: [RoomId] {
        list.displayed.map(\.id)
    }

    /// The rooms the model holds, in order.
    var modelRooms: [RoomId] {
        model.content.items.map(\.id)
    }

    /// Closes the window.
    func close() {
        window.close()
    }
}

/// A room the list opened.
struct OpenedRoom: Equatable {
    /// The room.
    let room: RoomId
    /// How it was chosen.
    let origin: OpenOrigin
}
