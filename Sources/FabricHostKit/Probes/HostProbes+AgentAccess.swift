internal import FabricCore
internal import FabricAgentAccess
internal import FabricJSON
internal import FabricMCP
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The agent-access probes (agent access 17.3), W12.11's part of the probe table: what an agent host's own system checks
/// read before agent access's tools exist.
extension HostProbes {
    /// `agentOperations`: every live agent-origin operation with its registered status, read through `kinds`, the host's
    /// table (`HostController.accessKinds()`).
    static func agentOperations(kinds: RegisteredKinds, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        [
            "operations": .array(
                try kinds.agentOperations(in: snapshot).map { operation in
                    [
                        "command": .string(operation.command.description), "kind": .string(operation.kind.rawValue),
                        "tool": .string(operation.origin.tool.rawValue), "status": .string(statusName(operation.status)),
                    ]
                })
        ]
    }

    /// `agentCommands`: each of `commands` as any process reads it from committed data (agent access 6.3, AA-G23): its
    /// status through `kinds`, the host's table (`HostController.accessKinds()`, the one its agent-access server
    /// composed), as `OperationStatusReader` reads the store, beside what its owner committed: the live intent row, and
    /// the payload kept at import with the end kept beside it once the engine deleted the row. The kind is the live
    /// intent's command kind, else the kept payload's; a command neither names reads unknown.
    static func agentCommands(_ commands: [CommandID], kinds: RegisteredKinds, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        var rows: [JSONValue] = []
        for command in commands {
            var kind: CommandKindID?
            var intent: JSONValue = .null
            if case .found(let header) = try IntentRecords.header(of: IntentID(command), in: snapshot) {
                kind = kinds.commandKind(ofIntentKind: header.kind)
                intent = ["state": .string(intentStateName(header.state)), "reason": intentReason(of: header)]
            }
            var end: JSONValue = .null
            var payload: JSONValue = .null
            if case .found(let kept) = try AgentCommands.payload(of: command, in: snapshot) {
                kind = kind ?? kept.kind
                end = keptEnd(kept.end)
                payload = keptPayload(kept.payload)
            }
            var lookup = OperationLookup.unknown
            if let kind {
                lookup = try kinds.storedStatus(of: command, kind: kind, in: snapshot)
            }
            var row = commandStatus(lookup)
            row["command"] = .string(command.description)
            row["kind"] = kind.map { .string($0.rawValue) } ?? .null
            row["intent"] = intent
            row["end"] = end
            row["payload"] = payload
            rows.append(.object(row))
        }
        return ["commands": .array(rows)]
    }

    /// A command's `status`, `result`, `resultKind`, `failure` and `wait` members for `lookup`, each `null` when the
    /// status has none.
    private static func commandStatus(_ lookup: OperationLookup) -> JSONObject {
        var row: JSONObject = ["status": .null, "result": .null, "resultKind": .null, "failure": .null, "wait": .null]
        guard case .found(let status) = lookup else {
            return row
        }
        row["status"] = .string(statusName(status))
        switch status {
        case .succeeded(let success):
            row["result"] = success.value
            row["resultKind"] = .string(success.kind.rawValue)
        case .failed(.terminal(let reason)):
            row["failure"] = ["terminal", reason.jsonValue()]
        case .failed(.registered(let reason)):
            row["failure"] = ["registered", .string(reason.code)]
        case .waiting(let wait):
            row["wait"] = .string(wait.rawValue)
        case .needsUser(let reason):
            row["wait"] = .string(reason.wait.rawValue)
        case .queued, .running, .cancelled:
            break
        }
        return row
    }

    /// An intent state's case name.
    private static func intentStateName(_ state: IntentState) -> String {
        switch state {
        case .pending: "pending"
        case .awaitingObservation: "awaitingObservation"
        case .parked: "parked"
        case .succeeded: "succeeded"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }

    /// A live intent's park reason while parked, its terminal reason otherwise, as stored; `null` when it has none.
    private static func intentReason(of header: IntentHeader) -> JSONValue {
        if header.state == .parked {
            return reasonValue(header.parkReason)
        }
        return reasonValue(header.terminalReason)
    }

    /// A reason column's reason as JSON, its stored text when this build cannot read it, `null` when absent.
    private static func reasonValue<Reason: JSONCodable & Equatable>(_ column: ReasonColumn<Reason>) -> JSONValue {
        switch column {
        case .absent: .null
        case .known(let reason): reason.jsonValue()
        case .unreadable(let text): .string(text)
        }
    }

    /// A kept payload as its JSON; one whose bytes no longer parse as JSON reads `null`.
    private static func keptPayload(_ payload: JSONDocument) -> JSONValue {
        (try? payload.root.value()) ?? .null
    }

    /// A kept end as `{"state", "reason"}`.
    private static func keptEnd(_ end: KeptEnd) -> JSONValue {
        switch end {
        case .noneRecorded: ["state": "none", "reason": .null]
        case .succeeded: ["state": "succeeded", "reason": .null]
        case .cancelled: ["state": "cancelled", "reason": .null]
        case .failed(let reason): ["state": "failed", "reason": reason.jsonValue()]
        }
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

    /// `parkedAgentWork`: the operations that wait for the user, each with its attribution (the "Requested by" block:
    /// the client, its name and icon, the command's preview and whether the grant still covers it), as the app's
    /// Settings > Agents lists them.
    static func parkedAgentWork(_ operations: [ParkedAgentOperation]) -> JSONValue {
        [
            "operations": .array(
                operations.map { operation in
                    let display: JSONValue
                    let icon: JSONValue
                    switch operation.attribution.display {
                    case .verified(let name, .file(let path)):
                        display = .string(name)
                        icon = .string(path)
                    case .verified(let name, .generic):
                        display = .string(name)
                        icon = "generic"
                    case .unknownClient:
                        display = .null
                        icon = .null
                    }
                    let coverage: JSONValue =
                        switch operation.attribution.coverage {
                        case .covered: "covered"
                        case .changed: "changed"
                        }
                    return [
                        "command": .string(operation.command.description), "tool": .string(operation.tool.rawValue),
                        "wait": .string(operation.reason.wait.rawValue), "client": .string(operation.attribution.client.hex), "clientName": display,
                        "icon": icon, "preview": attributionPreview(operation.attribution.preview), "coverage": coverage,
                    ]
                })
        ]
    }

    /// The command's preview as the "Requested by" block quotes it: its labelled rows and Fabric's line (`null` for
    /// none), or `"unavailable"` when its kind cannot read the payload.
    private static func attributionPreview(_ lookup: PreviewLookup) -> JSONValue {
        guard case .preview(let preview) = lookup else {
            return "unavailable"
        }
        let line: JSONValue =
            switch preview.stepLine {
            case .none: .null
            case .line(let text): .string(text)
            }
        let rows: [JSONValue] = preview.rows.map { row in
            let value: JSONValue =
                switch row.value {
                case .conversation(let room): .string(room.rawValue)
                case .person(let user): .string(user.rawValue)
                case .fabric(let text): .string(text)
                case .messageContent: "message"
                }
            return ["label": .string(row.label), "value": value]
        }
        return ["rows": .array(rows), "stepLine": line]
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

    /// `agentRequests`: each request row, verified with its client, name, code, the accounts its MAC verifies on and
    /// the name its client declared ("Calls itself", `null` when it declared none), or damaged with its client only (4.3).
    static func agentRequests(_ listing: [AccessRequestListing]) -> JSONValue {
        [
            "requests": .array(
                listing.map { entry in
                    switch entry {
                    case .verified(let request):
                        [
                            "client": .string(request.identity.key.hex), "name": .string(request.identity.displayName), "code": .string(request.code.text),
                            "accounts": .array(request.verifiedAccounts.map(\.rawValue).sorted().map { .string($0) }), "damaged": false,
                            "declaredName": request.declaredName.map { .string($0) } ?? .null,
                        ]
                    case .damaged(let client):
                        ["client": .string(client.hex), "damaged": true]
                    }
                })
        ]
    }

    /// `accessWork`: `{"stores": [{"account", "statements", "statementSteps", "rows"}], "catalogReads", "grantSetReads"}`,
    /// the stores in account order, each count since the probe's last read: the statements run, the SQLite
    /// virtual-machine steps they took and the rows they returned.
    static func accessWork(_ work: HostAccessWork) -> JSONValue {
        let stores: [JSONValue] = work.stores.keys.sorted { $0.rawValue < $1.rawValue }.map { account in
            let read = work.stores[account] ?? .zero
            return [
                "account": .string(account.rawValue), "statements": .number(JSONNumber(read.statements)),
                "statementSteps": .number(JSONNumber(read.statementSteps)), "rows": .number(JSONNumber(read.rows)),
            ]
        }
        return [
            "stores": .array(stores), "catalogReads": .number(JSONNumber(work.access.catalogReads)),
            "grantSetReads": .number(JSONNumber(work.access.grantSetReads)),
        ]
    }

    /// `bridgeTransfers`: `{"transfers": [{"connection", "path", "kind", "end", "bytes"?, "refusal"?}]}`, oldest first,
    /// `kind` being `stat` or `read` and `end` `bytes`, `refused` or `gone`; no byte of a file.
    static func bridgeTransfers(_ records: [BridgeTransferRecord]) -> JSONValue {
        let transfers: [JSONValue] = records.map { record in
            let kind: String
            let end: BridgeTransferEnd
            switch record.transfer {
            case .stat(let ended):
                kind = "stat"
                end = ended
            case .read(let ended):
                kind = "read"
                end = ended
            }
            var row: [String: JSONValue] = ["connection": .number(JSONNumber(Int64(record.connection))), "path": .string(record.path), "kind": .string(kind)]
            switch end {
            case .bytes(let count):
                row["end"] = "bytes"
                row["bytes"] = .number(JSONNumber(count))
            case .refused(let refusal):
                row["end"] = "refused"
                row["refusal"] = .string(String(describing: refusal))
            case .gone:
                row["end"] = "gone"
            }
            return .object(JSONObject(members: row.keys.sorted().map { JSONObject.Member(key: JSONKey($0), value: row[$0] ?? .null) }))
        }
        return ["transfers": .array(transfers)]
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
