internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricStore
internal import FabricSync
internal import FabricWork
internal import Foundation

/// Dispatch steps 6 to 15 of agent access 5.9, run with the typed input: strip the framework arguments and decode,
/// the raising rules, the account (with the offering read, so a call refused at step 6 or 7 has read no account
/// fact), the account and room gates, the begin step (signpost, activity assertion, deadline), the body or plan, the
/// gateway for a plan, and the encoded result within its budget. Framework code, so every tool gets every step and a
/// body cannot skip one.
enum CallPipeline {
    /// An empty arguments object, for a request that carried none.
    private static let emptyArguments: JSONDocument? = try? JSONDocument.parse(Array("{}".utf8))

    /// Runs a query tool.
    static func query<Tool: QueryTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> ToolResultBody {
        await answer {
            () async throws(ToolError) -> ToolResultBody in
            let call = try await prepare(Tool.self, invocation, framework: NoFrameworkArguments.self)
            let output = try await begin(Tool.self, invocation, account: call.accounts.resolved) { () async throws(ToolError) -> Tool.Output in
                try await Tool.run(call.input, call.context)
            }
            return try encode(Tool.Output.shape.encode(output))
        }
    }

    /// Runs a paged tool: opens the cursor under the call's filters, reads one page and stops it at the budget.
    static func paged<Tool: PagedTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> ToolResultBody {
        await answer {
            () async throws(ToolError) -> ToolResultBody in
            let call = try await prepare(Tool.self, invocation, framework: PageArguments.self)
            let limit = try pageLimit(call.framework.limit, size: Tool.pageSize)
            let filters = try CommandIdentity.digest(of: Tool.Input.shape.encode(call.input))
            let tokens = try await call.context.tokens()
            let position: Tool.Position?
            if let cursor = call.framework.cursor {
                let state = try tokens.open(cursor.text, as: PageCursorState<Tool.Position>.self, for: .pageCursor(Tool.name))
                guard state.filters == filters.bytes else {
                    throw .cursorInvalid
                }
                position = state.position
            } else {
                position = nil
            }
            let page = try await begin(Tool.self, invocation, account: call.accounts.resolved) {
                () async throws(ToolError) -> PageResult<Tool.Item, Tool.Summary, Tool.Position> in
                try await Tool.page(call.input, after: position, limit: limit, call.context)
            }
            return try trimmed(page, tool: Tool.self, filters: filters.bytes, tokens: tokens)
        }
    }

    /// Runs a command tool: the body's plan, then the gateway (step 14), then the report with the outcome rebuilt
    /// from committed data. The activity assertion covers the plan and the submission, ends before the follow-up waits
    /// on the change feed, and is taken again for the report's rebuild, so App Nap returns while the call waits (5.9
    /// step 12, 12.2).
    static func command<Tool: CommandTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> ToolResultBody {
        await answer {
            () async throws(ToolError) -> ToolResultBody in
            let call = try await prepare(Tool.self, invocation, framework: CommandArguments.self)
            guard let grant = call.accounts.resolved else {
                throw .internalFault(FaultReference.logged("a command call resolved no account"))
            }
            let context = CommandContext(
                reads: call.context.withoutRaised, drafts: CommandDrafts(),
                interaction: Interaction(route: InteractionRoute(peer: invocation.peer, rendering: invocation.client.elicitation)))
            // Step 12's signpost spans the call from here; its assertion only the parts that run.
            let signpost = Signposts.begin(.accessCall)
            defer {
                signpost.end()
            }
            let step = try await asserted(Tool.self, invocation) { () async throws(ToolError) -> CommandStep<Tool.Output> in
                let plan = try await withinDeadline(Tool.self, invocation, account: grant) { () async throws(ToolError) -> CommandPlan<Tool.Outcome> in
                    try await Tool.plan(call.input, context)
                }
                switch plan {
                case .alreadyDone(let outcome):
                    return .answered(OperationReports.alreadyDone(tool: Tool.name, outcome: outcome))
                case .submit(let prepared, let charges):
                    let identity: CallIdentity = call.framework.clientRequestID.map(CallIdentity.request) ?? invocation.line
                    let wait = min(Duration.seconds(call.framework.waitSeconds), Tool.deadline.duration)
                    let commandCall = CommandCall(
                        client: invocation.client.key, grant: grant, tool: Tool.name, classes: Set([Tool.actionClass]).union(Tool.alsoActsIn),
                        digest: try CommandIdentity.digest(of: Tool.Input.shape.encode(call.input)), identity: identity,
                        followUp: FollowUp(wait: wait, progress: CallProgress(reporter: invocation.progress)))
                    return .started(try await invocation.services.gateway.submit(prepared, charges: charges, call: commandCall))
                }
            }
            let report: Tool.Output
            switch step {
            case .answered(let answered):
                report = answered
            case .started(let started):
                let record = try await invocation.services.gateway.follow(started)
                report = try await asserted(Tool.self, invocation) { () async throws(ToolError) -> Tool.Output in
                    try await reportOf(Tool.self, record, grant: grant, keys: invocation.services.gateway.keys)
                }
            }
            return try encode(Tool.Output.shape.encode(report))
        }
    }

    /// Runs a framework operation tool over the caller's operations.
    static func operation<Tool: OperationTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> ToolResultBody {
        await answer {
            () async throws(ToolError) -> ToolResultBody in
            let call = try await prepare(Tool.self, invocation, framework: NoFrameworkArguments.self)
            let desk = OperationDesk(
                client: invocation.client.key, grants: invocation.holding, gateway: invocation.services.gateway,
                reporters: invocation.services.reporters, tool: Tool.name)
            let output = try await begin(Tool.self, invocation, account: call.accounts.resolved) { () async throws(ToolError) -> Tool.Output in
                try await Tool.run(call.input, OperationContext(desk: desk))
            }
            return try encode(Tool.Output.shape.encode(output))
        }
    }

    /// The report of `record`, a command `Tool` started, with its outcome rebuilt by the tool's `outcome(of:)`.
    static func reportOf<Tool: CommandTool>(
        _ tool: Tool.Type, _ record: OperationRecord, grant: AccessGrant, keys: any AccessKeySource
    ) async throws(ToolError) -> OperationReport<Tool.Outcome> {
        guard case .agentAccess(let origin) = record.origin else {
            throw .operationNotFound
        }
        let context = OutcomeContext(reads: AccountReads(grant: grant), client: origin.client, keys: keys)
        return try await OperationReports.report(OperationHandle(record.command), tool: Tool.name, status: record.status) {
            success async throws(ToolError) -> Tool.Outcome in
            try await Tool.outcome(of: FinishedOperation(id: record.command, origin: origin, account: grant.account, success: success), context)
        }
    }

    /// The tool error of a failed step as the call's result.
    private static func answer(_ steps: () async throws(ToolError) -> ToolResultBody) async -> ToolResultBody {
        do throws(ToolError) {
            return try await steps()
        } catch {
            return error.resultBody
        }
    }

    /// Steps 6 to 10 and the context of step 13.
    private static func prepare<Tool: AccessTool, Framework: FrameworkArguments>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, framework: Framework.Type
    ) async throws(ToolError) -> PreparedCall<Tool.Input, Framework> {
        // Step 6: strip the framework arguments, then decode each part.
        guard let arguments = invocation.arguments ?? emptyArguments?.root else {
            throw .internalFault(FaultReference.logged("the empty arguments object did not parse"))
        }
        let parts = try split(arguments, frameworkNames: Framework.names)
        let input: Tool.Input
        let frameworkValues: Framework
        do throws(SchemaFault) {
            input = try Tool.Input.shape.decode(parts.tool.root)
            frameworkValues = try Framework.shape.decode(parts.framework.root)
        } catch {
            throw .invalidArgument(error)
        }
        // Step 7: a raising argument needs a grant holding the raised scope and class; checked again for the resolved
        // account below.
        let raises = Tool.scope.raises.filter { $0.applies(to: input) }
        for raise in raises where !invocation.client.grants.contains(where: { raised($0, raise) }) {
            throw .scopeInsufficient(raise.scope)
        }
        // Step 8: the account, reading the offering facts only now; the call demands the accounts it resolved (2.4).
        let accounts = try await resolveAccount(Tool.self, arguments: parts.tool.root, invocation: invocation)
        await invocation.services.demand.called(accounts.grants.map(\.account))
        for raise in raises {
            // The catalog refuses a raising rule on a tool with no account field, so a raise always has one grant.
            guard case .one(let grant) = accounts else {
                throw .internalFault(FaultReference.logged("a raising rule on a call that resolved no account"))
            }
            guard raised(grant, raise) else {
                throw .scopeInsufficient(raise.scope)
            }
        }
        // Steps 9 and 10: the gates that apply to this input, for the resolved account (an account gate for every
        // account the call acts under).
        var rooms: [FieldName: GatedRoom] = [:]
        for gate in Tool.gate.applying(to: input) {
            try await check(gate, input: input, accounts: accounts, facts: invocation.facts, rooms: &rooms)
        }
        let digest = try CommandIdentity.digest(of: Tool.Input.shape.encode(input))
        let submitter = accounts.resolved.map { grant in
            QuerySubmitter(
                gateway: invocation.services.gateway,
                call: QuerySubmissionCall(client: invocation.client.key, grant: grant, tool: Tool.name, digest: digest))
        }
        let raisedCommands: RaisedCommands? =
            if let submitter, let raise = raises.first { RaisedCommands(submitter: submitter, actionClass: raise.actionClass) } else { nil }
        let context = QueryContext(
            client: invocation.client, resolved: accounts.resolved.map(AccountReads.init(grant:)),
            accounts: accounts.grants.map(AccountReads.init(grant:)), gatedRooms: rooms, budget: .full,
            progress: CallProgress(reporter: invocation.progress), local: LocalCommands(submitter: submitter), raised: raisedCommands,
            keys: invocation.services.gateway.keys)
        return PreparedCall(input: input, framework: frameworkValues, accounts: accounts, context: context)
    }

    /// Steps 12 and 13 for a body that answers by itself: the begin step around the body under its deadline.
    private static func begin<Tool: AccessTool, Result: Sendable>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, account: AccessGrant?,
        _ body: @escaping @Sendable () async throws(ToolError) -> Result
    ) async throws(ToolError) -> Result {
        try await held(Tool.self, invocation) { () async throws(ToolError) -> Result in
            try await withinDeadline(Tool.self, invocation, account: account, body)
        }
    }

    /// Step 12's signpost (`access.call`) and activity assertion (never during a wait), held until `work` returns.
    private static func held<Tool: AccessTool, Result: Sendable>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, _ work: () async throws(ToolError) -> Result
    ) async throws(ToolError) -> Result {
        let signpost = Signposts.begin(.accessCall)
        defer {
            signpost.end()
        }
        return try await asserted(Tool.self, invocation, work)
    }

    /// Step 12's activity assertion, held while `work` runs: none for a tool whose effect waits, and none while a
    /// command's follow-up waits, which runs outside it (5.9 step 12, 12.2).
    private static func asserted<Tool: AccessTool, Result: Sendable>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, _ work: () async throws(ToolError) -> Result
    ) async throws(ToolError) -> Result {
        let held: (any HeldActivity)? =
            switch Tool.effect {
            case .waits: nil
            case .readsLocalState, .reads, .command: invocation.services.activity.begin(.agentAccessCall)
            }
        defer {
            held?.end()
        }
        return try await work()
    }

    /// Step 13 under the tool's deadline, which answers `waiting_for_owner` for a store read or a plan, and
    /// `server_unreachable` naming the account's server for a read that asks it, never a hang. A command's follow-up
    /// is bounded by its own `wait_seconds` and answers the operation's current state.
    private static func withinDeadline<Tool: AccessTool, Result: Sendable>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, account: AccessGrant?,
        _ body: @escaping @Sendable () async throws(ToolError) -> Result
    ) async throws(ToolError) -> Result {
        let onDeadline: ToolError =
            switch (Tool.latency, account) {
            case (.homeserverRead, .some(let grant)): .serverUnreachable(grant.user.server)
            case (.homeserverRead, .none), (.storeRead, _), (.storeReadDecrypting, _), (.commandToInbox, _), (.wait, _): .waitingForOwner
            }
        return try await CallDeadline.run(Tool.deadline.duration, time: invocation.services.gateway.time, onDeadline: onDeadline, body)
    }

    /// Step 15: the structured content and its text mirror within the result budget.
    static func encode(_ structured: JSONValue) throws(ToolError) -> ToolResultBody {
        let text = String(decoding: structured.encoded(), as: UTF8.self)
        guard text.count <= ResultBudget.maximumCharacters else {
            throw .resultTooLarge
        }
        return ToolResultBody(content: [.text(text)], structured: structured, status: .success, meta: [:])
    }

    /// A page stopped at the budget: as many entries as fit, at least one, with the cursor of the last entry kept
    /// when more follow it (7.1). A page whose first item alone passes the budget is `result_too_large`.
    private static func trimmed<Tool: PagedTool>(
        _ page: PageResult<Tool.Item, Tool.Summary, Tool.Position>, tool: Tool.Type, filters: [UInt8], tokens: AccessTokens
    ) throws(ToolError) -> ToolResultBody {
        var kept = page.entries.count
        while true {
            let entries = page.entries.prefix(kept)
            let more = kept < page.entries.count || page.continuation == .more
            let cursor: PageCursorText?
            if more, let last = entries.last {
                cursor = PageCursorText(
                    try tokens.seal(PageCursorState(position: last.position, filters: filters), for: .pageCursor(Tool.name)))
            } else {
                cursor = nil
            }
            let output = Page<Tool.Item, Tool.Summary>(items: entries.map(\.item), summary: page.summary, nextCursor: cursor)
            do throws(ToolError) {
                return try encode(Tool.Output.shape.encode(output))
            } catch {
                guard case .resultTooLarge = error, kept > 1 else {
                    throw error
                }
                kept -= 1
            }
        }
    }

    /// The call's `limit` within the tool's page size, or its default.
    private static func pageLimit(_ limit: Int64?, size: PageSize) throws(ToolError) -> ToolPageLimit {
        guard let limit else {
            return ToolPageLimit(count: Int(size.standard))
        }
        guard (1...size.maximum).contains(limit) else {
            throw .invalidArgument(.invalid(JSONPointer.root.appending(.member("limit")), .range))
        }
        return ToolPageLimit(count: Int(limit))
    }

    /// The arguments object split into the tool's members and the framework's, each as a document of its own, so the
    /// tool's shape still refuses an unknown member and the framework's never reach the body.
    private static func split(_ arguments: JSONView, frameworkNames: Set<String>) throws(ToolError) -> ArgumentParts {
        guard arguments.kind == .object, let members = try? arguments.members() else {
            throw .invalidArgument(.invalid(JSONPointer.root, .type(.object)))
        }
        var tool: [JSONObject.Member] = []
        var framework: [JSONObject.Member] = []
        for member in members {
            guard let value = try? member.value.value() else {
                throw .invalidArgument(.invalid(JSONPointer.root, .type(.object)))
            }
            if frameworkNames.contains(member.key.rawValue) {
                framework.append(JSONObject.Member(key: member.key, value: value))
            } else {
                tool.append(JSONObject.Member(key: member.key, value: value))
            }
        }
        guard members.count == Set(members.map(\.key.rawValue)).count,
            let toolDocument = try? JSONDocument.parse(JSONValue.object(JSONObject(members: tool)).encoded()),
            let frameworkDocument = try? JSONDocument.parse(JSONValue.object(JSONObject(members: framework)).encoded())
        else {
            throw .invalidArgument(.invalid(JSONPointer.root, .type(.object)))
        }
        return ArgumentParts(tool: toolDocument, framework: frameworkDocument)
    }

    /// Whether `grant` holds a raising rule's scope and admits its class without a step.
    private static func raised<Input: ToolInput>(_ grant: AccessGrant, _ raise: ScopeRaise<Input>) -> Bool {
        grant.scope >= raise.scope && grant.admitsWithoutStep(raise.actionClass)
    }

    /// Step 8: the grants the call acts under. With an `account` argument, the holding grant of that user (whose
    /// account gate step 9 then checks, so a granted account whose server refuses answers that fact) or
    /// `account_not_found`; without one, the only unnamed choice, or `account_required` listing the choices when there
    /// are several. The choices are the accounts the listing names (5.6), read here and not before, so a call refused
    /// at step 6 or 7 has read no account fact. A tool with no account field acts under its only choice, or every
    /// choice.
    private static func resolveAccount<Tool: AccessTool>(
        _ tool: Tool.Type, arguments: JSONView, invocation: ToolInvocation
    ) async throws(ToolError) -> CallAccounts {
        let hasAccountField = Tool.Input.shape.fields.contains { $0.name.rawValue == "account" }
        if hasAccountField, let named = arguments["account"], !named.isNull {
            guard let reference = try? AccountRef(schemaJSON: named), let grant = invocation.holding.first(where: { $0.user == reference.user })
            else {
                throw .accountNotFound
            }
            return .one(grant)
        }
        let offering = await CallGrants.offering(
            readsFacts: Tool.gate.listingReadsAccountFacts, among: invocation.holding, facts: invocation.facts
        ) { capabilities in Tool.gate.holdsForListing { $0.verdict(capabilities) } }
        // A tool offered on no account still reaches step 9 and is refused with the fact that keeps it off the
        // listing, rather than an account error naming no account.
        let choices = offering.isEmpty ? invocation.holding : offering
        guard hasAccountField else {
            guard choices.count == 1, let only = choices.first else {
                return .every(choices)
            }
            return .one(only)
        }
        switch choices.count {
        case 0: throw .accountNotFound
        case 1:
            guard let only = choices.first else {
                throw .accountNotFound
            }
            return .one(only)
        default: throw .accountRequired(choices.map { AccountRef($0.user) })
        }
    }

    /// Checks one applied gate: an account gate under each grant the call acts under, a room gate under the one
    /// resolved grant, resolving its conversation once per argument. The room cache is keyed by field alone because a
    /// room gate only ever runs under one grant: the catalog refuses a room gate on a tool with no account field.
    private static func check<Input: ToolInput>(
        _ gate: AppliedGate<Input>, input: Input, accounts: CallAccounts, facts: any AccountFactsSource,
        rooms: inout [FieldName: GatedRoom]
    ) async throws(ToolError) {
        switch gate {
        case .account(let accountGate):
            for grant in accounts.grants {
                let capabilities = try await facts.capabilities(of: grant)
                if case .fails(let failure) = accountGate.verdict(capabilities) {
                    throw failure.toolError
                }
            }
        case .room(let roomGate, let argument):
            guard case .one(let grant) = accounts else {
                throw .internalFault(FaultReference.logged("a room gate on a call that resolved no account"))
            }
            guard let name = Input.shape.fieldName(reading: argument) else {
                throw .internalFault(FaultReference.logged("a room gate names no input field"))
            }
            let room: GatedRoom
            if let resolved = rooms[name] {
                room = resolved
            } else {
                room = try await facts.room(input[keyPath: argument], under: grant)
                rooms[name] = room
            }
            if case .fails(let failure) = roomGate.verdict(room.capabilities) {
                throw failure.toolError
            }
        }
    }
}

/// What steps 6 to 10 produced for one call.
private struct PreparedCall<Input: ToolInput, Framework: FrameworkArguments>: Sendable {
    /// The decoded input.
    let input: Input
    /// The decoded framework arguments.
    let framework: Framework
    /// The grants the call acts under.
    let accounts: CallAccounts
    /// The body's context.
    let context: QueryContext
}

/// The arguments object split in two.
private struct ArgumentParts {
    /// The tool's members.
    let tool: JSONDocument
    /// The framework's members.
    let framework: JSONDocument
}

/// The grants a call acts under once step 8 ran: one resolved grant, or every unnamed choice for a tool with no
/// account field and several accounts. Only `.one` can carry a room gate or a raising rule, so neither is ever decided
/// on one account's facts for another.
enum CallAccounts: Sendable {
    /// The grant the account argument named, or the only offering grant.
    case one(AccessGrant)
    /// Every unnamed choice, for a tool with no account field.
    case every([AccessGrant])

    /// The resolved grant, when there is one.
    var resolved: AccessGrant? {
        guard case .one(let grant) = self else {
            return nil
        }
        return grant
    }

    /// Every grant the call acts under.
    var grants: [AccessGrant] {
        switch self {
        case .one(let grant): [grant]
        case .every(let grants): grants
        }
    }
}

/// A page cursor's sealed state (agent access 4.8, 7.1): the engine's position and the digest of the call's filters,
/// so a cursor used with other filters is `cursor_invalid`.
struct PageCursorState<Position: TokenState>: TokenState {
    /// The engine's position.
    let position: Position
    /// SHA-256 of the decoded input.
    let filters: [UInt8]

    /// A state from its parts.
    init(position: Position, filters: [UInt8]) {
        self.position = position
        self.filters = filters
    }

    /// Decodes `{"position", "filters"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        position = try Position(json: try json.member("position"))
        let text = try json.decode(String.self, at: "filters")
        guard let bytes = try? Base64URL.decode(text) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.pageCursor.filters")))
        }
        filters = Array(bytes)
    }

    /// Encodes `{"position", "filters"}`.
    func jsonValue() -> JSONValue {
        ["position": position.jsonValue(), "filters": .string(Base64URL.encode(Data(filters)))]
    }
}

/// Where a command call's asserted part left it: answered by its plan, or a command started that the follow-up waits
/// on after the assertion ends.
private enum CommandStep<Output: Sendable>: Sendable {
    /// The plan answered `already_done`; nothing was submitted.
    case answered(Output)
    /// A command was submitted, or a retry joined its operation.
    case started(StartedCommand)
}
