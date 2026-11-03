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
        let accounts = try resolveAccount(Tool.self, arguments: arguments, grants: invocation.grants)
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
        // Step 13: the body.
        let context = QueryContext(
            client: invocation.client, resolved: accounts.resolved.map(AccountReads.init(grant:)),
            accounts: accounts.grants.map(AccountReads.init(grant:)), gatedRooms: rooms, budget: .full,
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

    /// Step 8: the grants the call acts under. With an `account` argument, the holding grant of that user (whose
    /// account gate step 9 then checks, so a granted account whose server refuses answers that fact) or
    /// `account_not_found`; without one, the only unnamed choice, or `account_required` listing the choices when there
    /// are several. The choices are the accounts the listing names (5.6), so a schema that let `account` be left out
    /// never leads to `account_required`. A tool with no account field acts under its only choice, or every choice.
    private static func resolveAccount<Tool: QueryTool>(
        _ tool: Tool.Type, arguments: JSONView, grants: CallGrants
    ) throws(ToolError) -> CallAccounts {
        let choices = grants.unnamedChoices
        let hasAccountField = Tool.Input.shape.fields.contains { $0.name.rawValue == "account" }
        guard hasAccountField else {
            guard choices.count == 1, let only = choices.first else {
                return .every(choices)
            }
            return .one(only)
        }
        if let named = arguments["account"], !named.isNull {
            guard let reference = try? AccountRef(schemaJSON: named), let grant = grants.holding.first(where: { $0.user == reference.user })
            else {
                throw .accountNotFound
            }
            return .one(grant)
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

/// The grants a call acts under once step 8 ran: one resolved grant, or every unnamed choice for a tool with no
/// account field and several accounts. Only `.one` can carry a room gate or a raising rule, so neither is ever decided
/// on one account's facts for another.
private enum CallAccounts {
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
