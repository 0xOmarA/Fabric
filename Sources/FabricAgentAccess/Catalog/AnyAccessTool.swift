package import FabricAccount
package import FabricJSON
package import FabricMCP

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
    let invoke: @Sendable (ToolInvocation) async -> ToolResultBody

    /// Erases a query tool.
    init<Tool: QueryTool>(query tool: Tool.Type) {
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
        let hints = raises.first.map(\.effect.hints) ?? Tool.effect.hints
        descriptor = AccessToolDescriptor(
            name: Tool.name, title: Tool.title.description, description: Tool.description.text, baseScope: Tool.scope.base,
            raises: raises, actionClass: Tool.actionClass, alsoActsIn: Tool.alsoActsIn, effect: Tool.effect, rate: Tool.rate,
            latency: Tool.latency, deadline: Tool.deadline, accountGates: Tool.gate.accountGates, roomGates: roomGates,
            inputSchema: Tool.Input.schema.value, outputSchema: Tool.Output.schema.value, inputFields: shape.fields,
            domainFailures: DomainFailureDeclaration(Tool.Failure.self), hints: hints)
        declarationFailure = failure
        listingGate = { capabilities in Tool.gate.holdsForListing { $0.verdict(capabilities) } }
        invoke = { invocation in await QueryPipeline.run(Tool.self, invocation) }
    }
}

/// What the server hands a tool's typed steps once steps 1 to 5 passed (agent access 5.9).
package struct ToolInvocation: Sendable {
    /// The raw `arguments` object, absent when the request carried none.
    let arguments: JSONView?
    /// The approved client.
    let client: ApprovedClient
    /// The grants step 3 passed and the subset the tool is offered on.
    let grants: CallGrants
    /// Where gate facts are read.
    let facts: any AccountFactsSource
    /// The request's progress reporter.
    let progress: ProgressReporter?
}

/// The grants a call may act under once step 3 passed (agent access 5.6, 5.9), in account order.
struct CallGrants: Sendable {
    /// The grants holding the tool's base scope and classes: never empty, since step 3 refused the call otherwise.
    let holding: [AccessGrant]
    /// The subset of `holding` whose account-level gate holds as listing reads it: the accounts the listing names.
    let offering: [AccessGrant]

    /// The grants a call that names no account chooses among: the offering grants, or every holding grant when the
    /// tool is offered on none of them, so the call reaches step 9 and is refused with the fact that keeps it off
    /// the listing rather than an account error naming no account.
    var unnamedChoices: [AccessGrant] {
        offering.isEmpty ? holding : offering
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
