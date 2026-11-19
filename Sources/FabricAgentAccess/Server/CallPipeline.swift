internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricRuntime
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
    static func query<Tool: QueryTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> CallOutcome {
        await answer(invocation.audit) {
            () async throws(ToolError) -> ToolResultBody in
            let call = try await prepare(Tool.self, invocation, framework: NoFrameworkArguments.self)
            let output = try await begin(Tool.self, invocation, account: call.accounts.resolved) { () async throws(ToolError) -> Tool.Output in
                try await Tool.run(call.input, call.context)
            }
            return try encode(Tool.Output.shape.encode(output))
        }
    }

    /// Runs a paged tool: opens the cursor under the call's filters, reads one page and stops it at the budget.
    static func paged<Tool: PagedTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> CallOutcome {
        await answer(invocation.audit) {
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
    ///
    /// Step 14's interactions (4.7): a step's `requestState` re-reads its stored step and never plans again; a
    /// confirmation's `requestState` or token, accepted once by the ledger, re-runs the plan with the prompt confirmed;
    /// a confirmation the body asks is answered by the request's route; a step plan stores the step and answers by the
    /// step's route.
    static func command<Tool: CommandTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> CallOutcome {
        await answer(invocation.audit) {
            () async throws(ToolError) -> CallOutcome in
            let call: PreparedCall<Tool.Input, CommandArguments>
            do throws(ToolError) {
                call = try await prepare(Tool.self, invocation, framework: CommandArguments.self)
            } catch {
                // A retry its gates refuse because the first call's effect landed: that call's operation (6.3).
                if let joined = try await gatedRetry(Tool.self, invocation, refusal: error) {
                    return joined
                }
                throw error
            }
            guard let grant = call.accounts.resolved else {
                throw .internalFault(FaultReference.logged("a command call resolved no account"))
            }
            let digest = try CommandIdentity.digest(of: Tool.Input.shape.encode(call.input))
            let tokens = try await call.context.tokens()
            let wait = min(Duration.seconds(call.framework.waitSeconds), Tool.deadline.duration)
            if let retried = try await stepRetry(Tool.self, invocation, tokens: tokens, digest: digest, grant: grant, wait: wait) {
                return retried
            }
            if let joined = try await confirmedRetry(Tool.self, call, invocation, digest: digest, grant: grant, wait: wait) {
                return joined
            }
            // Step 11: the files, before anything begins; a file step not yet allowed answers with its report.
            let intake = try await takeFiles(Tool.self, call, invocation, grant: grant, wait: wait)
            let files: StagedFiles
            let fileStep: AccessStepRow?
            switch intake {
            case .waiting(let row):
                return try await stepAnswer(Tool.self, row, invocation, tokens: tokens, digest: digest, grant: grant, wait: .zero)
            case .taken(let staged, let step):
                files = staged
                fileStep = step
            }
            // Step 16's release of staged files the plan did not take.
            defer {
                files.releaseUntaken()
            }
            let route = InteractionRoute(peer: invocation.peer, rendering: invocation.client.elicitation)
            let confirmed = try await confirmations(Tool.self, invocation, token: call.framework.confirmation, tokens: tokens, digest: digest)
            let context = CommandContext(
                reads: call.context.withoutRaised, drafts: CommandDrafts(), interaction: Interaction(route: route, confirmed: confirmed.keys),
                files: files)
            // Step 12's signpost spans the call from here; its assertion only the parts that run.
            let signpost = Signposts.begin(.accessCall)
            defer {
                signpost.end()
            }
            let step = try await asserted(Tool.self, invocation) { () async throws(ToolError) -> CommandStep<Tool.Output> in
                let classes = Set([Tool.actionClass]).union(Tool.alsoActsIn)
                let identity: CallIdentity =
                    fileStep.map { CallIdentity.step($0.command) } ?? call.framework.clientRequestID.map(CallIdentity.request) ?? invocation.line
                let commandCall = CommandCall(
                    client: invocation.client.key, clientName: invocation.client.name, grant: grant, tool: Tool.name, classes: classes, rate: Tool.rate, digest: digest, identity: identity,
                    followUp: FollowUp(wait: wait, progress: CallProgress(reporter: invocation.progress)))
                let plan: CommandPlan<Tool.Outcome>
                do throws(ToolError) {
                    plan = try await withinDeadline(Tool.self, invocation, account: grant) { () async throws(ToolError) -> CommandPlan<Tool.Outcome> in
                        try await Tool.plan(call.input, context)
                    }
                } catch {
                    guard case .confirmationRequired(.asked(let prompt)) = error else {
                        // A retry whose first call's effect landed: its operation, not the plan's refusal (6.3).
                        if let joined = try await retried(commandCall, gateway: invocation.services.gateway, else: error) {
                            return .started(joined)
                        }
                        throw error
                    }
                    return .confirming(prompt)
                }
                // What other people would see must be what the description says (`OthersSee`): a command with an
                // effect the tool does not declare is refused before anything is stored or submitted.
                if let seen = plan.prepared?.othersSee, !seen.isSubset(of: Tool.othersSee) {
                    throw .internalFault(FaultReference.logged("a tool prepared a command whose effect on other people its description does not state"))
                }
                switch plan {
                case .alreadyDone(let outcome):
                    // A retry whose first call reached the state: its operation, not a second answer (6.3).
                    if let joined = try await retried(commandCall, gateway: invocation.services.gateway, else: nil) {
                        return .started(joined)
                    }
                    return .answered(OperationReports.alreadyDone(tool: Tool.name, outcome: outcome))
                case .submit(let prepared, let charges):
                    return .started(try await invocation.services.gateway.submit(prepared, charges: charges, call: commandCall))
                case .afterFabricStep(let fabricStep, let prepared, let charges):
                    // A retry whose first call submitted with no step: its operation, never a step whose Allow would
                    // act a second time (6.3).
                    if let joined = try await invocation.services.gateway.requestCommand(commandCall) {
                        return .started(joined)
                    }
                    return .stepped(
                        try await invocation.services.gateway.storeStep(
                            fabricStep, prepared, charges: charges, call: commandCall, request: call.framework.clientRequestID, after: fileStep?.id))
                }
            }
            let report: Tool.Output
            switch step {
            case .confirming(let prompt):
                return try await askConfirmation(
                    prompt, tool: Tool.name, route: route, confirmed: confirmed, digest: digest, tokens: tokens,
                    ledger: invocation.services.confirmations)
            case .answered(let answered):
                report = answered
            case .started(let started):
                invocation.audit.operation(started.record.command)
                let record = try await invocation.services.gateway.follow(started)
                report = try await asserted(Tool.self, invocation) { () async throws(ToolError) -> Tool.Output in
                    try await reportOf(Tool.self, record, grant: grant, gateway: invocation.services.gateway)
                }
            case .stepped(let stored):
                return try await stepAnswer(Tool.self, stored.row, invocation, tokens: tokens, digest: digest, grant: grant, wait: wait)
            }
            return .complete(try encode(Tool.Output.shape.encode(report)))
        }
    }

    /// The operation an earlier call of this `client_request_id` made (6.3, AA-G16), for a call whose plan no longer
    /// acts: the plan answered `alreadyDone`, or refused with `planFailure`, because that call's effect landed. That
    /// operation is the command of the request ID's name or the Fabric-side step the call stored (4.7,
    /// `CommandGateway.existing`). A request ID used with other arguments is `request_id_conflict`; `nil` when no
    /// earlier call made one, so the plan's answer stands. A lookup that fails leaves the plan's refusal standing;
    /// after `alreadyDone` the call answers the lookup's failure, since it cannot tell whether an earlier operation
    /// exists, and an `already_done` with no operation would say none does.
    private static func retried(_ call: CommandCall, gateway: CommandGateway, else planFailure: ToolError?) async throws(ToolError) -> StartedCommand? {
        do {
            return try await gateway.existing(call)
        } catch {
            guard case .requestIdConflict = error else {
                throw planFailure ?? error
            }
            throw error
        }
    }

    /// A retry the gates refuse because the first call's effect landed (6.3, AA-G16): an accepted invitation is no
    /// longer pending, a left conversation no longer joined. When the call names a `client_request_id` whose command or
    /// Fabric-side step exists (`CommandGateway.existing`), it is answered with that operation's report (its origin the
    /// call's own), or `request_id_conflict`; any other refusal, or a call no earlier call of its request ID made an
    /// operation for, keeps the gate's answer.
    private static func gatedRetry<Tool: CommandTool>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, refusal: ToolError
    ) async throws(ToolError) -> CallOutcome? {
        switch refusal {
        case .noPendingInvite, .notInConversation, .notPermittedInConversation: break
        default: return nil
        }
        guard let arguments = invocation.arguments, let parts = try? split(arguments, frameworkNames: CommandArguments.names),
            let framework = try? CommandArguments.shape.decode(parts.framework.root), let request = framework.clientRequestID,
            let input = try? Tool.Input.shape.decode(parts.tool.root)
        else {
            return nil
        }
        let accounts = try await resolveAccount(Tool.self, arguments: parts.tool.root, invocation: invocation)
        guard let grant = accounts.resolved else {
            return nil
        }
        let wait = min(Duration.seconds(framework.waitSeconds), Tool.deadline.duration)
        let call = CommandCall(
            client: invocation.client.key, clientName: invocation.client.name, grant: grant, tool: Tool.name,
            classes: Set([Tool.actionClass]).union(Tool.alsoActsIn), rate: Tool.rate, digest: try CommandIdentity.digest(of: Tool.Input.shape.encode(input)),
            identity: .request(request), followUp: FollowUp(wait: wait, progress: CallProgress(reporter: invocation.progress)))
        guard let started = try await retried(call, gateway: invocation.services.gateway, else: refusal) else {
            return nil
        }
        invocation.audit.operation(started.record.command)
        let record = try await invocation.services.gateway.follow(started)
        let report = try await asserted(Tool.self, invocation) { () async throws(ToolError) -> Tool.Output in
            try await reportOf(Tool.self, record, grant: grant, gateway: invocation.services.gateway)
        }
        return .complete(try encode(Tool.Output.shape.encode(report)))
    }

    /// A step's retry (4.7): a `requestState` that opens as this tool's step state for these arguments names a stored
    /// step of this client and account; the call waits up to `wait_seconds` for its answer and reports, never planning
    /// again. `nil` when the request carries no such state.
    private static func stepRetry<Tool: CommandTool>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, tokens: AccessTokens, digest: ArgumentDigest, grant: AccessGrant, wait: Duration
    ) async throws(ToolError) -> CallOutcome? {
        guard let text = invocation.requestState, let state = try? tokens.open(text, as: StepRequestState.self, for: .stepState(Tool.name)),
            state.arguments == digest.bytes, let id = try? StepID(bytes: state.step)
        else {
            return nil
        }
        let gateway = invocation.services.gateway
        let row: AccessStepRow?
        do {
            row = try await gateway.steps.store.step(id)
        } catch {
            throw ToolError(store: error)
        }
        guard let row, row.client == invocation.client.key, row.account == grant.account else {
            throw .operationNotFound
        }
        // A file step's retry continues the call once the step is allowed: step 11 joins the same step.
        guard row.kind != .fileFromThisMac else {
            return nil
        }
        invocation.audit.operation(row.command)
        let followed = try await gateway.followStep(row, wait: wait)
        return .complete(try await stepReport(Tool.self, followed, invocation, grant: grant))
    }

    /// A retry of a confirmed call (4.7, 7.4): a call that carries a confirmation (its token or a confirmation's
    /// `requestState`) and a `client_request_id` whose operation exists is answered with that operation's report, never
    /// planned again, so a retry that replays the used token joins the first operation; the same id with other
    /// arguments is `request_id_conflict`. `nil` for any other call.
    private static func confirmedRetry<Tool: CommandTool>(
        _ tool: Tool.Type, _ call: PreparedCall<Tool.Input, CommandArguments>, _ invocation: ToolInvocation, digest: ArgumentDigest,
        grant: AccessGrant, wait: Duration
    ) async throws(ToolError) -> CallOutcome? {
        guard call.framework.confirmation != nil || invocation.requestState != nil, let request = call.framework.clientRequestID else {
            return nil
        }
        let commandCall = CommandCall(
            client: invocation.client.key, clientName: invocation.client.name, grant: grant, tool: Tool.name,
            classes: Set([Tool.actionClass]).union(Tool.alsoActsIn), rate: Tool.rate, digest: digest, identity: .request(request),
            followUp: FollowUp(wait: wait, progress: CallProgress(reporter: invocation.progress)))
        guard let joined = try await invocation.services.gateway.existing(commandCall) else {
            return nil
        }
        invocation.audit.operation(joined.record.command)
        let record = try await invocation.services.gateway.follow(joined)
        let report = try await asserted(Tool.self, invocation) { () async throws(ToolError) -> Tool.Output in
            try await reportOf(Tool.self, record, grant: grant, gateway: invocation.services.gateway)
        }
        return .complete(try encode(Tool.Output.shape.encode(report)))
    }

    /// Step 11 for a command tool's `FileInput` fields (7.7).
    private static func takeFiles<Tool: CommandTool>(
        _ tool: Tool.Type, _ call: PreparedCall<Tool.Input, CommandArguments>, _ invocation: ToolInvocation, grant: AccessGrant, wait: Duration
    ) async throws(ToolError) -> FileIntakeResult {
        let fields = try FileFields.values(in: invocation.arguments, fields: Tool.Input.shape.fields)
        guard !fields.isEmpty else {
            return .taken(StagedFiles.none(), step: nil)
        }
        let intake = FileIntakeCall(
            client: invocation.client.key, clientName: invocation.client.name, grant: grant, tool: Tool.name, actionClass: Tool.actionClass,
            room: call.context.gatedRoom,
            connection: invocation.connection, wait: wait)
        return try await FileIntakeStep.run(fields, call: intake, gateway: invocation.services.gateway, services: invocation.services.files)
    }

    /// The prompts this call already confirmed (4.7): from a confirmation's `requestState` with the client's answer
    /// (modern and legacy re-entry), or from the token fallback's `confirmation` argument. Each is accepted once by the
    /// ledger; one of another start, expired, replayed or for other arguments confirms nothing, so the body asks again
    /// and nothing is done twice; a declined answer is `confirmation_declined`; a full used set is `busy`.
    private static func confirmations<Tool: CommandTool>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, token: ConfirmationArgument?, tokens: AccessTokens, digest: ArgumentDigest
    ) async throws(ToolError) -> ConfirmedPrompts {
        let ledger = invocation.services.confirmations
        if let text = invocation.requestState, let state = try? tokens.open(text, as: ConfirmationState.self, for: .confirmationState(Tool.name)) {
            guard state.arguments == digest.bytes, try await accepted(state, by: ledger) else {
                return ConfirmedPrompts(keys: [])
            }
            switch invocation.inputResponses[state.asking].map(ConfirmationForm.answer) {
            case .accepted: return ConfirmedPrompts(keys: Set(state.answered).union([state.asking]))
            case .declined, .dismissed: throw .confirmationDeclined
            case nil: return ConfirmedPrompts(keys: Set(state.answered))
            }
        }
        if let token, let state = try? tokens.open(token.text, as: ConfirmationState.self, for: .confirmationToken(Tool.name)) {
            guard state.arguments == digest.bytes, try await accepted(state, by: ledger) else {
                return ConfirmedPrompts(keys: [])
            }
            return ConfirmedPrompts(keys: Set(state.answered).union([state.asking]))
        }
        return ConfirmedPrompts(keys: [])
    }

    /// Whether the ledger accepts `state` once; a full used set is `busy`.
    private static func accepted(_ state: ConfirmationState, by ledger: ConfirmationLedger) async throws(ToolError) -> Bool {
        switch await ledger.accept(state) {
        case .accepted: return true
        case .refused: return false
        case .full: throw .busy(retryAfter: .seconds(1))
        }
    }

    /// The answer to a confirmation the body asked (4.7), by the request's route: MRTR `input_required` or the legacy
    /// adapter's `elicitation/create` with one form request and the sealed `requestState`, or `confirmation_required`
    /// with a single-use token.
    private static func askConfirmation(
        _ prompt: ConfirmationPrompt, tool: ToolName, route: InteractionRoute, confirmed: ConfirmedPrompts, digest: ArgumentDigest,
        tokens: AccessTokens, ledger: ConfirmationLedger
    ) async throws(ToolError) -> CallOutcome {
        let state = ConfirmationState(
            arguments: digest.bytes, answered: confirmed.keys.sorted(), asking: prompt.key, expires: await ledger.expiryOfNewToken(),
            epoch: ledger.epoch.bytes, nonce: ConfirmationState.freshNonce())
        switch route {
        case .inputRequired, .legacyElicitation:
            let request = InputRequestEntry(key: prompt.key, request: .form(message: prompt.text, requestedSchema: ConfirmationForm.schema))
            return .inputRequired(InputRequests(entries: [request]), state: try tokens.seal(state, for: .confirmationState(tool)))
        case .tokenFallback:
            throw .confirmationRequired(.issued(prompt, token: try tokens.seal(state, for: .confirmationToken(tool))))
        }
    }

    /// The answer to a stored or joined step (4.7): by the URL route, at once, while it is pending; otherwise the
    /// complete report after waiting up to `wait_seconds` for the user's answer.
    private static func stepAnswer<Tool: CommandTool>(
        _ tool: Tool.Type, _ row: AccessStepRow, _ invocation: ToolInvocation, tokens: AccessTokens, digest: ArgumentDigest, grant: AccessGrant,
        wait: Duration
    ) async throws(ToolError) -> CallOutcome {
        let gateway = invocation.services.gateway
        invocation.audit.operation(row.command)
        let route = StepRoute(peer: invocation.peer, rendering: invocation.client.stepURLs)
        if row.state == .pending, route != .complete {
            let keys = try await gateway.keys.keys(for: row.account)
            let url = StepURL.text(of: row.id, token: StepSealer.activationToken(of: row.id, keys: keys))
            let elicitation: String =
                switch route {
                case .legacyURL: await gateway.steps.elicitations.issue(for: row.id, on: invocation.connection)
                case .modernURL, .complete: Base64URL.encode(Data(ConfirmationState.freshNonce()))
                }
            let request = InputRequestEntry(key: "step", request: .url(message: StepURL.message, url: url, elicitationId: elicitation))
            let state = try tokens.seal(StepRequestState(step: row.id.bytes, arguments: digest.bytes), for: .stepState(Tool.name))
            return .inputRequired(InputRequests(entries: [request]), state: state)
        }
        let followed = try await gateway.followStep(row, wait: wait)
        return .complete(try await stepReport(Tool.self, followed, invocation, grant: grant))
    }

    /// The report of a step's operation, as `get_operation` would build it.
    private static func stepReport<Tool: CommandTool>(
        _ tool: Tool.Type, _ row: AccessStepRow, _ invocation: ToolInvocation, grant: AccessGrant
    ) async throws(ToolError) -> ToolResultBody {
        let gateway = invocation.services.gateway
        let record = try await gateway.operation(row.command, account: row.account, client: invocation.client.key)
        let report = try await reportOf(Tool.self, record, grant: grant, gateway: gateway)
        return try encode(Tool.Output.shape.encode(report))
    }

    /// Runs a framework operation tool over the caller's operations.
    static func operation<Tool: OperationTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> CallOutcome {
        await answer(invocation.audit) {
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
        _ tool: Tool.Type, _ record: OperationRecord, grant: AccessGrant, gateway: CommandGateway
    ) async throws(ToolError) -> OperationReport<Tool.Outcome> {
        guard case .agentAccess(let origin) = record.origin else {
            throw .operationNotFound
        }
        let context = OutcomeContext(reads: AccountReads(grant: grant, source: gateway.reads), client: origin.client, keys: gateway.keys)
        return try await OperationReports.report(OperationHandle(record.command), tool: Tool.name, status: record.status, approval: record.approval) {
            success async throws(ToolError) -> Tool.Outcome in
            try await Tool.outcome(of: FinishedOperation(id: record.command, origin: origin, account: grant.account, success: success), context)
        }
    }

    /// The tool error of a failed step as the call's result.
    private static func answer(_ audit: CallAudit, _ steps: () async throws(ToolError) -> ToolResultBody) async -> CallOutcome {
        do throws(ToolError) {
            return .complete(try await steps())
        } catch {
            audit.failed(error)
            return .complete(error.resultBody)
        }
    }

    /// The tool error of a failed step as the call's result, for a call that may answer by re-entry.
    private static func answer(_ audit: CallAudit, _ steps: () async throws(ToolError) -> CallOutcome) async -> CallOutcome {
        do throws(ToolError) {
            return try await steps()
        } catch {
            audit.failed(error)
            return .complete(error.resultBody)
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
        invocation.audit.resolved(accounts.resolved?.account)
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
        for name in rooms.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            if let room = rooms[name]?.room {
                invocation.audit.conversation(room)
            }
        }
        let digest = try CommandIdentity.digest(of: Tool.Input.shape.encode(input))
        let submitter = accounts.resolved.map { grant in
            QuerySubmitter(
                gateway: invocation.services.gateway,
                call: QuerySubmissionCall(client: invocation.client.key, grant: grant, tool: Tool.name, digest: digest))
        }
        let raisedCommands: RaisedCommands? =
            if let submitter, let raise = raises.first { RaisedCommands(submitter: submitter, actionClass: raise.actionClass, audit: invocation.audit) } else { nil }
        let context = QueryContext(
            client: invocation.client, device: invocation.services.device, resolved: accounts.resolved.map { AccountReads(grant: $0, source: invocation.services.gateway.reads) },
            accounts: accounts.grants.map { AccountReads(grant: $0, source: invocation.services.gateway.reads) }, gatedRooms: rooms, budget: .full,
            progress: CallProgress(reporter: invocation.progress), local: LocalCommands(submitter: submitter, assertion: invocation.assertion),
            charges: QueryCharges(submitter: submitter), raised: raisedCommands,
            events: EventReads(
                hub: invocation.services.events, client: invocation.client.key, connection: invocation.connection, accounts: accounts.grants,
                reapproval: invocation.reapproval),
            keys: invocation.services.gateway.keys, offers: invocation.services.offers,
            clock: QueryClock(clock: invocation.services.gateway.time.continuous, assertion: invocation.assertion),
            media: MediaHandleClock(epoch: invocation.services.confirmations.epoch, time: invocation.services.gateway.time))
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
        switch Tool.effect {
        case .waits: break
        case .readsLocalState, .reads, .command: invocation.assertion.begin(invocation.services.activity)
        }
        defer {
            invocation.assertion.end()
        }
        return try await work()
    }

    /// Step 13 under the tool's deadline, which answers `waiting_for_owner` for a store read or a plan, and for a read
    /// that asks the account's server `waiting_for_owner` while it waits for an owner (no episode's sender yet, or a
    /// rejected token the owner has not refreshed, 6.2) and `server_unreachable` naming the server otherwise, never a
    /// hang: the answer a directory read gives at its own deadline, so the two deadlines agree when they pass together.
    /// A command's follow-up is bounded by its own `wait_seconds` and answers the operation's current state.
    private static func withinDeadline<Tool: AccessTool, Result: Sendable>(
        _ tool: Tool.Type, _ invocation: ToolInvocation, account: AccessGrant?,
        _ body: @escaping @Sendable () async throws(ToolError) -> Result
    ) async throws(ToolError) -> Result {
        let time = invocation.services.gateway.time
        switch (Tool.latency, account) {
        case (.homeserverRead, .some(let grant)):
            let reads = invocation.services.gateway.reads
            return try await CallDeadline.run(
                Tool.deadline.duration, time: time,
                answering: { await reads.awaitsOwner(under: grant) ? .waitingForOwner : .serverUnreachable(grant.user.server) }, body)
        case (.homeserverRead, .none), (.storeRead, _), (.storeReadDecrypting, _), (.commandToInbox, _), (.wait, _):
            return try await CallDeadline.run(Tool.deadline.duration, time: time, onDeadline: .waitingForOwner, body)
        }
    }

    /// Step 15: the structured content and its text mirror within the result budget.
    static func encode(_ structured: JSONValue) throws(ToolError) -> ToolResultBody {
        let text = String(decoding: structured.encoded(), as: UTF8.self)
        guard text.count <= ResultBudget.maximumCharacters else {
            throw .resultTooLarge
        }
        let links = MediaLinks.of(structured).map { ContentBlock.resourceLink(uri: $0, name: MediaLinks.name, mimeType: nil) }
        return ToolResultBody(content: [.text(text)] + links, structured: structured, status: .success, meta: [:])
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

/// Where a command call's asserted part left it: answered by its plan, a command started that the follow-up waits
/// on after the assertion ends, a step stored, or a confirmation the body asked.
private enum CommandStep<Output: Sendable>: Sendable {
    /// The plan answered `already_done`; nothing was submitted.
    case answered(Output)
    /// A command was submitted, or a retry joined its operation.
    case started(StartedCommand)
    /// A Fabric-side step was stored or joined; nothing was submitted.
    case stepped(StoredStep)
    /// The body asked a confirmation not yet given.
    case confirming(ConfirmationPrompt)
}

/// The prompt keys a call confirmed in earlier rounds (4.7).
private struct ConfirmedPrompts: Sendable {
    /// The keys.
    let keys: Set<String>
}
