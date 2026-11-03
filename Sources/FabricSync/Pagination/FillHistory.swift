package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// `sync.fillHistory(room, before:, limit:)` (DC 12.1, agent access 6.4, CR-W12-53 (2)): agent access's one owner-only
/// read. `read_messages` that reaches a stored gap going older submits it through `QueryContext.local`, once per gap,
/// and whichever process owns the account imports it and fills the gap with its pagination controller.
///
/// It changes nothing for anyone else (it only places older history in this store), so its registration is
/// `.localOnly` and every value is `read` (agent access 4.2 rule 6). Its pages are `PaginationPurpose.visibleGap`,
/// exactly as the interface's scroll toward older history, so the ledger's placement rule decides whether a placed
/// event is an arrival (agent access 8.2): placement before the horizon never is.
///
/// ```swift
/// let fill = FillHistoryCommand(room: room, before: gap, limit: try HistoryFillLimit(30))
/// _ = try await context.local.submit(fill)
/// ```
package struct FillHistoryCommand: CommandPayload {
    /// `sync.fillHistory`.
    package static let kind = CommandKindID("sync.fillHistory")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// The stored gap the reader reached going older.
    package let before: GapID
    /// How many rows that render the fill places before it stops (the reader's page size).
    package let limit: HistoryFillLimit

    /// A fill of `room`'s gap `before`, placing up to `limit` rendered rows.
    package init(room: RoomId, before: GapID, limit: HistoryFillLimit) {
        self.room = room
        self.before = before
        self.limit = limit
    }

    /// Decodes `{"room", "before", "limit"}`; a gap or limit out of range is refused.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        let gap = try json.decode(Int64.self, at: "before")
        let count = try json.decode(Int.self, at: "limit")
        do {
            before = try GapID(gap)
        } catch {
            throw TaggedJSON.violation("fillHistoryGap")
        }
        do {
            limit = try HistoryFillLimit(count)
        } catch {
            throw TaggedJSON.violation("fillHistoryLimit")
        }
    }

    /// Encodes `{"room", "before", "limit"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "before": .number(JSONNumber(before.value)), "limit": .number(JSONNumber(Int64(limit.count)))]
    }
}

/// How many rendered rows one history fill places: 1 to 100, `read_messages`' page sizes (agent access 15.4).
package struct HistoryFillLimit: Sendable, Hashable {
    /// The largest fill.
    package static let maximum = 100

    /// The count.
    package let count: Int

    /// Validates a count of 1 to 100.
    package init(_ count: Int) throws(HistoryFillLimitError) {
        guard (1...Self.maximum).contains(count) else {
            throw .outOfRange(count)
        }
        self.count = count
    }
}

/// Why a history fill's limit was refused.
package enum HistoryFillLimitError: Error, Sendable, Equatable {
    /// The count was not 1 to 100.
    case outOfRange(Int)
}

/// `sync.fillHistory`: one step that hands the gap to the owner's `PaginationController` as a `visibleGap` demand of
/// the command's limit, so it shares the controller's rules (one request per room and direction, `to`-bounded pages,
/// the progress rule, stale results discarded, a failing gap's retry instant) with the interface's scroll.
///
/// It succeeds once the demand placed its pages, when the gap is already gone (the history is stored), when the gap
/// is not the command's room's, and when the gap is `unavailable` ("history unavailable here", which the window then
/// shows the reader). A failing request is retried under `userVisible`; a fill that gives up is handed back to its
/// owner rather than kept failed, since no one in the interface retries an agent's read (its kept end reads failed).
/// Independent of every lane; never parks.
///
/// ```swift
/// try kinds.register(FillHistoryKind(controller: controller, readers: readers))
/// ```
package struct FillHistoryKind: IntentKind {
    /// `sync.fillHistory`.
    package static let id = IntentKindID("sync.fillHistory")
    /// The reader waits for it, and it gives up.
    package static let profile = RetryProfile.userVisible
    /// The only step.
    package static let initialStep = FillHistoryStep.fill
    /// Nothing waits for the user.
    package static let userParking = UserParking.never
    /// Independent.
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The owner's pagination controller.
    private let controller: PaginationController
    /// The store's readers, for the gap's room.
    private let readers: ReaderPool

    /// A kind filling through `controller`, reading the gap's room from `readers`.
    package init(controller: PaginationController, readers: ReaderPool) {
        self.controller = controller
        self.readers = readers
    }

    /// The demand's pages are requests, confirmed by their commits.
    package func placement(of step: FillHistoryStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent.
    package func lane(for payload: FillHistoryPayload) -> Lane {
        .independent
    }

    /// No local step.
    package func runLocal(_ step: FillHistoryStep, _ payload: FillHistoryPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<FillHistoryStep, FillHistoryPayload>
    {
        .failed(.localFault)
    }

    /// Runs the `visibleGap` demand of the command's gap, when that gap is still the command's room's.
    package func runRemote(_ step: FillHistoryStep, _ payload: FillHistoryPayload, trace: TraceID) async throws(RemoteFailure) -> FillHistoryResponse {
        let command = payload.command
        let room: RoomId?
        do {
            room = try await readers.read { snapshot throws(StoreFailure) in try GapTargets.read(command.before, in: snapshot)?.room }.value
        } catch {
            throw .classified(error.failureClass(under: .salvageReadOnly))
        }
        guard room == command.room else {
            return .nothingToFill
        }
        let target: VisibleItemTarget
        do {
            target = try VisibleItemTarget(command.limit.count)
        } catch {
            throw .classified(.localFault)
        }
        switch await controller.paginate(.visibleGap(command.before, targetVisibleItems: target)) {
        case .paged: return .placed
        case .nothingToFill: return .nothingToFill
        case .unavailable: return .unavailable
        case .failing(_, let failure): throw .classified(failure)
        case .storeFailed(let failure): throw .classified(failure.failureClass(under: .salvageReadOnly))
        case .focused, .focusedDate, .threadFailing, .threadNotStarted: throw .classified(.localFault)
        }
    }

    /// Done whatever the demand found.
    package func record(_ step: FillHistoryStep, _ response: FillHistoryResponse, _ payload: FillHistoryPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<FillHistoryStep, FillHistoryPayload>
    {
        .succeeded
    }

    /// Never asked: the controller records rejections on the gap.
    package func interpret(_ rejection: ErrorCode, at step: FillHistoryStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: each page is confirmed by its commit.
    package func verify(_ step: FillHistoryStep, _ payload: FillHistoryPayload, trace: TraceID) async -> VerificationOutcome<FillHistoryResponse> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: FillHistoryStep, _ payload: FillHistoryPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The demand is simply run again, from the gap's tokens then.
    package func resumption(of step: FillHistoryStep) -> Resumption<FillHistoryStep> {
        .resendCommittedBytes
    }

    /// A fill that gave up is removed, never kept failed for a Retry no one sees; the command's kept end says it failed.
    package func failing(_ payload: FillHistoryPayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        .handledByOwner(discarding: [])
    }
}

/// The step of `sync.fillHistory`.
package enum FillHistoryStep: String, IntentStep {
    /// The controller's demand.
    case fill
}

/// What the fill's demand found.
package enum FillHistoryResponse: Sendable, Hashable {
    /// Pages were placed.
    case placed
    /// The gap is gone or is not the command's room's: the history is stored.
    case nothingToFill
    /// The gap is `unavailable`.
    case unavailable
}

/// The persisted state of one `sync.fillHistory`: the command. JSON form `{"command"}`.
package struct FillHistoryPayload: IntentPayload {
    /// The fill.
    package let command: FillHistoryCommand

    /// A payload of `command`.
    package init(command: FillHistoryCommand) {
        self.command = command
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        command = try json.decode(FillHistoryCommand.self, at: "command")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["command": command.jsonValue()]
    }
}

/// Imports `FillHistoryCommand`: one independent intent of the command's ID.
struct FillHistoryHandler: CommandHandler {
    /// The payload.
    typealias Payload = FillHistoryCommand
    /// Creates the intent; its registry holds `FillHistoryKind`.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<FillHistoryCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<FillHistoryKind>(command: command.context, payload: FillHistoryPayload(command: command.payload)), in: &txn)
    }
}

/// The owner's registration of history fills: the kind over the lease's pagination controller and its command's
/// import, registered for both roles, so whichever process owns the account fills.
package struct HistoryFills: Sendable {
    /// The lease's pagination controller.
    private let controller: PaginationController
    /// The store's readers.
    private let readers: ReaderPool

    /// Fills through `controller`.
    package init(controller: PaginationController, readers: ReaderPool) {
        self.controller = controller
        self.readers = readers
    }

    /// Registers `FillHistoryKind`.
    package func register(into kinds: inout IntentKindRegistry) throws(IntentRegistrationError) {
        try kinds.register(FillHistoryKind(controller: controller, readers: readers))
    }

    /// Registers the import of `FillHistoryCommand` over `kinds`, which must hold `FillHistoryKind`.
    package static func register(into handlers: inout CommandHandlerRegistry, kinds: IntentKindRegistry) throws(CommandRegistrationError) {
        try handlers.register(FillHistoryHandler(creator: IntentCreator(kinds: kinds)))
    }
}
