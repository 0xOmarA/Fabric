import AppKit
import FabricCore
import FabricE2EE
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestTime
import FabricUI
import Foundation

/// A real window holding the room list over a `ListsStore`, with a hand-driven frame scheduler, a manual clock and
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
    /// The manual time the test moves.
    let time: ManualTimeSource
    /// Its continuous clock as the window's instant clock.
    let clock: TimeSourceInstantClock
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
    /// The avatar images the rows ask for.
    let avatars = RecordingRoomAvatars()

    /// A window showing `store`'s room list.
    init(store: ListsStore, time: ManualTimeSource = ManualTimeSource(), reader: (any SnapshotReading)? = nil, deferBacking: Bool = true) {
        _ = NSApplication.shared
        self.store = store
        self.time = time
        let clock = TimeSourceInstantClock(time.timeSource)
        self.clock = clock
        scheduler = FrameScheduler(source: frames)
        var opened: (RoomId, OpenOrigin) -> Void = { _, _ in }
        let environment = RoomListEnvironment(
            scheduler: scheduler, clock: clock, poster: poster, locale: Locale(identifier: "en_US_POSIX"), density: .standard,
            avatars: avatars, open: { room, origin in opened(room, origin) })
        list = RoomListViewController(environment: environment)
        model = RoomListModel(
            own: ListsStore.own, reader: reader ?? store.readers, feed: store.feed, scheduler: scheduler, freshness: board,
            locale: Locale(identifier: "en_US_POSIX"))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .resizable], backing: .buffered, defer: deferBacking)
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

/// Avatar images that record what rows asked for and deliver nothing until told to.
@MainActor
final class RecordingRoomAvatars: RoomAvatarImages {
    /// The URIs asked for, in order.
    private(set) var asked: [MxcUri] = []
    /// The tokens released, in order.
    private(set) var released: [MediaInterestToken] = []
    /// The deliveries waiting, by token.
    private var waiting: [MediaInterestToken: (CGImage) -> Void] = [:]
    /// The number of the last token.
    private var last: UInt64 = 0

    /// Records the request.
    func subscribe(_ uri: MxcUri, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        last += 1
        let token = MediaInterestToken(value: last)
        asked.append(uri)
        waiting[token] = deliver
        return token
    }

    /// Records the release.
    func release(_ token: MediaInterestToken) {
        released.append(token)
        waiting[token] = nil
    }

    /// Delivers `image` to every subscription still held.
    func deliverToAll(_ image: CGImage) {
        waiting.values.forEach { $0(image) }
    }
}
