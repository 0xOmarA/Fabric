package import FabricAPI
package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// `sync.unignoreRefetch` (DC 9.9 "Ignored users"): after the account stops ignoring a person, fetches the events the
/// server withheld from one room while they were ignored and places them where they belong in the room's order.
///
/// The server leaves an ignored sender's messages out of `/sync`, `/messages` and `/context` and never sends them later
/// (spec `ignore_users.md`), so every stretch of the room's main sequence that the store filled while the person was
/// ignored lacks them: the live stream of that time, and history paged in then. The refetch pages `/messages` backward
/// from the stream position the store had reached when it started (`capture`), through every such stretch, until a page
/// reaches the `stop` event the unignore recorded (the oldest main event placed while the person was ignored), and
/// merges each page as a context batch: the events already placed hold their place, and each run of withheld events is
/// placed right before its newer neighbour in the page (`TimelineMerge`, DC 7.3). Every page also holds one placed event
/// it is known to sit next to (the oldest event of the page before, or for the first page the newest main event at
/// `capture` when the page holds no placed event), so a page never becomes an island. Relations, thread replies and
/// encrypted events are ordinary room events of the pages and are settled like any fetched page (`FetchedEventSettlement`:
/// decryption with the keys the device holds, bundles, redactions).
///
/// The work is bounded per room: at most `pageLimit` pages. A refetch that has not reached `stop` by then records a gap
/// (`GapCause.withheldWhileIgnored`) before the oldest event it placed, so the rest is paged in like any other history when
/// the user scrolls to it, and the refetch ends. Pages commit with origin `.pagination(trace, .unignoreRefetch(room))`,
/// which the notification ledger never presents: what the person sent while ignored is old news by then, so it adds
/// no notification, while unread counts follow the read position as for any placed event.
///
/// Each page commits in its own transaction and the payload moves on in the next, so a quit between the two pages the
/// same page again, which places nothing twice. `mustSucceed`, lane `.independent`, never parks; a refusal for good
/// (the account left the room) ends it.
///
/// ```swift
/// try kinds.register(UnignoreRefetchKind(sender: sender, account: key, writer: writer, settlement: settlement, time: time))
/// _ = try UnignoreRefetchKind.enqueue(room, stop: oldest, creator: creator, trace: trace, in: &txn)
/// ```
package struct UnignoreRefetchKind: IntentKind {
    /// `sync.unignoreRefetch`.
    package static var id: IntentKindID { IntentKindID("sync.unignoreRefetch") }
    /// The room's history must be whole again eventually.
    package static var profile: RetryProfile { .mustSucceed }
    /// The first step.
    package static var initialStep: UnignoreRefetchStep { .capture }
    /// Nothing waits for the user.
    package static var userParking: UserParking { .never }
    /// Independent of every lane.
    package static var permittedLanes: Set<LaneKind> { [.independent] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The most pages one refetch fetches (100 events each) before it leaves the rest to a gap.
    package static let pageLimit: Int64 = 20
    /// The `limit` of each page.
    static let pageSize: Int64 = 100

    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The writer of page commits.
    private let writer: FencedWriter
    /// The follow-up writes of placed events.
    private let settlement: FetchedEventSettlement
    /// The process's clocks.
    private let time: TimeSource

    /// A refetch kind for `account`'s store.
    package init(sender: any RequestSender, account: AccountKey, writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource) {
        self.sender = sender
        scope = .account(account)
        self.writer = writer
        self.settlement = settlement
        self.time = time
    }

    /// Queues a refetch of `room` that pages back until it reaches `stop`.
    package static func enqueue(_ room: RoomId, stop: EventId, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction)
        throws(StoreFailure) -> IntentID
    {
        let id = IntentID.random()
        let new = NewIntent<UnignoreRefetchKind>(
            id: id, payload: UnignoreRefetchPayload(intent: id, room: room, stop: stop, progress: .capturing),
            key: IdempotencyKey(kind: Self.id, naturalText: "unignore:\(room.rawValue):\(id.description)"), source: .internalWork,
            dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }

    /// The page is remote; the capture is local.
    package func placement(of step: UnignoreRefetchStep) -> StepPlacement {
        switch step {
        case .capture: .local(.ordinary)
        case .page: .remote(.idempotent, .response)
        }
    }

    /// Independent.
    package func lane(for payload: UnignoreRefetchPayload) -> Lane {
        .independent
    }

    /// `capture`: the stream position the pages start from and the newest main event, the first page's neighbour.
    package func runLocal(_ step: UnignoreRefetchStep, _ payload: UnignoreRefetchPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<UnignoreRefetchStep, UnignoreRefetchPayload>
    {
        guard case .capture = step else {
            return .failed(.localFault)
        }
        let from: PaginationToken? =
            switch try txn.streamPosition() {
            case .stored(let record):
                switch record.phase {
                case .streaming(let token): try? PaginationToken(token.rawValue)
                case .awaitingSkeleton: nil
                }
            case .notStarted: nil
            }
        guard case .interned(let roomNid) = try txn.lookup(payload.room) else {
            return .succeeded
        }
        let slots = TimelineSlots(room: payload.room, roomNid: roomNid)
        guard let main = try slots.mainSequence(txn), let newest = try slots.newestEvent(of: main, txn)?.event,
            case .interned(let newestID) = try txn.identifier(of: newest)
        else {
            return .succeeded
        }
        return .next(.page, payload.at(.paging(RefetchPoint(from: from, neighbour: .newestAtCapture(newestID), pages: 0))))
    }

    /// `page`: one page from the recorded point, committed.
    package func runRemote(_ step: UnignoreRefetchStep, _ payload: UnignoreRefetchPayload, trace: TraceID) async throws(RemoteFailure)
        -> UnignoreRefetchResponse
    {
        guard case .page = step, case .paging(let point) = payload.progress else {
            throw .classified(.localFault)
        }
        let request = GetRoomEvents(
            roomId: payload.room, dir: .b, from: point.from, to: nil, limit: Self.pageSize, filter: "{\"lazy_load_members\":true}")
        let received: Received<GetRoomEventsResponse>
        do {
            received = try await sender.read(request, scope: scope, options: ReadOptions(base: SendOptions(priority: .prefetch, trace: trace)))
        } catch {
            switch error.failureClass {
            case .permanent: return .finished
            case .some(let failureClass): throw .classified(failureClass)
            case .none: throw .classified(.outcomeUnknown)
            }
        }
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        do {
            return try await writer.write(.pagination(trace, .unignoreRefetch(payload.room)), context: context) { txn throws(StoreFailure) in
                try Self.commit(received.value, of: payload, at: point, settlement: settlement, in: &txn)
            }.value
        } catch {
            throw .classified(error.failureClass(under: .salvageReadOnly))
        }
    }

    /// Moves to the next page or ends.
    package func record(
        _ step: UnignoreRefetchStep, _ response: UnignoreRefetchResponse, _ payload: UnignoreRefetchPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<UnignoreRefetchStep, UnignoreRefetchPayload> {
        switch response {
        case .finished: .succeeded
        case .continuing(let next): .next(.page, payload.at(.paging(next)))
        }
    }

    /// Never asked: a refusal is answered in `runRemote`.
    package func interpret(_ rejection: ErrorCode, at step: UnignoreRefetchStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the read is confirmed by its response.
    package func verify(_ step: UnignoreRefetchStep, _ payload: UnignoreRefetchPayload, trace: TraceID) async
        -> VerificationOutcome<UnignoreRefetchResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: UnignoreRefetchStep, _ payload: UnignoreRefetchPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// A page is simply requested again: placing it twice places nothing new.
    package func resumption(of step: UnignoreRefetchStep) -> Resumption<UnignoreRefetchStep> {
        .resendCommittedBytes
    }

    /// The commit of one page: merged with its neighbour inside the room's savepoint and settled, then the point the next
    /// page starts from, or the end when the page reached `stop` or the start of the room, or used the last page allowed.
    static func commit(
        _ response: GetRoomEventsResponse, of payload: UnignoreRefetchPayload, at point: RefetchPoint, settlement: FetchedEventSettlement,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> UnignoreRefetchResponse {
        let room = payload.room
        let slots = TimelineSlots(room: room, roomNid: try txn.intern(room))
        let sorted = ReceivedRoomEvents(response.chunk, room: room, wireOrder: .newestFirst, arrival: .pagination)
        let end = response.end.flatMap { try? PaginationToken($0) }
        let pages = point.pages + 1
        guard let oldest = sorted.events.first else {
            guard let end, end != point.from, pages < pageLimit else {
                return .finished
            }
            return .continuing(RefetchPoint(from: end, neighbour: point.neighbour, pages: pages))
        }
        guard let batch = try batch(of: sorted, neighbour: point.neighbour, slots: slots, in: txn) else {
            return .finished
        }
        do {
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let outcome = try TimelineMerge.apply(batch, at: .island(focus: oldest.id), evidence: .none, in: &txn)
                try settlement.afterMerge(outcome, of: sorted, members: response.state ?? [], in: &txn)
            }
        } catch {
            guard case .isolatable = error.scope else {
                throw error
            }
            return .finished
        }
        guard let end, try !reached(payload.stop, by: sorted, slots: slots, in: txn) else {
            return .finished
        }
        guard pages < pageLimit else {
            try recordGap(before: oldest.id, backward: end, slots: slots, in: &txn)
            return .finished
        }
        return .continuing(RefetchPoint(from: end, neighbour: .olderPage(oldest.id), pages: pages))
    }

    /// The page's events with its placed neighbour: after them the oldest event of the page before; before them, when
    /// none of the page is placed yet, the newest main event at `capture`, which every event of such a first page is newer
    /// than (a page that held it, or anything older, would hold a placed event). `nil` when nothing of the batch is placed,
    /// so the merge could only make an island the room's views never reach.
    private static func batch(
        of sorted: ReceivedRoomEvents, neighbour: RefetchNeighbour, slots: TimelineSlots, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> ServerOrderedBatch? {
        let ids = Set(sorted.ids)
        var anyPlaced = false
        for event in sorted.events where try placedNid(of: event.id, slots: slots, in: txn) != nil {
            anyPlaced = true
            break
        }
        var events = sorted.events
        switch neighbour {
        case .olderPage(let newer) where !ids.contains(newer):
            if let stored = try storedEvent(newer, slots: slots, in: txn) {
                events.append(stored)
                anyPlaced = true
            }
        case .newestAtCapture(let older) where !anyPlaced && !ids.contains(older):
            if let stored = try storedEvent(older, slots: slots, in: txn) {
                events.insert(stored, at: 0)
                anyPlaced = true
            }
        case .olderPage, .newestAtCapture:
            break
        }
        guard anyPlaced else {
            return nil
        }
        do {
            return try ServerOrderedBatch(room: sorted.room, events: events, arrival: sorted.arrival, edges: .context(ContextEdges(start: nil, end: nil)))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a refetch page repeated an event"))
        }
    }

    /// Whether the page reached `stop`: it holds it, an event of the page now sits at or before it in its sequence, or
    /// `stop` is no longer placed (evicted), so nothing is left to reach.
    private static func reached(_ stop: EventId, by sorted: ReceivedRoomEvents, slots: TimelineSlots, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard !sorted.ids.contains(stop), let stopNid = try placedNid(of: stop, slots: slots, in: txn),
            let stopPosition = try slots.position(ofEvent: stopNid, txn)
        else {
            return true
        }
        for event in sorted.events {
            guard let nid = try placedNid(of: event.id, slots: slots, in: txn), let position = try slots.position(ofEvent: nid, txn) else {
                continue
            }
            if position.sequence == stopPosition.sequence, position.order <= stopPosition.order {
                return true
            }
        }
        return false
    }

    /// A gap right before `event` whose backward token is the last page's `end`: the stretch below it may still lack
    /// withheld events, and the room's pagination fills it when the user scrolls there.
    private static func recordGap(before event: EventId, backward: PaginationToken, slots: TimelineSlots, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard let nid = try placedNid(of: event, slots: slots, in: txn), let position = try slots.position(ofEvent: nid, txn) else {
            return
        }
        var run = MergeRun(slots: slots, meta: try slots.meta(txn), arrival: .pagination)
        let previous = try slots.item(before: position.order, in: position.sequence, txn)
        try run.recordGap(
            after: previous, in: position.sequence, role: position.role, tokens: GapTokens(backward: backward, forward: nil),
            cause: .withheldWhileIgnored, spacing: .adjacent, &txn)
        try run.coalesceTouchedGaps(&txn)
    }

    /// The event's integer when it is placed in a sequence of the room.
    private static func placedNid(of event: EventId, slots: TimelineSlots, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EventNid? {
        guard case .interned(let reference) = try txn.lookup(event), reference.container == slots.roomNid,
            try slots.position(ofEvent: reference.nid, txn) != nil
        else {
            return nil
        }
        return reference.nid
    }

    /// A placed event as a batch event, from its stored row.
    private static func storedEvent(_ event: EventId, slots: TimelineSlots, in txn: borrowing WriteTransaction) throws(StoreFailure) -> BatchEvent? {
        guard let nid = try placedNid(of: event, slots: slots, in: txn), let row = try txn.query(StoredBatchEventQuery.byNid, nid).first,
            let sender = try? UserId(row.sender), let type = try? EventType(row.type)
        else {
            return nil
        }
        return BatchEvent(
            id: event, sender: sender, type: type, category: row.stateKey.map { .state(StateKey($0)) } ?? .message,
            originTimestamp: ServerInstant(milliseconds: row.originTimestamp), decode: row.decode, raw: row.raw)
    }
}

/// The persisted state of one `sync.unignoreRefetch` intent.
package struct UnignoreRefetchPayload: IntentPayload {
    /// The intent's own ID.
    package let intent: IntentID
    /// The room.
    package let room: RoomId
    /// The oldest main event placed while the person was ignored, or the newest when none was: the pages go back to it.
    package let stop: EventId
    /// Where the refetch stands.
    package let progress: RefetchProgress

    /// A payload from its parts.
    package init(intent: IntentID, room: RoomId, stop: EventId, progress: RefetchProgress) {
        self.intent = intent
        self.room = room
        self.stop = stop
        self.progress = progress
    }

    /// Decodes `{intent, room, stop, progress}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), room: try json.decode(RoomId.self, at: "room"),
            stop: try json.decode(EventId.self, at: "stop"), progress: try json.decode(RefetchProgress.self, at: "progress"))
    }

    /// Encodes `{intent, room, stop, progress}`.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description), "room": room.jsonValue(), "stop": stop.jsonValue(), "progress": progress.jsonValue()]
    }

    /// The same refetch at another point.
    func at(_ progress: RefetchProgress) -> UnignoreRefetchPayload {
        UnignoreRefetchPayload(intent: intent, room: room, stop: stop, progress: progress)
    }
}

/// Where a refetch stands.
package enum RefetchProgress: Sendable, Hashable, JSONCodable {
    /// `capture` comes next.
    case capturing
    /// The next page starts here.
    case paging(RefetchPoint)

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "refetchProgress")
        switch (tagged.tag, tagged.parts.count) {
        case ("capturing", 0): self = .capturing
        case ("paging", 1): self = .paging(try RefetchPoint(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .capturing: ["capturing"]
        case .paging(let point): ["paging", point.jsonValue()]
        }
    }
}

/// The start of the next page: its `from` (absent: the newest end of the room), the placed event it sits next to, and the
/// pages already fetched.
package struct RefetchPoint: Sendable, Hashable, JSONCodable {
    /// The `from` token.
    let from: PaginationToken?
    /// The placed event the page sits next to.
    let neighbour: RefetchNeighbour
    /// The pages fetched so far.
    let pages: Int64

    /// A point from its parts.
    init(from: PaginationToken?, neighbour: RefetchNeighbour, pages: Int64) {
        self.from = from
        self.neighbour = neighbour
        self.pages = pages
    }

    /// Decodes `{from?, neighbour, pages}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        from = try json.decodeOptional(PaginationToken.self, at: "from")
        neighbour = try json.decode(RefetchNeighbour.self, at: "neighbour")
        pages = try json.decode(Int64.self, at: "pages")
    }

    /// Encodes `{from?, neighbour, pages}`.
    package func jsonValue() -> JSONValue {
        let fromMember: [JSONObject.Member] = from.map { [JSONObject.Member(key: "from", value: $0.jsonValue())] } ?? []
        return .object(
            JSONObject(
                members: fromMember + [
                    JSONObject.Member(key: "neighbour", value: neighbour.jsonValue()), JSONObject.Member(key: "pages", value: .number(JSONNumber(pages))),
                ]))
    }
}

/// The placed event a page is known to sit next to.
package enum RefetchNeighbour: Sendable, Hashable, JSONCodable {
    /// The newest main event when the refetch started: older than every event of a first page that holds no placed event.
    case newestAtCapture(EventId)
    /// The oldest event of the page before: newer than every event of this page.
    case olderPage(EventId)

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "refetchNeighbour")
        switch (tagged.tag, tagged.parts.count) {
        case ("newestAtCapture", 1): self = .newestAtCapture(try EventId(json: tagged.parts[0]))
        case ("olderPage", 1): self = .olderPage(try EventId(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .newestAtCapture(let event): ["newestAtCapture", event.jsonValue()]
        case .olderPage(let event): ["olderPage", event.jsonValue()]
        }
    }
}

/// The steps of `sync.unignoreRefetch`.
package enum UnignoreRefetchStep: String, IntentStep {
    /// Records the stream position and the newest main event.
    case capture
    /// One `/messages` page backward, committed.
    case page
}

/// What one page did.
package enum UnignoreRefetchResponse: Sendable, Equatable {
    /// More pages follow from this point.
    case continuing(RefetchPoint)
    /// The refetch is over.
    case finished
}

/// The stored columns of a placed event, for a batch.
private struct StoredBatchEventRow: SQLRowDecodable {
    /// The sender's user ID.
    let sender: String
    /// The outer type.
    let type: String
    /// The state key, for state events.
    let stateKey: String?
    /// `origin_server_ts`.
    let originTimestamp: Int64
    /// How far the envelope decoded.
    let decode: DecodeOutcome
    /// The stored bytes.
    let raw: [UInt8]

    /// Decodes `user_id, type, state_key, origin_ts, decode, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sender = try row.text(0)
        type = try row.text(1)
        stateKey = try row.optionalText(2)
        originTimestamp = try row.int64(3)
        decode = try row.code(DecodeOutcome.self, 4)
        raw = try row.blob(5)
    }
}

/// A stored event's columns by its integer.
private enum StoredBatchEventQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// Its columns.
    typealias Row = StoredBatchEventRow

    /// The SQL.
    var sql: StaticString {
        "SELECT u.user_id, e.type, e.state_key, e.origin_ts, e.decode, e.raw FROM event AS e JOIN user_ref AS u ON u.user_nid = e.sender_nid WHERE e.event_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
