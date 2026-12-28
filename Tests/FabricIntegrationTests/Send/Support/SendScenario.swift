import FabricCore
import FabricJSON
import FabricRichText
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// The server's view of a room for the send tests' oracles: tuwunel's own history, read with `/messages` as Alice (or the
/// operator, for the admin room) and paged to the start (DC 20.2: exactly once, in queue order, identical transaction IDs).
extension EngineFixture {
    /// Every event of `room` the server holds, oldest first.
    func history(of room: RoomId) async throws -> [ServerEvent] {
        try await history(of: room, as: net.alice)
    }

    /// Every event of `room` the server holds, oldest first, read as `reader` (a member of the room: the server's
    /// operator for its admin room, which Alice never joins).
    func history(of room: RoomId, as reader: TestAccount) async throws -> [ServerEvent] {
        var collected: [ServerEvent] = []
        var from: String?
        repeat {
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let response = try await net.server.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: query), as: reader
            ).requiring(status: 200..<300, path: "messages")
            let root = try response.document().root
            collected += try root.member("chunk").elements().map { try ServerEvent(json: $0) }
            from = try root.decodeIfPresent(String.self, at: "end")
        } while from != nil
        return collected.reversed()
    }

    /// The events Alice sent into `room` of `type`, oldest first.
    func sent(_ type: String, in room: RoomId) async throws -> [ServerEvent] {
        try await history(of: room).filter { $0.sender == alice && $0.type == type }
    }

    /// The rooms Alice is joined to, as the server reports them.
    func joinedRooms() async throws -> [String] {
        let response = try await net.server.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/joined_rooms"), as: net.alice)
            .requiring(status: 200..<300, path: "joined_rooms")
        return try response.document().root.decode([String].self, at: "joined_rooms")
    }

    /// The members the server reports joined to `room`.
    func joinedMembers(of room: RoomId) async throws -> Set<String> {
        let response = try await net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/joined_members"), as: net.alice
        ).requiring(status: 200..<300, path: "joined_members")
        return Set(try response.document().root.member("joined").members().map(\.key.rawValue))
    }

    /// The bytes the server serves for `uri`.
    func download(_ uri: MxcUri) async throws -> Data {
        let response = try await net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v1/media/download/\(uri.server.rawValue)/\(uri.mediaId)"), as: net.alice
        ).requiring(status: 200..<300, path: "download")
        return response.body
    }
}

/// One event as the server serves it.
struct ServerEvent: Sendable, Equatable {
    let id: String
    let type: String
    let sender: UserId
    let content: JSONValue
    /// `unsigned.transaction_id`, on Alice's own events.
    let transaction: String?

    /// Decodes one event of a `/messages` chunk.
    init(json: JSONView) throws {
        id = try json.decode(String.self, at: "event_id")
        type = try json.decode(String.self, at: "type")
        sender = try json.decode(UserId.self, at: "sender")
        content = try json.member("content").value()
        transaction = try json["unsigned"]?.decodeIfPresent(String.self, at: "transaction_id")
    }

    /// The content's `body`, when it has a string one.
    var body: String? {
        guard case .object(let object) = content, case .string(let text) = object["body"] else {
            return nil
        }
        return text
    }
}

/// Commands the send tests submit.
extension SendRoomEventCommand {
    /// The same correction that Save records before the server assigns the message an event ID.
    func correction(_ text: String, by own: UserId) throws -> SendRoomEventCommand {
        try ComposerContent.command(
            room: room, own: own, document: RichDocument(blocks: [.paragraph([.text(text)])]), msgtype: .text,
            mode: .edit(.pending(transaction), mentions: DocumentMentions(users: [], room: .absent)), fallback: .root, names: NoMentionNames())
    }

    /// A text message into `room` with a fresh transaction ID.
    static func text(_ body: String, in room: RoomId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }
}

/// Reads of Alice's store the send tests assert on.
///
/// Every wait reads the store now and after each commit of the owner's writer (`SendOwner.untilCommitted`), never on
/// a timer and never against a deadline: a wait reads for an arrival or a terminal fact, and the test's `#expect`
/// checks what it found. An arrival wait also ends at a phase that needs the user, so a send that failed fails the test
/// at once even while sync's long poll keeps the work from going idle. A fact only sync brings is read with sync off
/// after a sync pass (`SendRun.syncPass(_:)`), so its absence fails at idle.
extension SendOwner {
    /// Runs the intent engine with sync off, syncs once (`SendRun.syncPass(_:)`: the skeleton of a store that never
    /// synced, which lists Alice's rooms) and reads until the store shows Alice joined to every room of `rooms`, which
    /// fails at idle when the pass did not store a join.
    func awaitJoin(_ rooms: RoomId...) async throws {
        try await running(sync: .off) { run in
            try await run.syncPass("sync brings Alice's joins")
            _ = try await untilCommitted("Alice's joins are observed") { snapshot throws(StoreFailure) -> Bool? in
                for room in rooms where try EngineProbes.ownMembership(of: room, snapshot) != 1 {
                    return nil
                }
                return true
            }
        }
    }

    /// The phase of `transaction`'s row, or `nil` once the row is gone.
    func phase(_ transaction: TransactionId) async throws -> OutgoingPhase? {
        guard case .found(let record) = try await outgoing(transaction) else {
            return nil
        }
        return record.phase
    }

    /// The first phase of `transaction`'s row that satisfies `condition` (a missing row passes `nil`), read at the
    /// owner's commits. It ends only when `condition` holds or, with sync off, when the work goes idle first: a wait for
    /// an arrival goes through `waitForArrival` or `waitForSent`, which also end at a phase that needs the user.
    @discardableResult
    func waitForPhase(_ transaction: TransactionId, _ what: String, _ condition: @escaping @Sendable (OutgoingPhase?) -> Bool) async throws -> OutgoingPhase? {
        try await untilCommitted(what) { snapshot throws(StoreFailure) -> PhaseReading? in
            let phase: OutgoingPhase? =
                switch try OutgoingRows.record(of: transaction, in: snapshot) {
                case .found(let record): record.phase
                case .noRow: nil
                }
            return condition(phase) ? PhaseReading(phase: phase) : nil
        }.phase
    }

    /// The first phase of `transaction`'s row that `arrival` accepts (a missing row passes `nil`), read at the owner's
    /// commits. It also ends, at once, when the send can no longer get there without the test acting, which a commit
    /// wait cannot tell while sync's long poll keeps the work from going idle (without these stops a send that failed
    /// would hold the test until the runner's watchdog):
    /// - the row (of any kind, a redaction too) or another item of its room needs the user
    ///   (`SendPhaseWaitFailure.needsUser`, `.parked`): nothing moves it on without a new command, and a row behind it
    ///   in the room's serial lane never starts;
    /// - an intent of the owner's engine sleeps a retry timer (`SendPhaseWaitFailure.retrying`): only the test moves the
    ///   fixture's clocks, so the attempt that failed is never made again.
    @discardableResult
    func waitForArrival(_ transaction: TransactionId, _ what: String, _ arrival: @escaping @Sendable (OutgoingPhase?) -> Bool) async throws -> OutgoingPhase? {
        let readers = self.readers
        let repository = self.repository
        let end = try await endingAtRetry(what) {
            try await self.untilCommittedReading(what) { () async throws(StoreFailure) -> ArrivalEnd? in
                let row = try await readers.read { snapshot throws(StoreFailure) in try OutgoingRows.record(of: transaction, in: snapshot) }.value
                switch row {
                case .noRow:
                    return arrival(nil) ? .arrived(nil) : nil
                case .found(let record) where arrival(record.phase):
                    return .arrived(record.phase)
                case .found(let record):
                    return try await Self.stuck(in: record.room, waiting: transaction, repository).map { .stuck($0) }
                }
            }
        }
        switch end {
        case .arrived(let phase):
            return phase
        case .stuck(let item):
            throw item.failure(what)
        }
    }

    /// Waits until `transaction`'s row is `sent` or gone (placed by sync), read at the owner's commits; it ends at once
    /// with a `SendPhaseWaitFailure` when the send needs the user or backs off first (`waitForArrival`), sync on or off.
    @discardableResult
    func waitForSent(_ transaction: TransactionId, _ what: String) async throws -> OutgoingPhase? {
        try await waitForArrival(transaction, what) { isSent($0) || $0 == nil }
    }

    /// The event `transaction` was sent as, once it was sent (`waitForSent`): the row's `sent(event)`, or, when its echo
    /// was stored before the server's answer was recorded and the row went without ever reading `sent` (`SendRecording`:
    /// an echo already stored deletes the row), the store's link of the transaction to its event (`SentTransactions`,
    /// written whichever of the two comes second). A test that needs the event's ID reads it here, never from the phase
    /// alone: which of the echo and the answer comes first is the server's and the Mac's timing.
    func sentEvent(_ transaction: TransactionId, _ what: String) async throws -> EventId {
        let phase = try await waitForSent(transaction, what)
        if case .sent(let event)? = phase {
            return event
        }
        let readers = self.readers
        let linked = try await readers.read { snapshot throws(StoreFailure) in try SentTransactions.events(sentAs: [transaction], in: snapshot) }.value
        guard let event = linked[transaction] else {
            throw SentEventFailure.notSent(what, phase: phase.map { "\($0)" } ?? "no row")
        }
        return event
    }

    /// Waits until at least `count` room-event `PUT`s came back to the recorder (`SendRecorder.untilPuts(atLeast:)`)
    /// while reading `transaction`'s room at the owner's commits (`until(_:sending:_:reached:)`). A `PUT` that never
    /// comes would hold the recorder's wait until the runner's watchdog, sync on or off, so the wait also ends without
    /// it: at once with a `SendPhaseWaitFailure` when the row or another item of its room needs the user or an intent
    /// backs off (the stops of `waitForArrival`), and, with sync off, with `EngineCommitWaitFailure.idle` when the work
    /// went idle first. A count the recorder reached by then still wins: a `PUT` comes back before the commit that
    /// records its answer, so a test that waits for a refused `PUT` gets it.
    @discardableResult
    func untilPuts(atLeast count: Int, sending transaction: TransactionId, _ what: String) async throws -> CountWait {
        let recorder = setup.sender
        return try await until(what, sending: transaction) {
            await recorder.untilPuts(atLeast: count)
        } reached: {
            recorder.cameBackCount >= count ? CountWait.reached : nil
        }
    }

    /// Runs `wait` (a wait for a fact only `transaction`'s send brings about: a `PUT` the recorder counts, an upload the
    /// proxy swallows or holds) against the stops of `transaction`'s room (`untilStuck`), and cancels the side that
    /// loses. Such a wait has no end of its own, sync on or off: a send that fails, parks or backs off before the fact
    /// would hold it until the runner's watchdog, so the call ends then at once with the stop's failure
    /// (`SendPhaseWaitFailure`, or `EngineCommitWaitFailure.idle` with sync off). A fact already there when a stop
    /// ends the call still wins: `reached` reads it once more (the recorder's count, `proxy.pending()`), and its
    /// value, when it has one, is returned. With sync off the read at the owner's commits can end at idle as soon as
    /// the fact's request finished, before `wait` heard of it.
    @discardableResult
    func until<Value: Sendable>(
        _ what: String, sending transaction: TransactionId, _ wait: @escaping @Sendable () async throws -> Value,
        reached: @escaping @Sendable () async throws -> Value?
    ) async throws -> Value {
        let ended = await withTaskGroup(of: StuckRace<Value>.self, returning: StuckRace<Value>.self) { group in
            group.addTask {
                do {
                    return .waited(.success(try await wait()))
                } catch {
                    return .waited(.failure(error))
                }
            }
            group.addTask {
                do {
                    try await self.untilStuck(transaction, what)
                } catch {
                    return .stopped(error)
                }
            }
            let first = await group.next() ?? .stopped(EngineCommitWaitFailure.stoppedWaiting(what))
            group.cancelAll()
            return first
        }
        switch ended {
        case .waited(let result):
            return try result.get()
        case .stopped(let failure):
            if let value = try await reached() {
                return value
            }
            throw failure
        }
    }

    /// Reads `transaction`'s room at the owner's commits for a stop of its send, and ends only by throwing: the stops
    /// of `waitForArrival` without an arrival to wait for. At once with `SendPhaseWaitFailure.needsUser` or `.parked`
    /// when the row or another item of its room needs the user, with `.retrying` when an intent of the owner's engine
    /// sleeps its retry timer, and, with sync off, with `EngineCommitWaitFailure.idle` when the work went idle first. A
    /// gone row stops nothing (sync placed it, or it was cancelled). A test races it against a wait that has no end of
    /// its own (`until(_:sending:_:reached:)`, `SendRun.engineStopped(unlessStuck:_:)`).
    func untilStuck(_ transaction: TransactionId, _ what: String) async throws -> Never {
        let readers = self.readers
        let repository = self.repository
        let item = try await endingAtRetry(what) {
            try await self.untilCommittedReading(what) { () async throws(StoreFailure) -> StuckItem? in
                let row = try await readers.read { snapshot throws(StoreFailure) in try OutgoingRows.record(of: transaction, in: snapshot) }.value
                guard case .found(let record) = row else {
                    return nil
                }
                return try await Self.stuck(in: record.room, waiting: transaction, repository)
            }
        }
        throw item.failure(what)
    }

    /// Runs `wait` against a watch of the owner's engine: when, at a commit of the owner's writer once the work has
    /// reached its next waits (`Activity.quiescent()`, which returns while requests are on the wire), an intent sleeps
    /// its retry timer (`work.intent.retryTimer`, `retryDelay()`), the call ends at once with
    /// `SendPhaseWaitFailure.retrying`. The send waits never expect a retry the test does not drive, and with sync on
    /// nothing else would end the wait. A watch that ends at idle (sync off) or cancelled leaves `wait` to decide.
    private func endingAtRetry<Value: Sendable>(_ what: String, _ wait: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let clocks = fixture.net.clocks
        let feed = self.feed
        let owner = self
        let ended = await withTaskGroup(of: RetryRace<Value>.self, returning: RetryRace<Value>.self) { group in
            group.addTask {
                do {
                    return .ended(.success(try await wait()))
                } catch {
                    return .ended(.failure(error))
                }
            }
            group.addTask {
                do throws(CommitWaitFailure<Never>) {
                    return .retrying(
                        try await CommitWait.until(feed: feed, idle: clocks.activity) { () async throws(Never) -> Duration? in
                            await clocks.activity.quiescent()
                            return owner.retryDelay()
                        })
                } catch {
                    return .quiet
                }
            }
            while let next = await group.next() {
                switch next {
                case .quiet:
                    continue
                case .ended, .retrying:
                    group.cancelAll()
                    return next
                }
            }
            return .quiet
        }
        switch ended {
        case .ended(.success(let value)):
            return value
        case .ended(.failure(let failure)):
            throw failure
        case .retrying(let delay):
            throw SendPhaseWaitFailure.retrying(what, after: delay)
        case .quiet:
            throw EngineCommitWaitFailure.stoppedWaiting(what)
        }
    }

    /// The first item of `room` that needs the user as an unsent message, in display order: a `failed` or `blocked`
    /// phase, or an intent that parked (signed out, store unavailable, account restricted, a dependency failed) with
    /// its phase unchanged. Other redactions are left out, as the repository's `failedItems()` leaves them out: a
    /// refused one leaves the room's lane at once. The waited row `waited` is always read, whatever its kind: a refused
    /// redaction keeps its row `failed` and never reaches the arrival its wait names.
    private static func stuck(in room: RoomId, waiting waited: TransactionId, _ repository: OutgoingRepository) async throws(StoreFailure) -> StuckItem? {
        for item in try await repository.items(in: room) where item.kind != .redaction || item.transaction == waited {
            switch (item.phase, item.queue) {
            case (.failed, _), (.blocked, _), (.withdrawn, _):
                return StuckItem(transaction: item.transaction, stop: .phase(item.phase))
            case (_, .parked(let reason)):
                return StuckItem(transaction: item.transaction, stop: .parked(reason))
            case (.queued, _), (.waiting, _), (.uploading, _), (.sending, _), (.sent, _):
                continue
            }
        }
        return nil
    }

    /// The first terminal phase of `transaction`'s row, read at the owner's commits: `blocked`, `sent` or `failed`, or
    /// `nil` once the row is gone. Run with sync off, the wait fails at once when the work went idle first.
    func terminalPhase(_ transaction: TransactionId, _ what: String) async throws -> OutgoingPhase? {
        try await waitForPhase(transaction, what) { phase in
            switch phase {
            case .none, .blocked, .sent, .failed, .withdrawn: true
            case .queued, .waiting, .uploading, .sending: false
            }
        }
    }

    /// How `intent` settled, read now and again after each commit of the owner's writer: the settlement the engine
    /// commits, whether or not sync runs. It returns `.failed` without throwing, so a caller that goes on to a wait only
    /// the expected settlement ends (a peer's or sync's arrival) first `#require`s that settlement.
    ///
    /// An intent that backs off never settles until the test moves the fixture's clocks, and while sync runs its long
    /// poll keeps the work from going idle, so the wait also ends at once with `SendPhaseWaitFailure.retrying` when an
    /// intent of the owner's engine sleeps its retry timer (`endingAtRetry`); with sync off it fails at idle too.
    func settled(_ intent: IntentID, _ what: String) async throws -> IntentSettlement {
        try await endingAtRetry(what) {
            try await self.untilCommitted(what) { snapshot throws(StoreFailure) -> IntentSettlement? in
                switch try IntentRecords.header(of: intent, in: snapshot) {
                case .noRow: .gone
                case .found(let header): IntentSettlement(header.state)
                }
            }
        }
    }

    /// Waits until the server answered `intent`'s request: the intent waits for the store to show its effect
    /// (`awaitingObservation`) or has settled, read at the owner's commits. A test that confirms the effect through a
    /// sync pass (`SendRun.syncPass(_:)`) passes only after this, so the pass's answer holds the effect. Run with sync
    /// off, it fails at idle when the request never goes out, and at once at a retry timer (`endingAtRetry`).
    func untilAnswered(_ intent: IntentID, _ what: String) async throws {
        _ = try await endingAtRetry(what) {
            try await self.untilCommitted(what) { snapshot throws(StoreFailure) -> Bool? in
                switch try IntentRecords.header(of: intent, in: snapshot) {
                case .noRow: true
                case .found(let header): header.state == .pending ? nil : true
                }
            }
        }
    }

    /// The decoded payload of the send whose row is `transaction`.
    func payload(of transaction: TransactionId) async throws -> SendRoomEventPayload? {
        guard case .found(let record) = try await outgoing(transaction), case .found(let payload) = try await sendPayload(record.intent) else {
            return nil
        }
        return payload
    }
}

/// What nio reads back from a room's history.
extension NioPeer {
    /// The latest messages of `room` as nio pages them back (`/messages`), decrypting what it holds keys for; a
    /// room joined after an event was sent shows it here even when the join's sync timeline left it out.
    func messages(in room: RoomId) async throws -> [NioMessage] {
        let page = try await peer.send("room_messages", ["room": .string(room.rawValue), "limit": 100])
        return try page.member("events").elements().compactMap { event in
            guard let value = event["body"], !value.isNull, let body = try? value.string() else {
                return nil
            }
            return NioMessage(body: body, decrypted: try event.decode(Bool.self, at: "decrypted"))
        }
    }
}

/// One message nio read back.
struct NioMessage: Sendable, Equatable {
    let body: String
    let decrypted: Bool
}

/// One phase a `waitForPhase` read found, `nil` for a row that is gone.
struct PhaseReading: Sendable {
    let phase: OutgoingPhase?
}

/// Why a wait for an outgoing row's arrival ended without it.
enum SendPhaseWaitFailure: Error, Equatable {
    /// Before what the wait named (the `String`) arrived, `item`'s row (the waited row or another of its room) reached
    /// `phase`, which needs the user (`failed` or `blocked`).
    case needsUser(String, item: TransactionId, phase: OutgoingPhase)
    /// Before what the wait named arrived, `item`'s intent (the waited row's or another of its room) parked for
    /// `reason` with its phase unchanged.
    case parked(String, item: TransactionId, reason: ParkReason)
    /// Before what the wait named arrived, an intent of the owner's engine slept its retry timer, due `after` this
    /// much more of the fixture's clocks, which the waiting test does not move.
    case retrying(String, after: Duration)
}

/// How `SendOwner.waitForArrival(_:_:_:)` ended.
private enum ArrivalEnd: Sendable {
    /// The row reached a phase the wait accepts (`nil`: it is gone).
    case arrived(OutgoingPhase?)
    /// An item of the row's room needs the user first.
    case stuck(StuckItem)
}

/// An outgoing item that needs the user.
private struct StuckItem: Sendable {
    let transaction: TransactionId
    /// Why it waits for the user.
    let stop: SendStop

    /// The failure that ends the wait named `what` at this item.
    func failure(_ what: String) -> SendPhaseWaitFailure {
        switch stop {
        case .phase(let phase): .needsUser(what, item: transaction, phase: phase)
        case .parked(let reason): .parked(what, item: transaction, reason: reason)
        }
    }
}

/// Why an outgoing item waits for the user.
private enum SendStop: Sendable {
    /// Its phase says so (`failed` or `blocked`).
    case phase(OutgoingPhase)
    /// Its intent parked for this reason.
    case parked(ParkReason)
}

/// How the first side of `SendOwner.until(_:sending:_:reached:)` ended.
private enum StuckRace<Value: Sendable>: Sendable {
    /// The wait ended so.
    case waited(Result<Value, any Error>)
    /// The read for a stop of the send ended so (`SendOwner.untilStuck`, which only throws).
    case stopped(any Error)
}

/// How one side of `SendOwner.endingAtRetry(_:_:)` ended.
private enum RetryRace<Value: Sendable>: Sendable {
    /// The wait ended so.
    case ended(Result<Value, any Error>)
    /// An intent sleeps its retry timer, due after this much more of the fixture's clocks.
    case retrying(Duration)
    /// The watch ended without finding one (idle with sync off, or cancelled): the wait decides.
    case quiet
}

/// How an intent ended, as the store shows it.
enum IntentSettlement: Sendable, Equatable {
    /// Succeeded and kept for display.
    case succeeded
    /// Failed for good.
    case failed
    case parked
    /// Its row is gone: succeeded and deleted, or cancelled.
    case gone

    /// The settlement of an intent in `state`, `nil` while it is still live.
    init?(_ state: IntentState) {
        switch state {
        case .succeeded: self = .succeeded
        case .failed: self = .failed
        case .parked: self = .parked
        case .cancelled: self = .gone
        case .pending, .awaitingObservation: return nil
        }
    }
}

func isSent(_ phase: OutgoingPhase?) -> Bool {
    guard case .sent = phase else {
        return false
    }
    return true
}

/// A send a test waited for that the store does not show as sent.
enum SentEventFailure: Error {
    /// `what` is neither `sent` nor linked to an event; its row read `phase`.
    case notSent(String, phase: String)
}
