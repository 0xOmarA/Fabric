import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import Testing

/// AA-G7 `everyCallIsAudited` (agent access 11, 17.5): the body `scripts/generate-tool-case-index.sh` runs in
/// `Generic/Generated/AuditGeneric/`, one suite per scenario file whose test takes that file's cases in both eras, on the
/// fixture host. The case's tool called as a success (the case's own call; twice for a read, whose calls aggregate), as
/// a typed failure (the same call with an unknown member, `invalid_argument` before any account is resolved) and as
/// refusals (a Read Only client calling a send tool, `scope_insufficient`; an unapproved client, `client_not_approved`)
/// leaves exactly the rows the log promises: each call that changed or tried to change something and each refusal its
/// own row, the reads one aggregated row with their count, each with its client, tool, account and outcome; and none of
/// the calls' marker text (the unknown member's value, the case's free-text arguments) is anywhere in `agent.sqlite`. A
/// new scenario file adds its cases here with no edit.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`,
/// scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated suites run side
/// by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`). `AuditGenericFaultTests` shows the same oracle finding the
/// host's seeded missing row.
enum AuditGeneric {
    /// The case's success, failure and refusals each leave their row, and no marker reaches the file.
    static func everyCallIsAudited(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()

        // Arrange
        // Act
        let findings = try await auditFindings(of: toolCase, era: era, catalog: .withFixtures, test: test, file: file)

        // Assert
        #expect(findings == [])
    }

    /// What AA-G7's oracle finds wrong with `toolCase` in `era` on a host serving `catalog`: none when every call left
    /// the rows it should and no marker was stored.
    static func auditFindings(
        of toolCase: ToolCase, era: MCPClientEra, catalog: ServedCatalog, test: String, file: String
    ) async throws -> [AuditFinding] {
        try GenericCaseSlots.required()
        return try await MCPScenario.with(catalog: catalog, test: test, file: file) { kit in
            let descriptors = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries).descriptors
            let sends = try #require(descriptors.first { $0.name.rawValue == toolCase.tool }).baseScope > .read
            var mark = try await kit.activityMark()
            let caller = try await kit.client(.readAndSend, era: era)
            let callerKey = try await kit.approvedClientKey(after: mark)
            var reader: MCPClientPeer?
            var readerKey: String?
            if sends {
                mark = try await kit.activityMark()
                reader = try await kit.client(.read, era: era)
                readerKey = try await kit.approvedClientKey(after: mark)
            }
            let tool = try ListedTool.named(toolCase.tool, in: try await caller.listing())
            let bound = try await kit.bind(toolCase, for: tool)
            let marker = kit.rig.tenant.name("fabric audit marker")
            var failing = bound.arguments
            failing["fabric_unknown_member"] = .string(marker)
            let start = try await kit.activityMark()

            var successes = [try await caller.callTool(tool.name, arguments: bound.arguments)]
            if tool.readOnly {
                successes.append(try await caller.callTool(tool.name, arguments: bound.arguments))
            }
            let failure = try await caller.callTool(tool.name, arguments: failing)
            let scopeRefusal = try await reader?.callTool(tool.name, arguments: bound.arguments)
            let stranger = try await kit.connect(as: "stranger", era: era)
            let unapproved = try await stranger.callTool(tool.name, arguments: bound.arguments)
            for client in [caller, stranger] + (reader.map { [$0] } ?? []) {
                try await client.disconnect()
                await client.stop()
            }
            try await kit.settle()
            let rows = try await kit.activityRows().filter { $0.seq > start }
            let stored = try kit.markersInAgentStore([marker] + ActivityMarkers.freeText(of: bound.arguments, for: tool))

            var expected = ExpectedActivity.success(of: successes, tool: tool, account: kit.world.alice.key.rawValue)
            expected.append(ExpectedActivity(leg: .failure, client: .caller, tool: tool.name, account: .none, answer: failure))
            if let scopeRefusal {
                expected.append(ExpectedActivity(leg: .scopeRefusal, client: .reader, tool: tool.name, account: .none, answer: scopeRefusal))
            }
            expected.append(ExpectedActivity(leg: .unapprovedRefusal, client: .unapproved, tool: tool.name, account: .none, answer: unapproved))
            let clients = AuditClients(caller: callerKey, reader: readerKey)
            return AuditMatch.findings(expected: expected, rows: rows, clients: clients, account: kit.world.alice.key.rawValue)
                + stored.map(AuditFinding.markerStored)
        }
    }
}

/// Which call of AA-G7's a row stands for.
enum AuditLeg: String, Sendable, Equatable {
    /// The case's own call (twice for a read).
    case success
    /// The call with an unknown member.
    case failure
    /// A Read Only client's call of a send tool.
    case scopeRefusal
    /// An unapproved client's call.
    case unapprovedRefusal
}

/// The client a row must name.
enum AuditClient: Sendable, Equatable {
    /// The approved caller.
    case caller
    /// The Read Only client.
    case reader
    /// A client the app never approved: neither of the others.
    case unapproved
}

/// The account a row must name.
enum AuditAccount: Sendable, Equatable {
    /// alice's.
    case alice
    /// None: the call stopped before step 8 resolved one.
    case none
    /// alice's or none: a typed failure of the case's own call, which may come before or after step 8.
    case aliceOrNone
}

/// The approved clients' keys, in hex.
struct AuditClients: Sendable {
    /// The caller's.
    let caller: String
    /// The Read Only client's, when the case made one.
    let reader: String?

    /// Whether `key` is the client `client`.
    func matches(_ key: String?, _ client: AuditClient) -> Bool {
        switch client {
        case .caller: key == caller
        case .reader: key != nil && key == reader
        case .unapproved: key != nil && key != caller && key != reader
        }
    }
}

/// One row AA-G7 expects (agent access 11).
struct ExpectedActivity: Sendable, Equatable, CustomStringConvertible {
    /// The codes recorded as `refused(code)`, as 11 lists them (approval, scope, gate, rate, encrypted conversations
    /// excluded, file location) with the in-flight bounds; any other error is `failed(code)`.
    static let refusalCodes: Set<String> = [
        "client_not_approved", "client_denied", "client_unidentifiable", "scope_insufficient", "rate_limited", "busy", "too_many_waits",
        "not_supported", "needs_full_account", "facts_unknown", "not_permitted_in_conversation", "encrypted_conversations_excluded",
        "file_not_allowed",
    ]

    /// Which call.
    let leg: AuditLeg
    /// Its client.
    let client: AuditClient
    /// The tool.
    let tool: String
    /// Its account.
    let account: AuditAccount
    /// The stored outcome.
    let outcome: String
    /// The count: 1 for a listed row, the number of calls for a read's aggregated row.
    let count: Int64

    /// A row from its parts.
    init(leg: AuditLeg, client: AuditClient, tool: String, account: AuditAccount, outcome: String, count: Int64) {
        self.leg = leg
        self.client = client
        self.tool = tool
        self.account = account
        self.outcome = outcome
        self.count = count
    }

    /// The listed row of a call answered `answer`: `refused:<code>` or `failed:<code>` for an error, `succeeded`
    /// otherwise.
    init(leg: AuditLeg, client: AuditClient, tool: String, account: AuditAccount, answer: JSONView) {
        self.init(leg: leg, client: client, tool: tool, account: account, outcome: Self.outcome(of: answer), count: 1)
    }

    /// The rows of the case's own calls: a read's successes as one counted row with their number, each other call its
    /// listed row, alice's for a success and alice's or none for an error.
    static func success(of answers: [JSONView], tool: ListedTool, account: String) -> [ExpectedActivity] {
        var expected: [ExpectedActivity] = []
        var counted: Int64 = 0
        for answer in answers {
            if outcome(of: answer) == "succeeded" {
                if tool.readOnly {
                    counted += 1
                } else {
                    expected.append(ExpectedActivity(leg: .success, client: .caller, tool: tool.name, account: .alice, outcome: "succeeded", count: 1))
                }
            } else {
                expected.append(ExpectedActivity(leg: .success, client: .caller, tool: tool.name, account: .aliceOrNone, answer: answer))
            }
        }
        if counted > 0 {
            expected.insert(ExpectedActivity(leg: .success, client: .caller, tool: tool.name, account: .alice, outcome: "counted", count: counted), at: 0)
        }
        return expected
    }

    /// The outcome a call answered `answer` records.
    static func outcome(of answer: JSONView) -> String {
        guard (try? answer.decode(Bool.self, at: "is_error")) == true else {
            return "succeeded"
        }
        let code = (try? answer.member("meta").member("app.fabric/error").decode(String.self, at: "code")) ?? "unknown"
        return refusalCodes.contains(code) ? "refused:\(code)" : "failed:\(code)"
    }

    /// The row as a failure shows it.
    var description: String {
        "\(leg.rawValue): \(client) \(tool) \(account) \(outcome) ×\(count)"
    }
}

/// What AA-G7 found wrong with one case (agent access 11, 17.5).
enum AuditFinding: Sendable, Equatable, CustomStringConvertible {
    /// No row, or no rows adding up, for this call.
    case missing(ExpectedActivity)
    /// A row no call of the case explains.
    case unexpected(String)
    /// This marker is in `agent.sqlite`.
    case markerStored(String)

    /// The call a missing row stands for.
    var leg: AuditLeg? {
        guard case .missing(let expected) = self else {
            return nil
        }
        return expected.leg
    }

    /// The finding as a failure shows it.
    var description: String {
        switch self {
        case .missing(let expected): "missing \(expected)"
        case .unexpected(let row): "unexpected \(row)"
        case .markerStored(let marker): "stored \(marker)"
        }
    }
}

/// Matches AA-G7's expected rows with the rows the calls left.
enum AuditMatch {
    /// The expected rows `rows` lacks and the rows nothing expected. A read's counted row may be split by the homeserver
    /// hour it counts in: the caller's counted rows of the tool must add up to the expected count, one row per hour.
    static func findings(expected: [ExpectedActivity], rows: [ActivityRow], clients: AuditClients, account: String) -> [AuditFinding] {
        var left = rows
        var findings: [AuditFinding] = []
        for expectation in expected {
            if expectation.outcome == "counted" {
                let counted = left.filter { matches($0, expectation, clients: clients, account: account) }
                left.removeAll { matches($0, expectation, clients: clients, account: account) }
                let hours = Set(counted.map(\.hour))
                if counted.map(\.count).reduce(0, +) != expectation.count || counted.count != hours.count {
                    findings.append(.missing(expectation))
                    findings += counted.map { .unexpected($0.description) }
                }
                continue
            }
            guard let index = left.firstIndex(where: { matches($0, expectation, clients: clients, account: account) }) else {
                findings.append(.missing(expectation))
                continue
            }
            left.remove(at: index)
        }
        return findings + left.map { .unexpected($0.description) }
    }

    /// Whether `row` is the row `expectation` describes.
    private static func matches(_ row: ActivityRow, _ expectation: ExpectedActivity, clients: AuditClients, account: String) -> Bool {
        guard clients.matches(row.client, expectation.client), row.tool == expectation.tool, row.outcome == expectation.outcome else {
            return false
        }
        if expectation.outcome != "counted", row.count != expectation.count {
            return false
        }
        switch expectation.account {
        case .alice: return row.account == account
        case .none: return row.account == nil
        case .aliceOrNone: return row.account == account || row.account == nil
        }
    }
}

/// The marker text of a case's own arguments that `agent.sqlite` must never hold (agent access 11, "No text").
enum ActivityMarkers {
    /// The shortest argument value counted as a marker: shorter text ("bob") could occur in the file by chance.
    static let shortest = 8

    /// The string arguments of `arguments` whose listed schema gives them no grammar (no `format`, `pattern` or
    /// `enum`): free text a person or the model wrote, at least `shortest` characters long.
    static func freeText(of arguments: JSONObject, for tool: ListedTool) -> [String] {
        arguments.members.compactMap { member in
            guard case .string(let text) = member.value, text.count >= shortest, let schema = tool.properties[member.key.rawValue] else {
                return nil
            }
            let grammar = ["format", "pattern", "enum"].contains { schema[JSONKey($0)] != nil }
            return grammar ? nil : text
        }
    }
}
