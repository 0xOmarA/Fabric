internal import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The agent-access probes (agent access 17.3), W12.11's part of the probe table: what an agent host's own system checks
/// read before agent access's tools exist.
extension HostProbes {
    /// `agentOperations`: every live agent-origin operation with its registered status.
    static func agentOperations(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let kinds: RegisteredKinds
        do {
            kinds = try AgentAccessKinds.table()
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "agent access's kind table is invalid: \(error)"))
        }
        return [
            "operations": .array(
                try kinds.agentOperations(in: snapshot).map { operation in
                    [
                        "command": .string(operation.command.description), "kind": .string(operation.kind.rawValue),
                        "tool": .string(operation.origin.tool.rawValue), "status": .string(statusName(operation.status)),
                    ]
                })
        ]
    }

    /// `arrivalJournal`: the epoch, the settled watermark and every row.
    static func arrivalJournal(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let epoch: JSONValue
        let oldest: Int64
        switch try ArrivalJournalRead.epoch(in: snapshot) {
        case .open(let open, let first):
            epoch = .string(open.bytes.map { Self.hexDigits($0) }.joined())
            oldest = first
        case .notWritten:
            epoch = .null
            oldest = 0
        }
        let rows = try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: Int64.max, in: snapshot)
        return [
            "epoch": epoch, "oldest": .number(JSONNumber(oldest)), "watermark": .number(JSONNumber(try ArrivalJournalRead.settledWatermark(in: snapshot))),
            "rows": .array(rows.map(arrivalRow)),
        ]
    }

    /// `parkedAgentWork`: the operations that wait for the user, each with its attribution, as the app's Settings >
    /// Agents lists them.
    static func parkedAgentWork(_ operations: [ParkedAgentOperation]) -> JSONValue {
        [
            "operations": .array(
                operations.map { operation in
                    let display: JSONValue =
                        switch operation.attribution.display {
                        case .verified(let name, _): .string(name)
                        case .unknownClient: .null
                        }
                    let coverage: JSONValue =
                        switch operation.attribution.coverage {
                        case .covered: "covered"
                        case .changed: "changed"
                        }
                    return [
                        "command": .string(operation.command.description), "tool": .string(operation.tool.rawValue),
                        "wait": .string(operation.reason.wait.rawValue), "client": .string(operation.attribution.client.hex), "clientName": display,
                        "coverage": coverage,
                    ]
                })
        ]
    }

    /// `servingPlan`: the plan `ServingStanding` reported last, `{"plan": "none"}` before any.
    static func servingPlan(_ reported: ReportedPlan) -> JSONValue {
        switch reported {
        case .none:
            return ["plan": "none"]
        case .plan(.stop(let reason)):
            return ["plan": "stop", "reason": .string(String(describing: reason))]
        case .plan(.idle(let reason)):
            return ["plan": "idle", "reason": .string(String(describing: reason))]
        case .plan(.own(let plan)):
            let scope: JSONValue =
                switch plan.scope {
                case .everyOwnable: "everyOwnable"
                case .only(let accounts): .array(accounts.map(\.rawValue).sorted().map { .string($0) })
                }
            let posting: JSONValue =
                switch plan.posting {
                case .standard: "standard"
                case .silent: "silent"
                }
            return ["plan": "own", "scope": scope, "posting": posting]
        }
    }

    /// `agentRequests`: each request row, verified with its client, name, code and the accounts its MAC verifies on,
    /// or damaged with its client only (4.3).
    static func agentRequests(_ listing: [AccessRequestListing]) -> JSONValue {
        [
            "requests": .array(
                listing.map { entry in
                    switch entry {
                    case .verified(let request):
                        [
                            "client": .string(request.identity.key.hex), "name": .string(request.identity.displayName), "code": .string(request.code.text),
                            "accounts": .array(request.verifiedAccounts.map(\.rawValue).sorted().map { .string($0) }), "damaged": false,
                        ]
                    case .damaged(let client):
                        ["client": .string(client.hex), "damaged": true]
                    }
                })
        ]
    }

    /// `agentActivity`: every activity row, oldest first, with its time on the homeserver's clock (`null` when the
    /// agent had no reading of it) and without its sealed detail.
    static func agentActivity(_ rows: [StoredActivity]) -> JSONValue {
        [
            "rows": .array(
                rows.map { row in
                    [
                        "seq": .number(JSONNumber(row.seq)), "at": row.at.map { .number(JSONNumber($0.milliseconds)) } ?? .null,
                        "client": row.client.map { .string($0.hex) } ?? .null, "account": row.account.map { .string($0.rawValue) } ?? .null,
                        "tool": row.tool.map { .string($0) } ?? .null, "outcome": row.outcome.map { .string($0.text) } ?? .null,
                        "count": .number(JSONNumber(row.count)),
                    ]
                })
        ]
    }

    /// One journal row as JSON.
    private static func arrivalRow(_ row: ArrivalRecord) -> JSONValue {
        let source: JSONValue = row.source.map { .string(String(describing: $0)) } ?? .null
        return [
            "seq": .number(JSONNumber(row.seq)), "source": source, "type": .string(row.type), "room": row.room.map { .string($0.rawValue) } ?? .null,
            "event": row.event.map { .string($0.rawValue) } ?? .null, "sender": row.sender.map { .string($0.rawValue) } ?? .null,
            "stateKey": row.stateKey.map { .string($0) } ?? .null, "settles": row.settles.map { .number(JSONNumber($0)) } ?? .null,
            "flags": .array(ArrivalFlag.allCases.filter { row.flags.contains($0) }.map { .string(String(describing: $0)) }),
        ]
    }

    /// A byte as two lowercase hex digits.
    private static func hexDigits(_ byte: UInt8) -> String {
        let digits = Array("0123456789abcdef")
        return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
    }

    /// A status's case name.
    private static func statusName(_ status: KindStatus) -> String {
        switch status {
        case .queued: "queued"
        case .running: "running"
        case .waiting: "waiting"
        case .needsUser: "needsUser"
        case .succeeded: "succeeded"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }
}
