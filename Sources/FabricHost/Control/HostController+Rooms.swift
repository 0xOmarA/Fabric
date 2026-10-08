internal import FabricAccount
internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The control lines that stand for the user's actions on a room's history and the store's upkeep: "Repair room"
/// (`repair`), scrolling up into a visible gap (`paginate`) and the ledger's prune at a lowered retention (`prune`).
///
/// ```
/// {"cmd": "repair", "args": {"account": "…", "room": "!r"}}
/// {"cmd": "paginate", "args": {"account": "…", "room": "!r", "pages": 3, "visibleItems": 30}}
/// {"cmd": "prune", "args": {"account": "…", "retainedDecisions": 0, "retainedCommits": 0}}
/// ```
extension HostController {
    /// The user's "Repair room" (DC 6.9 `userRequested`): DC's `sync.repairRoom` command, written to the account's inbox
    /// like any command, so whichever process owns the account imports and runs it. Answers the command's ID.
    func repair(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "repair")
        let room = try arguments.required(RoomId.self, "room", of: "repair")
        let command: Command
        do {
            command = try Command(RepairRoomCommand(room: room), lane: .independent, origin: .ui)
        } catch {
            throw .hostFailure("the repair command's version range is empty")
        }
        let receipt = try await submitToInbox(command, of: account)
        return ["command": .string(String(describing: receipt.id))]
    }

    /// The user scrolls up into the room's newest gap of main `pages` times (DC 7.4): each scroll is one `visibleGap`
    /// demand that pages until `visibleItems` rows that render were added (30 when absent, a screenful), its budget
    /// ends or the gap closes; a scroll that finds no gap ends the line. Runs in the owner, through the account's one
    /// `PaginationController` (`HostPaginations`). Answers each demand's result.
    func paginate(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "paginate")
        let room = try arguments.required(RoomId.self, "room", of: "paginate")
        let pages = try arguments.required(Int64.self, "pages", of: "paginate")
        guard pages > 0 else {
            throw .badRequest("paginate needs at least one page")
        }
        let target: VisibleItemTarget
        do {
            target = try VisibleItemTarget(Int(clamping: try arguments.optional(Int64.self, "visibleItems", of: "paginate") ?? 30))
        } catch {
            throw .badRequest("paginate visibleItems is positive")
        }
        let owner = try await owned(account, for: "paginate")
        let controller = await paginations.controller(of: owner, parts: try await paginationParts(of: account))
        var results: [JSONValue] = []
        for _ in 0..<pages {
            let gap: GapID
            do throws(StoreFailure) {
                guard let newest = try await owner.readers.read({ snapshot throws(StoreFailure) in try NewestMainGap.of(room, in: snapshot) }).value else {
                    break
                }
                gap = newest
            } catch {
                throw .hostFailure("the room's gaps could not be read: \(error)")
            }
            results.append(PaginationAnswer.json(of: await controller.paginate(.visibleGap(gap, targetVisibleItems: target))))
        }
        return ["demands": .array(results)]
    }

    /// Runs PN 1.7.1's `notify.prune` in the owner until it is drained, with the retention windows lowered to
    /// `retainedDecisions` and `retainedCommits` (PN-S12a: terminal presented rows and candidates older than the windows
    /// go, and nothing dismissed may come back afterwards). Answers the rows deleted.
    func prune(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "prune")
        let decisions = try arguments.required(Int64.self, "retainedDecisions", of: "prune")
        let commits = try arguments.required(Int64.self, "retainedCommits", of: "prune")
        guard decisions >= 0, commits >= 0 else {
            throw .badRequest("prune retention windows are not negative")
        }
        let owner = try await owned(account, for: "prune")
        let job = NotifyPruneJob(retainedDecisions: decisions, retainedCommits: commits)
        var processed = 0
        var draining = true
        while draining {
            let planning: JobChunkPlanning<PruneBounds>
            do throws(StoreFailure) {
                planning = try await owner.readers.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }.value
            } catch {
                throw .hostFailure("the prune could not plan: \(error)")
            }
            guard case .chunk(let plan) = planning else {
                break
            }
            let bounds: PruneBounds
            do throws(JobFailure) {
                bounds = try await job.compute(plan)
            } catch {
                throw .hostFailure("the prune could not compute: \(error)")
            }
            let outcome: JobOutcome
            do throws(StoreFailure) {
                outcome = try await owner.writer.write(.job(NotifyPruneJob.name, TraceID.random()), context: commitContext) { txn throws(StoreFailure) in
                    try job.commit(bounds, in: &txn)
                }.value
            } catch {
                throw .hostFailure("the prune could not commit: \(error)")
            }
            switch outcome {
            case .progressed(let count): processed += count
            case .discardedStale: continue
            case .drained: draining = false
            }
        }
        return ["deleted": .number(JSONNumber(processed))]
    }

    /// Writes `command` to `account`'s inbox (backbone 4.3: any process submits; the owner imports).
    func submitToInbox(_ command: Command, of account: AccountKey) async throws(ControlFailure) -> CommandReceipt {
        await ensureSealingKey(of: account)
        guard case .submitter(let submitter) = await runtime.accounts.submitter(for: account) else {
            throw .hostFailure("the account's inbox could not be opened")
        }
        do {
            return try await submitter.submit(command)
        } catch {
            throw .hostFailure("the inbox refused the command: \(error)")
        }
    }

    /// The account's device as the registry names it, for the pagination parts.
    private func paginationParts(of account: AccountKey) async throws(ControlFailure) -> PaginationParts {
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await environment.registry.account(account)
        } catch {
            throw .hostFailure("the registry could not be read: \(error)")
        }
        guard case .found(let row) = lookup else {
            throw .hostFailure("the registry has no row for the account")
        }
        return PaginationParts(own: OwnDevice(user: row.userId, device: row.deviceId, account: account), sender: environment.runtime.network.sender, time: environment.time.source)
    }
}

/// The `PaginationController` of each owned account (DC 7.4: one per account, in the owner, so one request per room
/// and direction is in flight however many lines ask), built over the owner's writer, readers and kinds the first
/// time a lease is paginated and replaced when a new lease of the account appears.
actor HostPaginations {
    /// The controller of each account's lease.
    private var controllers: [AccountKey: LeasePagination] = [:]

    /// No controllers yet.
    init() {}

    /// The controller of `owner`'s lease, built from `parts` when the lease has none yet.
    func controller(of owner: AccountRuntime, parts: PaginationParts) -> PaginationController {
        if let existing = controllers[owner.account], existing.generation == owner.generation {
            return existing.controller
        }
        let creator = IntentCreator(kinds: owner.kinds)
        let decryption = DecryptionService(
            device: parts.own, creator: creator,
            sources: DecryptionSources(
                events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: parts.own.user), relevance: LedgerRelevance(),
                backup: KeyBackupStatus()))
        let settlement = FetchedEventSettlement(account: parts.own.user, eraser: DecryptionPayloadEraser(decryption: decryption))
        let exchange = PageExchange(
            sender: parts.sender, account: owner.account, writer: owner.writer, settlement: settlement, anomalies: RoomAnomalies(kinds: owner.kinds),
            time: parts.time)
        let focus = ContextLoader(
            sender: parts.sender, account: owner.account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: parts.time)
        let controller = PaginationController(exchange: exchange, readers: owner.readers, focus: focus)
        controllers[owner.account] = LeasePagination(generation: owner.generation, controller: controller)
        return controller
    }
}

/// What a lease's pagination is built from besides the lease itself.
struct PaginationParts: Sendable {
    /// The account's device.
    let own: OwnDevice
    /// The request coordinator.
    let sender: any RequestSender
    /// The host's clocks: every page and context commit begins at their continuous reading (backbone 3.7, CR-W6-4).
    let time: TimeSource
}

/// One lease's controller.
private struct LeasePagination: Sendable {
    /// The lease.
    let generation: OwnershipGeneration
    /// Its controller.
    let controller: PaginationController
}

/// The answer of one pagination demand.
private enum PaginationAnswer {
    /// `{"requests", "placed", "visible", "stop"}` for pages, `{"result"}` otherwise.
    static func json(of result: PaginationResult) -> JSONValue {
        guard case .paged(let report) = result else {
            return ["result": .string(String(describing: result))]
        }
        return [
            "requests": .number(JSONNumber(report.requests)), "placed": .number(JSONNumber(report.placed)),
            "visible": .number(JSONNumber(report.visible)), "stop": .string(String(describing: report.stop)),
        ]
    }
}

/// The room's newest gap in its main sequence: where a user scrolling up from the live end meets missing history.
private enum NewestMainGap: StoreQuery {
    /// By room ID.
    case byRoom

    /// The room ID.
    typealias Bindings = String
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.gap_id FROM timeline_sequence AS s
        JOIN timeline_item AS i ON i.sequence_id = s.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE r.room_id = ?1 AND s.role = 1 AND i.kind = 2
        ORDER BY i.order_key DESC LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// The newest gap of `room`'s main sequence in `snapshot`, `nil` when it has none.
    static func of(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GapID? {
        guard let raw = try snapshot.query(Self.byRoom, room.rawValue).first else {
            return nil
        }
        do {
            return try GapID(raw)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "timeline_item.gap_id", defect: .outOfRange))
        }
    }
}
