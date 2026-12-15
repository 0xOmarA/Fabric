internal import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.notificationGapFill` (DC 7.4, PN 1.7.7): pages backward through a gap that PN's ledger placed after a
/// room's notification horizon, so the events hidden in it are evaluated before the room's notification state
/// is final. `mustSucceed`, lane `.independent`, never parks, run by whichever process owns the account (the
/// agent included), started in `GapPriority` order (`startOrder(in:)`, from PN's work rows) and at most two
/// pages in flight per account by `GapPriority` (`GapFillThrottle`).
///
/// The intent addresses its work only through its own ID (attack R3-INTEGRITY-04). Its one step, `page`,
/// asks `GapFillWorkSource.assignment(for:)` in a snapshot first: `.ended` (no work row carries the intent:
/// the gap was closed by another demand, PN's continuation rule ended the work, or coalescing merged the work
/// into another row) succeeds without a request. Otherwise it requests one batch backward from the assigned
/// gap, `to`-bounded, and commits the page in its own transaction with origin
/// `.pagination(trace, .notificationGapFill)`, inside the room's savepoint, after checking that the gap still
/// has the tokens the page used (else the page is stale and the next `page` follows the work row). PN's ledger
/// applies its continuation rule in that transaction.
///
/// Every end is visible on the gap row, never a terminal failure (attacks R3-INTEGRITY-07,
/// R3-NOTIFICATIONS-07): a definitive rejection, the progress rule's third non-progress page, and a merge that
/// throws an isolatable failure each make the gap `unavailable` and the intent succeeds; a closed gap or a
/// boundary succeeds it too. A page that moved nothing waits out the retry policy's backoff before the next,
/// and transient failures retry under `mustSucceed`. DC keeps no page count: the `deep` priority after two
/// pages is PN's (PN 1.7.7).
///
/// ```swift
/// try kinds.register(NotificationGapFillKind(exchange: exchange, readers: readers, work: notifyWork, throttle: throttle))
/// ```
package struct NotificationGapFillKind: IntentKind {
    /// `sync.notificationGapFill`.
    package static var id: IntentKindID { IntentKindID("sync.notificationGapFill") }
    /// The gap must be evaluated eventually.
    package static var profile: RetryProfile { .mustSucceed }
    /// The first step.
    package static var initialStep: GapFillStep { .page }
    /// Nothing waits for the user.
    package static var userParking: UserParking { .never }
    /// Independent of every lane.
    package static var permittedLanes: Set<LaneKind> { [.independent] }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// Page requests and commits.
    private let exchange: PageExchange
    /// The store's readers.
    private let readers: ReaderPool
    /// PN's work rows.
    private let work: any GapFillWorkSource
    /// The account-wide limit of pages in flight.
    private let throttle: GapFillThrottle

    /// A gap-fill kind over `exchange`, reading its assignments from `work`.
    package init(exchange: PageExchange, readers: ReaderPool, work: any GapFillWorkSource, throttle: GapFillThrottle) {
        self.exchange = exchange
        self.readers = readers
        self.work = work
        self.throttle = throttle
    }

    /// The page is a remote step confirmed by its response.
    package func placement(of step: GapFillStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent.
    package func lane(for payload: NotificationGapFillPayload) -> Lane {
        .independent
    }

    /// No local steps.
    package func runLocal(_ step: GapFillStep, _ payload: NotificationGapFillPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<GapFillStep, NotificationGapFillPayload>
    {
        .failed(.localFault)
    }

    /// Reads the assignment, requests one page of the assigned gap and commits it.
    package func runRemote(_ step: GapFillStep, _ payload: NotificationGapFillPayload, trace: TraceID) async throws(RemoteFailure)
        -> GapFillResponse
    {
        let found: AssignedGap
        do {
            let work = self.work
            found = try await readers.read { snapshot throws(StoreFailure) in
                switch try work.assignment(for: payload.intent, in: snapshot) {
                case .ended: return .ended
                case .assigned(let gap, let priority, let batch):
                    guard let target = try GapTargets.read(gap, in: snapshot) else {
                        return .gapGone
                    }
                    return .target(target, priority, batch)
                }
            }.value
        } catch {
            throw .classified(error.failureClass(under: .salvageReadOnly))
        }
        switch found {
        case .ended:
            return .ended
        case .gapGone:
            return .gapGone
        case .target(let target, _, _) where target.record.fill == .unavailable:
            return .committed(.unavailable)
        case .target(let target, let priority, let batch):
            return try await page(target, priority: priority, batch: batch, history: payload.history, trace: trace)
        }
    }

    /// Ends the intent at every visible end of the gap; continues with the next page otherwise.
    package func record(
        _ step: GapFillStep, _ response: GapFillResponse, _ payload: NotificationGapFillPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<GapFillStep, NotificationGapFillPayload> {
        switch response {
        case .ended, .gapGone, .committed(.closed), .committed(.unavailable):
            return .succeeded
        case .committed(.continuing(let history)):
            return .next(.page, payload.continuing(history))
        }
    }

    /// Never asked: rejections are recorded on the gap and returned as responses.
    package func interpret(_ rejection: ErrorCode, at step: GapFillStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: the page is confirmed by its response.
    package func verify(_ step: GapFillStep, _ payload: NotificationGapFillPayload, trace: TraceID) async
        -> VerificationOutcome<GapFillResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: GapFillStep, _ payload: NotificationGapFillPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// PN's work rows' order (`GapFillWorkSource.fillOrder(in:)`): the engine starts the fills of two-member rooms
    /// before those of highlighted batches, those before the rest, and a deep walk's next page after every other
    /// gap's first pages, rather than the fills created first (PN-S48, DC 7.4).
    package func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder {
        .ranked(try work.fillOrder(in: snapshot))
    }

    /// A page is simply requested again, from the gap the work row names then.
    package func resumption(of step: GapFillStep) -> Resumption<GapFillStep> {
        .resendCommittedBytes
    }

    /// One page of `target` within the throttle, committed.
    private func page(_ target: GapTarget, priority: GapPriority, batch: GapFillBatch, history: PageHistory, trace: TraceID) async throws(RemoteFailure)
        -> GapFillResponse
    {
        let plan = target.plan
        guard let from = plan.from else {
            return .committed(.closed)
        }
        await throttle.acquire(priority)
        let fetched: Result<ReceivedPage, NetworkFailure>
        do {
            fetched = .success(try await exchange.fetch(plan, size: PageSize(value: batch.rawValue), priority: .prefetch, trace: trace))
        } catch {
            fetched = .failure(error)
        }
        await throttle.release()
        let used = history.used(for: target.gap)
        switch fetched {
        case .failure(let failure):
            return try await failed(failure, plan: plan, trace: trace)
        case .success(let page):
            let commit: PageCommit
            do {
                commit = try await exchange.commit(page, used: used + [from], purpose: .notificationGapFill, trace: trace)
            } catch {
                throw .classified(error.failureClass(under: .salvageReadOnly))
            }
            let next = history.after(from, in: target.gap)
            switch commit {
            case .discardedStale:
                return .committed(.continuing(next))
            case .noProgress(.unavailable), .mergeFaulted:
                return .committed(.unavailable)
            case .noProgress:
                throw .classified(.serverTransient)
            case .merged(let effect):
                switch effect.gap {
                case .closed, .boundary: return .committed(.closed)
                case .open, .mergedInto: return .committed(.continuing(next))
                }
            }
        }
    }

    /// A failed request: a definitive rejection makes the gap `unavailable` and ends the intent; anything else
    /// is retried under the retry policy.
    private func failed(_ failure: NetworkFailure, plan: PagePlan, trace: TraceID) async throws(RemoteFailure) -> GapFillResponse {
        guard let failureClass = failure.failureClass else {
            throw .classified(.outcomeUnknown)
        }
        do {
            let fill = try await exchange.commitFailure(failure, plan: plan, purpose: .notificationGapFill, trace: trace)
            if case .unavailable = fill {
                return .committed(.unavailable)
            }
        } catch {
            throw .classified(error.failureClass(under: .salvageReadOnly))
        }
        throw .classified(failureClass)
    }
}

/// The persisted state of one `sync.notificationGapFill` intent: the room, the intent's own ID (the key of its
/// work row), and the `from` tokens already used for the gap it last paged, for the progress rule.
package struct NotificationGapFillPayload: IntentPayload {
    /// The intent's own ID.
    package let intent: IntentID
    /// The room.
    package let room: RoomId
    /// The tokens used for the last gap.
    package let history: PageHistory

    /// A new fill of `room`.
    package init(intent: IntentID, room: RoomId) {
        self.init(intent: intent, room: room, history: .none)
    }

    /// A payload from its parts.
    init(intent: IntentID, room: RoomId, history: PageHistory) {
        self.intent = intent
        self.room = room
        self.history = history
    }

    /// Decodes `{intent, room, history}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), room: try json.decode(RoomId.self, at: "room"),
            history: try json.decode(PageHistory.self, at: "history"))
    }

    /// Encodes `{intent, room, history}`.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description), "room": room.jsonValue(), "history": history.jsonValue()]
    }

    /// The same fill with a new history.
    func continuing(_ history: PageHistory) -> NotificationGapFillPayload {
        NotificationGapFillPayload(intent: intent, room: room, history: history)
    }
}

/// The `from` tokens a fill used for one gap, newest last, at most ten (DC 7.4 "a token already used for this
/// gap").
package struct PageHistory: Sendable, Hashable, JSONCodable {
    /// No page yet.
    package static let none = PageHistory(gap: nil, used: [])

    /// The gap the tokens belong to; absent before the first page.
    let gap: GapID?
    /// The tokens.
    let used: [PaginationToken]

    /// A history from its parts.
    private init(gap: GapID?, used: [PaginationToken]) {
        self.gap = gap
        self.used = used
    }

    /// The tokens used for `gap`; none when the last page was of another gap.
    func used(for gap: GapID) -> [PaginationToken] {
        self.gap == gap ? used : []
    }

    /// The history after a page of `gap` from `from`.
    func after(_ from: PaginationToken, in gap: GapID) -> PageHistory {
        PageHistory(gap: gap, used: Array((used(for: gap) + [from]).suffix(Self.limit)))
    }

    /// Decodes `{gap, used}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let raw = try json.decodeOptional(Int64.self, at: "gap")
        do {
            gap = try raw.map(GapID.init)
        } catch {
            throw TaggedJSON.violation("pageHistoryGap")
        }
        used = try json.decode([PaginationToken].self, at: "used")
    }

    /// Encodes `{gap, used}`.
    package func jsonValue() -> JSONValue {
        let gapMember: [JSONObject.Member] = gap.map { [JSONObject.Member(key: "gap", value: .number(JSONNumber($0.value)))] } ?? []
        return .object(JSONObject(members: gapMember + [JSONObject.Member(key: "used", value: .array(used.map { $0.jsonValue() }))]))
    }

    /// The most tokens kept.
    private static let limit = 10
}

/// The step of `sync.notificationGapFill`.
package enum GapFillStep: String, IntentStep {
    /// One page of the assigned gap, committed.
    case page
}

/// What one `page` step did.
package enum GapFillResponse: Sendable, Equatable {
    /// No work row carries the intent.
    case ended
    /// The assigned gap no longer exists.
    case gapGone
    /// A page was committed (or the gap was already unavailable).
    case committed(GapFillProgress)
}

/// Where a committed page left the fill.
package enum GapFillProgress: Sendable, Equatable {
    /// The gap closed or reached a boundary.
    case closed
    /// The gap is `unavailable`.
    case unavailable
    /// More pages follow, with this history.
    case continuing(PageHistory)
}

/// What the assignment read found.
private enum AssignedGap: Sendable {
    /// No work row.
    case ended
    /// The work row names a gap that no longer exists.
    case gapGone
    /// The gap to page, with its priority.
    case target(GapTarget, GapPriority, GapFillBatch)
}
