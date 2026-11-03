internal import FabricCore
internal import FabricJSON
internal import FabricMCP

/// Dispatch steps 6 to 15 of agent access 5.9 for a query tool, run with the typed input: decode, raising rules,
/// account resolution, account and room gates, the body, and the encoded result within its budget. Framework code, so
/// every tool gets every step and a body cannot skip one.
enum QueryPipeline {
    /// An empty arguments object, for a request that carried none.
    private static let emptyArguments: JSONDocument? = try? JSONDocument.parse(Array("{}".utf8))

    /// Runs `Tool` for `invocation` and answers its result or its tool error.
    static func run<Tool: QueryTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async -> ToolResultBody {
        do throws(ToolError) {
            return try await steps(tool, invocation)
        } catch {
            return error.resultBody
        }
    }

    /// The steps, throwing the first failure.
    private static func steps<Tool: QueryTool>(_ tool: Tool.Type, _ invocation: ToolInvocation) async throws(ToolError) -> ToolResultBody {
        // Step 6: decode.
        guard let arguments = invocation.arguments ?? emptyArguments?.root else {
            throw .internalFault(FaultReference.logged("the empty arguments object did not parse"))
        }
        let input: Tool.Input
        do throws(SchemaFault) {
            input = try Tool.Input.shape.decode(arguments)
        } catch {
            throw .invalidArgument(error)
        }
        // Step 7: a raising argument needs a grant holding the raised scope and class; checked again for the resolved
        // account below.
        let raises = Tool.scope.raises.filter { $0.applies(to: input) }
        for raise in raises where !invocation.client.grants.contains(where: { raised($0, raise) }) {
            throw .scopeInsufficient(raise.scope)
        }
        // Step 8: the account.
        let resolved = try resolveAccount(Tool.self, arguments: arguments, offering: invocation.offering)
        for raise in raises {
            guard let grant = resolved ?? invocation.offering.first, raised(grant, raise) else {
                throw .scopeInsufficient(raise.scope)
            }
        }
        // Steps 9 and 10: the gates that apply to this input, for the resolved account (or each offering one).
        var rooms: [FieldName: GatedRoom] = [:]
        let gateGrants = resolved.map { [$0] } ?? invocation.offering
        for gate in Tool.gate.applying(to: input) {
            for grant in gateGrants {
                try await check(gate, input: input, grant: grant, facts: invocation.facts, rooms: &rooms)
            }
        }
        // Step 13: the body.
        let context = QueryContext(
            client: invocation.client, resolved: resolved.map(AccountReads.init(grant:)),
            accounts: invocation.offering.map(AccountReads.init(grant:)), gatedRooms: rooms, budget: .full,
            progress: CallProgress(reporter: invocation.progress))
        let output = try await Tool.run(input, context)
        // Step 15: encode within the budget.
        let structured = Tool.Output.shape.encode(output)
        let text = String(decoding: structured.encoded(), as: UTF8.self)
        guard text.count <= ResultBudget.maximumCharacters else {
            throw .resultTooLarge
        }
        return ToolResultBody(content: [.text(text)], structured: structured, status: .success, meta: [:])
    }

    /// Whether `grant` holds a raising rule's scope and admits its class without a step.
    private static func raised<Input: ToolInput>(_ grant: AccessGrant, _ raise: ScopeRaise<Input>) -> Bool {
        grant.scope >= raise.scope && grant.admitsWithoutStep(raise.actionClass)
    }

    /// Step 8: the grant the call acts under. With an `account` argument, the offering grant of that user or
    /// `account_not_found`; without one, the only offering grant, `account_required` with the choices when there are
    /// several, `account_not_found` when there is none. A tool with no account field resolves its only grant, or none.
    private static func resolveAccount<Tool: QueryTool>(
        _ tool: Tool.Type, arguments: JSONView, offering: [AccessGrant]
    ) throws(ToolError) -> AccessGrant? {
        let hasAccountField = Tool.Input.shape.fields.contains { $0.name.rawValue == "account" }
        guard hasAccountField else {
            return offering.count == 1 ? offering.first : nil
        }
        if let named = arguments["account"], !named.isNull {
            guard let reference = try? AccountRef(schemaJSON: named), let grant = offering.first(where: { $0.user == reference.user }) else {
                throw .accountNotFound
            }
            return grant
        }
        switch offering.count {
        case 0: throw .accountNotFound
        case 1: return offering.first
        default: throw .accountRequired(offering.map { AccountRef($0.user) })
        }
    }

    /// Checks one applied gate under `grant`, resolving a room gate's conversation once per argument.
    private static func check<Input: ToolInput>(
        _ gate: AppliedGate<Input>, input: Input, grant: AccessGrant, facts: any AccountFactsSource, rooms: inout [FieldName: GatedRoom]
    ) async throws(ToolError) {
        switch gate {
        case .account(let accountGate):
            let capabilities = try await facts.capabilities(of: grant)
            if case .fails(let failure) = accountGate.verdict(capabilities) {
                throw failure.toolError
            }
        case .room(let roomGate, let argument):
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
