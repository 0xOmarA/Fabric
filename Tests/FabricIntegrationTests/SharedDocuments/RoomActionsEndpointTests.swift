import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// The account's room actions Mark as Unread, Pin, Unpin, Move to Low Priority and Remove from Low Priority through
/// the production runtime (`ProcessRuntime` over tuwunel; `read_markers.md` "Unread markers", `tags.md`, `tags.yaml`):
/// `RoomActions` writes to the account's inbox, its owner imports and sends the edits, and tuwunel's copy, read straight
/// from the server once each action has ended, is the oracle of what landed; the proxy's log says which requests
/// carried it.
///
/// Nothing here waits on the clock: each step waits, at every commit of the owner's feed, until every command the
/// actions submitted has ended and the store holds the server's echo of the result (`ActionSettling`); the test's time
/// limit only ends a run that never gets there.
@Suite(.serialized, .scratchDirectory)
struct RoomActionsEndpointTests {
    /// Mark as Unread lands `{"unread": true}` through `PUT .../account_data/m.marked_unread`; Pin at 0.25 lands
    /// `m.favourite` with that order; Move to Low Priority on the pinned room deletes `m.favourite` and puts
    /// `m.lowpriority`; Pin on that Low Priority room deletes `m.lowpriority` again; Remove from Low Priority and Unpin
    /// delete their tags; a removal of a tag the room does not hold sends no request.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(1)))
    func roomActionsReachTheTagAndMarkerEndpoints() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("actions")
            let room = try await scenario.emojiRoom(as: device)
            let runtime = try scenario.processRuntime()
            let changes = runtime.coordinator.stateChanges()
            let running = Task { await runtime.run() }
            let owner = try await Self.owner(of: device, in: runtime, changes: changes)
            let submitted = RecordingSubmitter(base: owner.submitter)
            let actions = RoomActions(
                user: device.user.userID, readers: owner.readers,
                echoes: OutgoingRepository(readers: owner.readers, submissions: OutgoingSubmissions(), inbox: .none), feed: owner.feed,
                commands: submitted,
                sends: SendSubmitter(submitter: submitted, submissions: OutgoingSubmissions()),
                owner: OwnerAccess(
                    account: device.account.key, coordinator: runtime.coordinator, attention: scenario.environment.attention,
                    time: scenario.environment.time, feed: owner.feed))
            let settling = ActionSettling(readers: owner.readers, feed: owner.feed, room: room, user: device.user.userID, submitted: submitted)
            let quarter = try TagOrder(try JSONNumber("0.25"))
            let half = try TagOrder(try JSONNumber("0.5"))

            // Act
            try await actions.markUnread(room)
            try await settling.untilMarkedUnread()
            let marked = try await scenario.markedUnread(of: room, as: device)
            try await actions.pin(room, order: quarter)
            try await settling.untilTags(ServerRoomTags(["m.favourite": 0.25]))
            let pinned = try await scenario.roomTags(of: room, as: device)
            try await actions.moveToLowPriority(room)
            try await settling.untilTags(ServerRoomTags(["m.lowpriority": nil]))
            let moved = try await scenario.roomTags(of: room, as: device)
            try await actions.pin(room, order: half)
            try await settling.untilTags(ServerRoomTags(["m.favourite": 0.5]))
            let pinnedAgain = try await scenario.roomTags(of: room, as: device)
            try await actions.unpin(room)
            try await settling.untilTags(ServerRoomTags([:]))
            let unpinned = try await scenario.roomTags(of: room, as: device)
            try await actions.moveToLowPriority(room)
            try await settling.untilTags(ServerRoomTags(["m.lowpriority": nil]))
            try await actions.removeFromLowPriority(room)
            try await settling.untilTags(ServerRoomTags([:]))
            let cleared = try await scenario.roomTags(of: room, as: device)
            let requests = try await scenario.roomActionRequests(in: room, by: device)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(marked?["unread"] == .bool(true))
            #expect(pinned == ServerRoomTags(["m.favourite": 0.25]))
            #expect(moved == ServerRoomTags(["m.lowpriority": nil]))
            #expect(pinnedAgain == ServerRoomTags(["m.favourite": 0.5]))
            #expect(unpinned == ServerRoomTags([:]))
            #expect(cleared == ServerRoomTags([:]))
            #expect(requests == ["PUT m.marked_unread": 1, "PUT m.favourite": 2, "DELETE m.favourite": 2, "PUT m.lowpriority": 2, "DELETE m.lowpriority": 2])
        }
    }

    /// The runtime of `device` once `runtime` owns it, from the ownership changes `changes` (subscribed before the
    /// runtime ran, so the change to owning is never missed).
    private static func owner(of device: RuntimeDevice, in runtime: ProcessRuntime, changes: AsyncStream<OwnershipChange>) async throws
        -> AccountRuntime
    {
        for await change in changes where change.account == device.account.key {
            guard case .owning = change.state else {
                continue
            }
            guard let owner = await runtime.coordinator.runtime(of: device.account.key) else {
                continue
            }
            return owner
        }
        throw RoomActionsTestError.neverOwned
    }
}

/// Why the room actions' test stopped.
enum RoomActionsTestError: Error, Equatable {
    /// The runtime ended its ownership changes without owning the account.
    case neverOwned
    /// The owner's feed ended before the actions settled.
    case feedEnded
    /// A command the actions submitted ended without reaching the server (failed or cancelled).
    case commandEnded(IntentState)
}

/// The commands the room actions submitted, passed on to the owner's own submitter: the test follows each one's intent
/// (an imported command's intent takes the command's ID).
final class RecordingSubmitter: CommandSubmitter {
    /// The owner's submitter.
    private let base: InboxCommandSubmitter
    /// The intents of the commands submitted so far.
    private let recorded = Mutex<[IntentID]>([])

    /// A submitter passing commands on to `base`.
    init(base: InboxCommandSubmitter) {
        self.base = base
    }

    /// The intents of the commands submitted so far, in submission order.
    var intents: [IntentID] {
        recorded.withLock { $0 }
    }

    /// Submits `command` through the owner's submitter and records its intent.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        let receipt = try await base.submit(command)
        recorded.withLock { $0.append(IntentID(receipt.id)) }
        return receipt
    }
}

/// Waits until the room actions settled, reading the owner's store again at every commit of its feed: every command
/// submitted so far has ended (its intent is gone or kept as succeeded) and the store shows the result the server
/// echoed through `/sync`. The store learns tags only from that echo, and the import writes the marked-unread flag in
/// the transaction that creates its intent, so neither condition can hold before the import or while a command still
/// runs; a command that failed ends the wait at once.
struct ActionSettling: Sendable {
    /// The owner's readers.
    let readers: ReaderPool
    /// The owner's feed.
    let feed: ChangeFeed
    /// The room acted on.
    let room: RoomId
    /// The account's user.
    let user: UserId
    /// The commands submitted.
    let submitted: RecordingSubmitter

    /// Returns once the room's flag reads `yes` and every command submitted ended.
    func untilMarkedUnread() async throws {
        let room = room
        let user = user
        try await until { snapshot throws(StoreFailure) -> Bool in
            guard case .counted(let counts) = try UnreadRead.counts(of: room, account: user, in: snapshot) else {
                return false
            }
            return counts.markedUnread == .yes
        }
    }

    /// Returns once the store's tags of the room, from the server's echo, equal `expected` and every command submitted
    /// ended.
    func untilTags(_ expected: ServerRoomTags) async throws {
        let room = room
        try await until { snapshot throws(StoreFailure) -> Bool in
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return ServerRoomTags(stored: summary.tags) == expected
        }
    }

    /// Returns once `shows` holds in the same snapshot that finds every submitted command ended.
    private func until(_ shows: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool) async throws {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while true {
            switch try await progress(shows) {
            case .settled: return
            case .failed(let state): throw RoomActionsTestError.commandEnded(state)
            case .running: break
            }
            guard await wakeups.next() != nil else {
                throw RoomActionsTestError.feedEnded
            }
            _ = subscription.drain()
        }
    }

    /// Where the actions stand in one snapshot.
    private func progress(_ shows: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool) async throws -> Settling {
        let intents = submitted.intents
        return try await readers.read { snapshot throws(StoreFailure) -> Settling in
            for intent in intents {
                guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) else {
                    continue
                }
                switch header.state {
                case .succeeded: continue
                case .failed, .cancelled: return .failed(header.state)
                case .pending, .awaitingObservation, .parked: return .running
                }
            }
            return try shows(snapshot) ? .settled : .running
        }.value
    }
}

/// Where the room actions stand.
enum Settling: Sendable {
    /// Every command ended and the store shows the result.
    case settled
    /// A command ended without reaching the server.
    case failed(IntentState)
    /// Not yet.
    case running
}

/// A room's tags as tuwunel's `GET .../tags` answers them, or as the store holds the server's echo: each tag's name and
/// its `order`, when it has a number.
struct ServerRoomTags: Sendable, Equatable {
    /// The orders by tag name.
    let orders: [String: Double?]

    /// Tags from their orders.
    init(_ orders: [String: Double?]) {
        self.orders = orders
    }

    /// The tags of a `GET .../tags` body.
    init(body: JSONObject) {
        guard case .object(let tags)? = body["tags"] else {
            orders = [:]
            return
        }
        var orders: [String: Double?] = [:]
        for member in tags.members {
            guard case .object(let entry) = member.value, case .number(let order)? = entry["order"] else {
                orders[member.key.rawValue] = .some(nil)
                continue
            }
            orders[member.key.rawValue] = order.double()
        }
        self.orders = orders
    }

    /// The tags the store holds from the room's synced `m.tag`.
    init(stored tags: RoomTags) {
        var orders: [String: Double?] = [:]
        for entry in tags.entries {
            orders[entry.name.wireValue] = .some(entry.order.flatMap(Double.init))
        }
        self.orders = orders
    }
}

extension RuntimeScenario {
    /// `device`'s user's tags on `room` as tuwunel holds them, read straight from the server.
    func roomTags(of room: RoomId, as device: RuntimeDevice) async throws -> ServerRoomTags {
        let path = GetRoomTags(userId: device.user.userID, roomId: room).target
        let response = try await instance.request(RawAdminRequest(method: .get, path: path), as: device.user)
        return ServerRoomTags(body: try JSONObject(json: try response.requiring(status: 200..<300, path: path).document().root))
    }

    /// The tag and marked-unread writes of `device` on `room` that reached the server through the proxy with `device`'s
    /// own access token, counted by method and the path's last segment.
    func roomActionRequests(in room: RoomId, by device: RuntimeDevice) async throws -> [String: Int] {
        let user = device.user.userID.rawValue
        let base = "/_matrix/client/v3/user/\(user)/rooms/\(room.rawValue)/"
        var counts: [String: Int] = [:]
        for entry in try await proxy.log() where entry.accessToken == device.user.accessToken && entry.method != "GET" {
            guard let path = entry.path.removingPercentEncoding, path.hasPrefix(base) else {
                continue
            }
            let rest = path.dropFirst(base.count)
            guard rest.hasPrefix("tags/") || rest == "account_data/m.marked_unread" else {
                continue
            }
            let last = rest.split(separator: "/").last.map(String.init) ?? ""
            counts["\(entry.method) \(last)", default: 0] += 1
        }
        return counts
    }
}
