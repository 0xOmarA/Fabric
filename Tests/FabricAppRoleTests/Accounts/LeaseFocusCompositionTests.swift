import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// Event links through the composed window (DC 7.5; ES 1.3.7): `MainWindowController.navigate(to: .event(...))` opens
/// the room around the event, and the timeline model's focus state says what became of it, through the lease's
/// pagination (`LeasePagination`) and the runtime's `ContextLoader`. A link to an unknown event reports not found; a
/// link to a stored edit opens its original; a link opened while another process owns the account waits, sends no
/// `/context`, and sends exactly one once this process owns it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LeaseFocusCompositionTests {
    /// An event no store and no server holds.
    static let missing = try! EventId("$missing:fabric.test")
    /// An event only the server holds.
    static let far = try! EventId("$far:fabric.test")

    /// The server answers `/context` for the link's event with 404 `M_NOT_FOUND`: one request, with limit 20 and lazily
    /// loaded members, and the focus state says not found.
    @Test func permalinkToUnknownEventReportsNotFound() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3)
        let room = open.rooms[0]
        open.scene.transport.answer(.get, Self.contextPath(room, Self.missing), status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"Event not found."}"#)
        await open.waitUntilOwned()

        // Act
        open.window.navigate(to: .event(open.account.key, room, Self.missing, .main))
        await open.scene.settle { Self.settled(Self.focus(of: open), on: Self.missing) }
        let focus = Self.focus(of: open)
        let requests = open.scene.transport.requests(.get, Self.contextPath(room, Self.missing))
        await open.close()

        // Assert
        #expect(focus == .notFound(Self.missing))
        #expect(requests.count == 1)
        #expect(requests.first?.query.first { $0.name == "limit" }?.value == "20")
        #expect(requests.first?.query.first { $0.name == "filter" }?.value == #"{"lazy_load_members":true}"#)
    }

    /// The store holds Alice's message and her edit of it: a link to the edit opens the window on the original, which
    /// the navigation reports shown, and no `/context` is sent.
    @Test func permalinkToAStoredEditOpensTheOriginal() async throws {
        // Arrange
        let original = try EventId("$original:fabric.test")
        let edit = try EventId("$edit:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, account in
            let room = try RoomId("!room0:fabric.test")
            try await scene.sync(
                [
                    SceneMessage.text(original.rawValue, in: room, body: "lunch at noon", at: 1_700_000_200_000),
                    SceneMessage(
                        room: room, id: edit.rawValue, type: "m.room.message",
                        content: #"{"msgtype":"m.text","body":"* lunch at one","m.new_content":{"msgtype":"m.text","body":"lunch at one"},"m.relates_to":{"rel_type":"m.replace","event_id":"$original:fabric.test"}}"#,
                        timestamp: 1_700_000_300_000),
                ], in: account.key)
        }
        let room = open.rooms[0]

        // Act
        open.window.navigate(to: .event(open.account.key, room, edit, .main))
        await open.scene.settle {
            Self.settled(Self.focus(of: open), on: edit)
                && (open.scene.milestones.milestones.contains(.eventShown(room: room, event: original)) || Self.focus(of: open) != .placed(original))
        }
        let shown = open.scene.milestones.milestones.contains(.eventShown(room: room, event: original))
        let anchor = open.window.timeline.model?.anchor
        let focus = Self.focus(of: open)
        let contexts = open.scene.transport.paths(.get, prefix: "/_matrix/client/v3/rooms/\(room.rawValue)/context/").count
        await open.close()

        // Assert
        #expect(shown)
        #expect(anchor == .around(original))
        #expect(focus == .placed(original))
        #expect(contexts == 0)
    }

    /// Another process holds the account's lock when the app launches, so the app observes: a link to an event only
    /// the server holds waits, shown as waiting for the owner, with no `/context`; once the holder lets go and this
    /// process owns the account, exactly one `/context` is sent and the event is placed.
    @Test func focusWhileNotOwnedWaitsThenFetchesOnce() async throws {
        // Arrange
        let clock = SceneClock()
        let elsewhere = HeldElsewhere()
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, time: clock.timeSource, syncJitter: .none) { scene, account in
            try await elsewhere.hold(account.key, in: scene)
        }
        let room = open.rooms[0]
        open.scene.transport.answer(.get, Self.contextPath(room, Self.far), status: 200, body: Self.farContext)
        open.window.navigate(to: .event(open.account.key, room, Self.far, .main))
        await open.scene.settle { Self.settled(Self.focus(of: open), on: Self.far) }
        let waiting = Self.focus(of: open)
        let contextsWhileWaiting = open.scene.transport.count(.get, Self.contextPath(room, Self.far))

        // Act
        elsewhere.release()
        await open.waitUntilOwned()
        await open.scene.settle { Self.focus(of: open) != .waitingForOwner(Self.far) && Self.settled(Self.focus(of: open), on: Self.far) }
        let focus = Self.focus(of: open)
        let contexts = open.scene.transport.count(.get, Self.contextPath(room, Self.far))
        await open.close()

        // Assert
        #expect(waiting == .waitingForOwner(Self.far))
        #expect(contextsWhileWaiting == 0)
        #expect(focus == .placed(Self.far))
        #expect(contexts == 1)
    }

    /// Whether `focus` has an outcome for `event`: anything but placing it (or no timeline yet).
    static func settled(_ focus: EventFocus?, on event: EventId) -> Bool {
        guard let focus else {
            return false
        }
        return focus != .placing(event) && focus != .none
    }

    /// The focus state of the window's timeline.
    static func focus(of open: OpenWindow) -> EventFocus? {
        open.window.timeline.model?.focus
    }

    /// The path of `/context` for `event` in `room`, as the wire sees it.
    static func contextPath(_ room: RoomId, _ event: EventId) -> String {
        "/_matrix/client/v3/rooms/\(room.rawValue)/context/\(event.rawValue)"
    }

    /// The server's `/context` answer for `far`: the event alone, with tokens on both sides.
    static let farContext = #"""
        {"event":{"event_id":"$far:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1690000000000,"content":{"msgtype":"m.text","body":"far back"}},"events_before":[],"events_after":[],\#
        "start":"far-start","end":"far-end","state":[]}
        """#
}

/// The account's lock held by another holder (a test host, as another process would), until released.
private final class HeldElsewhere: Sendable {
    /// The holder while held.
    private let holder = Mutex<LeaseHolder?>(nil)

    /// A holder of nothing.
    init() {}

    /// Takes `account`'s lock in `scene`'s data root.
    func hold(_ account: AccountKey, in scene: AppScene) async throws {
        let store = StoreLocation(root: scene.paths, account: account)
        let lease = LeaseHolder(try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .host, wait: .immediate))
        holder.withLock { $0 = lease }
    }

    /// Lets the lock go.
    func release() {
        let held = holder.withLock { held in
            defer { held = nil }
            return held
        }
        held?.release()
    }
}
