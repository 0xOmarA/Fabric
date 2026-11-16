package import FabricAccount
internal import FabricCore
internal import FabricRuntime
package import FabricJSON
package import FabricMCP
package import FabricSync
internal import FabricWork

/// A tool erased once, when its catalog entry is built (agent access 5.8): the descriptor, the checks that need the
/// typed declarations, the listing gate and one closure that runs dispatch steps 6 to 15 with the typed input. There is
/// no existential cast at run time.
package struct AnyAccessTool: Sendable {
    /// The pure metadata.
    package let descriptor: AccessToolDescriptor
    /// A check of the typed declarations that failed, which the catalog throws.
    let declarationFailure: CatalogFailure?
    /// Whether the tool's account-level gate holds for an account with these capabilities, as listing reads it.
    let listingGate: @Sendable (AccountCapabilities) -> Bool
    /// Runs the typed steps of a call.
    let invoke: @Sendable (ToolInvocation) async -> CallOutcome
    /// For a command tool, the builder of its operations' reports, which `get_operation` uses.
    let reporter: OperationReporter?

    /// Erases a query tool.
    init<Tool: QueryTool>(query tool: Tool.Type) {
        let declared = Declarations(Tool.self, kind: .query, framework: NoFrameworkArguments.self)
        descriptor = declared.descriptor
        declarationFailure = declared.failure
        listingGate = declared.listingGate
        invoke = { invocation in await CallPipeline.query(Tool.self, invocation) }
        reporter = nil
    }

    /// Erases a paged tool, whose listed `limit` carries its own maximum and default.
    init<Tool: PagedTool>(paged tool: Tool.Type) {
        let declared = Declarations(Tool.self, kind: .paged(Tool.pageSize), framework: PageArguments.self)
        descriptor = declared.descriptor
        declarationFailure = declared.failure
        listingGate = declared.listingGate
        invoke = { invocation in await CallPipeline.paged(Tool.self, invocation) }
        reporter = nil
    }

    /// Erases a command tool, with the report builder `get_operation` uses for its operations.
    init<Tool: CommandTool>(command tool: Tool.Type) {
        let declared = Declarations(Tool.self, kind: .command(outcome: Tool.Outcome.schema.value), framework: CommandArguments.self)
        descriptor = declared.descriptor
        declarationFailure = declared.failure
        listingGate = declared.listingGate
        invoke = { invocation in await CallPipeline.command(Tool.self, invocation) }
        reporter = OperationReporter { record, grant, gateway async throws(ToolError) -> OperationReport<CatalogOutcome> in
            let report = try await CallPipeline.reportOf(Tool.self, record, grant: grant, gateway: gateway)
            return OperationReport(
                operation: report.operation, tool: report.tool, state: report.state, alreadyDone: report.alreadyDone,
                outcome: report.outcome.map { CatalogOutcome(Tool.Outcome.shape.encode($0)) }, failure: report.failure, waiting: report.waiting,
                needsYouInFabric: report.needsYouInFabric, progress: report.progress, approval: report.approval)
        }
    }

    /// Erases a framework operation tool.
    init<Tool: OperationTool>(operation tool: Tool.Type) {
        let declared = Declarations(Tool.self, kind: .operation, framework: NoFrameworkArguments.self)
        descriptor = declared.descriptor
        declarationFailure = declared.failure
        listingGate = declared.listingGate
        invoke = { invocation in await CallPipeline.operation(Tool.self, invocation) }
        reporter = nil
    }

    /// This tool with its descriptor's output schema replaced (the catalog's union of outcomes for an operation tool).
    func withOutputSchema(_ schema: JSONValue) -> AnyAccessTool {
        AnyAccessTool(
            descriptor: descriptor.withOutputSchema(schema), declarationFailure: declarationFailure, listingGate: listingGate, invoke: invoke,
            reporter: reporter)
    }

    /// A tool from its parts.
    private init(
        descriptor: AccessToolDescriptor, declarationFailure: CatalogFailure?, listingGate: @escaping @Sendable (AccountCapabilities) -> Bool,
        invoke: @escaping @Sendable (ToolInvocation) async -> CallOutcome, reporter: OperationReporter?
    ) {
        self.descriptor = descriptor
        self.declarationFailure = declarationFailure
        self.listingGate = listingGate
        self.invoke = invoke
        self.reporter = reporter
    }
}

/// What every kind of tool declares, read once: the descriptor, the first failed typed check and the listing gate.
private struct Declarations {
    /// The descriptor.
    let descriptor: AccessToolDescriptor
    /// The first typed check that failed.
    let failure: CatalogFailure?
    /// The listing gate.
    let listingGate: @Sendable (AccountCapabilities) -> Bool

    /// The declarations of `Tool`, a tool of `kind` whose framework adds `framework`'s arguments.
    init<Tool: AccessTool, Framework: FrameworkArguments>(_ tool: Tool.Type, kind: ToolKind, framework: Framework.Type) {
        let shape = Tool.Input.shape
        var failure: CatalogFailure?
        let raises = Tool.scope.raises.compactMap { raise -> RaiseDescriptor? in
            guard let name = shape.fieldName(reading: raise.argument) else {
                failure = .unknownArgument(Tool.name)
                return nil
            }
            return RaiseDescriptor(argument: name, scope: raise.scope, actionClass: raise.actionClass, effect: raise.effect)
        }
        let roomGates = Tool.gate.roomGates.compactMap { use -> RoomGateDescriptor? in
            guard let name = shape.fieldName(reading: use.argument) else {
                failure = .unknownArgument(Tool.name)
                return nil
            }
            return RoomGateDescriptor(gate: use.gate, argument: name)
        }
        if Tool.gate.conditions.contains(where: { shape.fieldName(reading: $0) == nil }) {
            failure = .unknownArgument(Tool.name)
        }
        if Tool.gate.choices.contains(where: { !$0.coversEveryCase || shape.fieldName(reading: $0.argument) == nil }) {
            failure = .partialChoice(Tool.name)
        }
        if shape.fields.filter({ $0.name.rawValue == "account" }).count > 1 {
            failure = .accountFields(Tool.name)
        }
        if shape.fields.contains(where: { Framework.names.contains($0.name.rawValue) }) {
            failure = .frameworkArgumentTaken(Tool.name)
        }
        if shape.fields.contains(where: FileFields.isFileInput), ScopeAdmission.row(Tool.actionClass).files == .noFiles {
            failure = .fileInputWithoutFiles(Tool.name)
        }
        let hints = raises.first.map(\.effect.hints) ?? Tool.effect.hints
        descriptor = AccessToolDescriptor(
            name: Tool.name, title: Tool.title.description, description: OthersSee.description(Tool.description.text, effects: Tool.othersSee, asks: !Tool.asksAbout.isEmpty),
            authoredDescription: Tool.description.text, othersSee: Tool.othersSee, asksAbout: Tool.asksAbout, kind: kind, baseScope: Tool.scope.base,
            raises: raises, actionClass: Tool.actionClass, alsoActsIn: Tool.alsoActsIn, effect: Tool.effect, rate: Tool.rate,
            latency: Tool.latency, deadline: Tool.deadline, accountGates: Tool.gate.accountGates,
            listingReadsAccountFacts: Tool.gate.listingReadsAccountFacts, roomGates: roomGates,
            inputSchema: Self.inputSchema(Tool.Input.schema.value, framework: Framework.self, kind: kind), outputSchema: Tool.Output.schema.value,
            inputFields: shape.fields, frameworkFields: Framework.shape.fields, domainFailures: DomainFailureDeclaration(Tool.Failure.self),
            hints: hints)
        self.failure = failure
        listingGate = { capabilities in Tool.gate.holdsForListing { $0.verdict(capabilities) } }
    }

    /// The tool's input schema with the framework's arguments added, a paged tool's `limit` bounded by its own page
    /// size.
    private static func inputSchema<Framework: FrameworkArguments>(_ schema: JSONValue, framework: Framework.Type, kind: ToolKind) -> JSONValue {
        guard case .object(var root) = schema else {
            return schema
        }
        var properties = JSONObject()
        if case .object(let existing)? = root["properties"] {
            properties = existing
        }
        for field in Framework.shape.fields {
            var member = field.schema.value
            if case .paged(let size) = kind, field.name.rawValue == "limit", case .object(var object) = member {
                object["minimum"] = 1
                object["maximum"] = .number(JSONNumber(size.maximum))
                object["default"] = .number(JSONNumber(size.standard))
                member = .object(object)
            }
            properties[JSONKey(field.name.rawValue)] = member
        }
        guard !properties.members.isEmpty else {
            return schema
        }
        root["properties"] = .object(properties)
        return .object(root)
    }
}

/// What the server hands a tool's typed steps once steps 1 to 5 passed (agent access 5.9).
package struct ToolInvocation: Sendable {
    /// The raw `arguments` object, absent when the request carried none.
    let arguments: JSONView?
    /// The approved client.
    let client: ApprovedClient
    /// The grants step 3 passed: they hold the tool's base scope and classes, never empty.
    let holding: [AccessGrant]
    /// Where gate facts are read.
    let facts: any AccountFactsSource
    /// The request's progress reporter.
    let progress: ProgressReporter?
    /// What this request declared, which chooses the interaction route.
    let peer: RequestPeer
    /// The line that carried the call, which names a command with no `client_request_id` (6.3).
    let line: CallIdentity
    /// The answers to an earlier `inputRequired`, by request key (4.7).
    let inputResponses: [String: JSONView]
    /// The `requestState` the client echoed, when it carried one (4.7).
    let requestState: String?
    /// The connection the call came on, to which a legacy URL elicitation's completion goes (4.7).
    let connection: Int
    /// The framework services.
    let services: CallServices
    /// What the steps resolve for step 16's activity row (11).
    let audit: CallAudit
    /// Step 2 run again, for a wait whose client's access changed while it waited (4.6).
    let reapproval: CallReapproval
    /// Step 12's activity assertion, which a query body's wait lets go (5.9 step 12, 12.2).
    let assertion = CallAssertion()
}

/// The framework services a call's steps use.
struct CallServices: Sendable {
    /// The command gateway, with the keys, the index and the clock.
    let gateway: CommandGateway
    /// The process's activity assertions (step 12).
    let activity: any ActivityAssertions
    /// The command tools' report builders by name, for operation tools.
    let reporters: [ToolName: OperationReporter]
    /// The demanded accounts, which each call's resolved accounts join for 120 seconds (2.4).
    let demand: AccessDemand
    /// The confirmations of this agent start: its epoch and used set (4.7).
    let confirmations: ConfirmationLedger
    /// Step 11's services (7.7).
    let files: FileServices
    /// This Mac's device preferences, for `QueryContext.device` (5.4).
    let device: DeviceReads
    /// The event hub, for `QueryContext.events` (5.4, 8.5).
    let events: EventHub
    /// The catalog's gates, for `QueryContext.offers` (15.1, 15.3).
    let offers: ToolOffers
}

/// The grants a tool is offered on (agent access 5.6).
enum CallGrants {
    /// The grants among `holding` on whose account the tool's account-level gate holds as listing reads it, in account
    /// order. Listing and step 8 both call this one function, so a call never resolves to, offers as a choice or acts
    /// under an account the listing left out. A tool whose listing reads no account fact (no account gate, or only
    /// gates under `.when`) is offered on every holding grant without a read; an account whose facts cannot be read
    /// does not offer a tool whose listing needs them (unknown is not offered).
    static func offering(
        readsFacts: Bool, among holding: [AccessGrant], facts: any AccountFactsSource, gate: (AccountCapabilities) -> Bool
    ) async -> [AccessGrant] {
        guard readsFacts else {
            return holding
        }
        var offering: [AccessGrant] = []
        for grant in holding {
            if let capabilities = try? await facts.capabilities(of: grant), gate(capabilities) {
                offering.append(grant)
            }
        }
        return offering
    }
}

/// Where the dispatcher reads the facts its gates need (agent access 5.6, 4.10): an account's capabilities and a
/// conversation resolved through the grant's one resolver with its `RoomCapabilities`. The agent's implementation reads
/// the account stores; a room the grant hides resolves exactly like an unknown one (`conversation_not_found`).
package protocol AccountFactsSource: Sendable {
    /// The account's capabilities.
    func capabilities(of grant: AccessGrant) async throws(ToolError) -> AccountCapabilities
    /// The conversation `reference` names, resolved through `grant`'s resolver, with its capabilities.
    func room(_ reference: ConversationRef, under grant: AccessGrant) async throws(ToolError) -> GatedRoom
}
