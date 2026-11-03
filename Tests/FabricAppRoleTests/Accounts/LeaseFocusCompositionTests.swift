import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Event links through the composed window (DC 7.5; ES 1.3.7): `MainWindowController.navigate(to: .event(...))` opens
/// the room around the event, and the timeline model's focus state says what became of it, through the lease's
/// pagination (`LeasePagination`) and the runtime's `ContextLoader`. A link to an unknown event reports not found; a
/// link to a stored edit opens its original; a link opened while another process owns the account waits, sends no
/// `/context`, and sends exactly one once this process owns it, also when ownership comes, goes and comes back while the
/// link waits. While another process owns, the lease answers a jump to date and a thread's first open in their own
/// waiting shape and sends nothing.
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

    /// The store holds Alice's edit but not the message it edits, which only the server holds: a link to the edit asks
    /// `/context` for the original alone (never for the edit, which is placed), the window opens on the original, and the
    /// navigation reports the original shown.
    @Test func permalinkToAStoredEditWhoseOriginalIsNotStoredFetchesTheOriginal() async throws {
        // Arrange
        let original = try EventId("$far-original:fabric.test")
        let edit = try EventId("$near-edit:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, account in
            let room = try RoomId("!room0:fabric.test")
            try await scene.sync(
                [
                    SceneMessage(
                        room: room, id: edit.rawValue, type: "m.room.message",
                        content: #"{"msgtype":"m.text","body":"* lunch at one","m.new_content":{"msgtype":"m.text","body":"lunch at one"},"m.relates_to":{"rel_type":"m.replace","event_id":"$far-original:fabric.test"}}"#,
                        timestamp: 1_700_000_300_000)
                ], in: account.key)
        }
        let room = open.rooms[0]
        open.scene.transport.answer(.get, Self.contextPath(room, original), status: 200, body: Self.farOriginalContext)
        await open.waitUntilOwned()

        // Act
        open.window.navigate(to: .event(open.account.key, room, edit, .main))
        await open.scene.settle { Self.shown(original, in: room, of: open) || Self.ended(Self.focus(of: open), on: original, framesIdle: open) }
        let shown = Self.shown(original, in: room, of: open)
        let focus = Self.focus(of: open)
        let originalContexts = open.scene.transport.count(.get, Self.contextPath(room, original))
        let editContexts = open.scene.transport.count(.get, Self.contextPath(room, edit))
        await open.close()

        // Assert
        #expect(focus == .placed(original))
        #expect(originalContexts == 1)
        #expect(editContexts == 0)
        #expect(shown)
    }

    /// Another process holds the account's lock when the app launches, so the app observes: a link to an event only
    /// the server holds waits, shown as waiting for the owner, with no `/context`; once the holder lets go and this
    /// process owns the account, exactly one `/context` is sent and the event is placed.
    @Test func focusWhileNotOwnedWaitsThenFetchesOnce() async throws {
        // Arrange
        let elsewhere = HeldElsewhere()
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, syncJitter: .none) { scene, account in
            try await elsewhere.hold(account.key, in: scene)
        }
        let room = open.rooms[0]
        open.scene.transport.answer(.get, Self.contextPath(room, Self.far), status: 200, body: Self.farContext)
        open.window.navigate(to: .event(open.account.key, room, Self.far, .main))
        await Self.passDeadlines(of: open) { Self.settled(Self.focus(of: open), on: Self.far) }
        let waiting = Self.focus(of: open)
        let contextsWhileWaiting = open.scene.transport.count(.get, Self.contextPath(room, Self.far))

        // Act
        elsewhere.release()
        await open.waitUntilOwned()
        await open.scene.settle { Self.shown(Self.far, in: room, of: open) || Self.ended(Self.focus(of: open), on: Self.far, framesIdle: open) }
        let focus = Self.focus(of: open)
        let contexts = open.scene.transport.count(.get, Self.contextPath(room, Self.far))
        let shown = Self.shown(Self.far, in: room, of: open)
        await open.close()

        // Assert
        #expect(waiting == .waitingForOwner(Self.far))
        #expect(contextsWhileWaiting == 0)
        #expect(focus == .placed(Self.far))
        #expect(contexts == 1)
        #expect(shown)
    }

    /// Ownership flaps while a link to an event only the server holds waits: the app comes to own the account, loses it
    /// before the link is asked again (the lease yields and the next acquisition waits for the sealing key), so the
    /// link's next ask answers that another process owns and the link waits again; once the app owns the account a
    /// second time, exactly one `/context` is sent and the event is placed.
    @Test func ownershipFlapsDoNotDuplicateContext() async throws {
        // Arrange
        let elsewhere = HeldElsewhere()
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, syncJitter: .none) { scene, account in
            try await elsewhere.hold(account.key, in: scene)
        }
        let room = open.rooms[0]
        let account = open.account.key
        let coordinator = try #require(open.composition.process?.runtime.coordinator)
        open.scene.transport.answer(.get, Self.contextPath(room, Self.far), status: 200, body: Self.farContext)
        open.window.navigate(to: .event(account, room, Self.far, .main))
        await Self.passDeadlines(of: open) { Self.settled(Self.focus(of: open), on: Self.far) }
        let firstWait = Self.focus(of: open)
        elsewhere.release()
        await open.waitUntilOwned()
        await Self.untilFocus(of: open) { $0 == .placing(Self.far) }
        var changes = coordinator.stateChanges().makeAsyncIterator()
        open.scene.holdSealingReads(of: account)
        await coordinator.yield(account, reason: .requested)
        await Self.next(&changes, of: account) { if case .yielding = $0 { true } else { false } }
        await Self.passDeadlines(of: open) { Self.settled(Self.focus(of: open), on: Self.far) }
        let secondWait = Self.focus(of: open)
        let contextsWhileWaiting = open.scene.transport.count(.get, Self.contextPath(room, Self.far))

        // Act
        open.scene.openSealingReads(of: account)
        await Self.next(&changes, of: account) { if case .owning = $0 { true } else { false } }
        await open.scene.settle { Self.shown(Self.far, in: room, of: open) || Self.ended(Self.focus(of: open), on: Self.far, framesIdle: open) }
        let focus = Self.focus(of: open)
        let contexts = open.scene.transport.count(.get, Self.contextPath(room, Self.far))
        let shown = Self.shown(Self.far, in: room, of: open)
        await open.close()

        // Assert
        #expect(firstWait == .waitingForOwner(Self.far))
        #expect(secondWait == .waitingForOwner(Self.far))
        #expect(contextsWhileWaiting == 0)
        #expect(focus == .placed(Self.far))
        #expect(contexts == 1)
        #expect(shown)
    }

    /// While another process owns the account, the lease answers the owner-only demands no scroll repeats in their own
    /// waiting shape, so the model waits for the owner and asks again, and sends nothing: a jump to date answers
    /// `focusedDate(.unavailable(.ownershipLost))` and a thread's first open `threadNotStarted(.ownershipLost)`.
    @Test func jumpToDateAndThreadStartWhileNotOwnedAnswerOwnershipLostAndSendNothing() async throws {
        // Arrange
        let elsewhere = HeldElsewhere()
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, syncJitter: .none) { scene, account in
            try await elsewhere.hold(account.key, in: scene)
        }
        let room = open.rooms[0]
        let pagination = open.session.surface.pagination
        let target = try VisibleItemTarget(20)

        // Act
        let jump = await Self.passingDeadlines(of: open) {
            await pagination.paginate(.focusDate(room, ServerInstant(milliseconds: 1_700_000_000_000), .forward))
        }
        let thread = await Self.passingDeadlines(of: open) {
            await pagination.paginate(.threadStart(room, root: Self.far, targetReplies: target))
        }
        let sent = open.scene.transport.paths(.get, prefix: "/_matrix/client/v1/rooms/\(room.rawValue)/")
        elsewhere.release()
        await open.close()

        // Assert
        #expect(jump == .focusedDate(.unavailable(.ownershipLost)))
        #expect(thread == .threadNotStarted(.ownershipLost))
        #expect(sent.isEmpty)
    }

    /// Settles the scene with the app's acquisition, blocked on the lock the other holder keeps, counted as rest (the
    /// only acquisition while the holder keeps it), so the scene passes its clock's deadlines (the app's escalation of
    /// its yield request) and runs frames until `done` holds, or fails at rest.
    static func passDeadlines(of open: OpenWindow, sourceLocation: SourceLocation = #_sourceLocation, until done: () -> Bool) async {
        await open.scene.settle(restingOn: [AppScene.storeLock], sourceLocation: sourceLocation, until: done)
    }

    /// Runs `demand` as a tracked task of the scene's clock and settles as `passDeadlines` does until it answered; its
    /// answer.
    static func passingDeadlines(
        of open: OpenWindow, _ demand: @escaping @MainActor () async -> PaginationResult
    ) async -> PaginationResult {
        let answered = AnsweredDemand()
        let asking: @MainActor () async -> PaginationResult = {
            let answer = await demand()
            answered.answer = answer
            return answer
        }
        let running = open.scene.time.activity.root("test.demand", operation: asking)
        await passDeadlines(of: open) { answered.answer != nil }
        return await running.value
    }

    /// Whether `focus` has an outcome for `event`: anything but placing it (or no timeline yet).
    static func settled(_ focus: EventFocus?, on event: EventId) -> Bool {
        guard let focus else {
            return false
        }
        return focus != .placing(event) && focus != .none
    }

    /// Whether the navigation reported `event` of `room` shown (PN-S40).
    static func shown(_ event: EventId, in room: RoomId, of open: OpenWindow) -> Bool {
        open.scene.milestones.milestones.contains(.eventShown(room: room, event: event))
    }

    /// Whether the focus ended in a way after which nothing more happens: an outcome other than placing anything or
    /// waiting for the owner, and either not `event` placed or, with `event` placed, no frame wanted any more (so a
    /// watch that stopped can no longer report it shown).
    static func ended(_ focus: EventFocus?, on event: EventId, framesIdle open: OpenWindow) -> Bool {
        guard let focus else {
            return false
        }
        switch focus {
        case EventFocus.none, .placing, .waitingForOwner:
            return false
        case .placed(let placed) where placed == event:
            return !(open.scene.frames.sources.last?.running ?? false)
        case .placed, .notFound, .forbidden, .unavailable, .storeFailed:
            return true
        }
    }

    /// The focus state of the window's timeline.
    static func focus(of open: OpenWindow) -> EventFocus? {
        open.window.timeline.model?.focus
    }

    /// Returns once the focus state of `open`'s timeline satisfies `done`, woken by each change of it; no frame runs.
    static func untilFocus(of open: OpenWindow, _ done: @escaping @MainActor (EventFocus?) -> Bool) async {
        while !done(focus(of: open)), !Task.isCancelled {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = focus(of: open)
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }

    /// Returns at the next ownership change of `account` that `wanted` accepts.
    static func next(
        _ changes: inout TrackedStream<OwnershipChange>.Iterator, of account: AccountKey, _ wanted: (OwnershipState) -> Bool
    ) async {
        while let change = await changes.next(isolation: #isolation) {
            if change.account == account, wanted(change.state) {
                return
            }
        }
    }

    /// The path of `/context` for `event` in `room`, as the wire sees it.
    static func contextPath(_ room: RoomId, _ event: EventId) -> String {
        "/_matrix/client/v3/rooms/\(room.rawValue)/context/\(event.rawValue)"
    }

    /// The server's `/context` answer for the original of the stored edit: the message alone, with tokens on both sides.
    static let farOriginalContext = #"""
        {"event":{"event_id":"$far-original:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1690000000000,"content":{"msgtype":"m.text","body":"lunch at noon"}},"events_before":[],"events_after":[],\#
        "start":"orig-start","end":"orig-end","state":[]}
        """#

    /// The server's `/context` answer for `far`: the event alone, with tokens on both sides.
    static let farContext = #"""
        {"event":{"event_id":"$far:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1690000000000,"content":{"msgtype":"m.text","body":"far back"}},"events_before":[],"events_after":[],\#
        "start":"far-start","end":"far-end","state":[]}
        """#
}

/// The account's lock held by another holder (a test host, as another process would), until released.
@MainActor
private final class HeldElsewhere {
    /// The scene and its holder while held.
    private var held: HeldLease?

    /// A holder of nothing.
    init() {}

    /// Takes `account`'s lock in `scene`'s data root, as a test host does.
    func hold(_ account: AccountKey, in scene: AppScene) async throws {
        held = HeldLease(scene: scene, holder: try await scene.holdLeaseAsForeignProcess(of: account, as: .host))
    }

    /// Lets the lock go.
    func release() {
        guard let held else {
            return
        }
        self.held = nil
        held.scene.release(held.holder)
    }
}

/// A foreign lease held in a scene.
@MainActor
private struct HeldLease {
    /// The scene.
    let scene: AppScene
    /// The holder.
    let holder: ForeignLeaseHolder
}

/// The answer of a demand a test runs as a tracked task, once it came.
@MainActor
private final class AnsweredDemand {
    /// The answer; none yet.
    var answer: PaginationResult?

    /// No answer yet.
    init() {}
}
