package import FabricJSON
package import FabricMCP
package import FabricRuntime
package import FabricWork

/// A tool as pure data (agent access 5.8): everything the listing, the generic tests and the catalog summary read,
/// built once from the tool's declarations. Reading it constructs nothing, so the system tests may import it alone
/// (lint L34, AA-L4).
package struct AccessToolDescriptor: Sendable, Hashable {
    /// The wire name.
    package let name: ToolName
    /// The title.
    package let title: String
    /// The description: the tool's own text, then what other people see and whether it asks (`OthersSee`).
    package let description: String
    /// The tool's own text alone, which the 1,200-character bound applies to.
    package let authoredDescription: String
    /// What other people can see of what its commands do (`AccessTool.othersSee`).
    package let othersSee: Set<VisibleEffect>
    /// The kinds of action it asks the user about first (`AccessTool.asksAbout`).
    package let asksAbout: Set<AskKind>
    /// Which protocol the tool conforms to.
    package let kind: ToolKind
    /// The base scope.
    package let baseScope: AccessScope
    /// The arguments that raise the scope, with the scope and class each raises to.
    package let raises: [RaiseDescriptor]
    /// The tool's own class.
    package let actionClass: ActionClass
    /// The other classes its plans may prepare.
    package let alsoActsIn: Set<ActionClass>
    /// What it changes.
    package let effect: ToolEffect
    /// Its rate class.
    package let rate: AccessRateClass
    /// Its latency class.
    package let latency: LatencyClass
    /// Its deadline.
    package let deadline: ToolDeadline
    /// The account gates anywhere in its gate.
    package let accountGates: [AccountGate]
    /// Whether listing reads an account fact for it (5.6): false for a tool with no account gate or only gates under
    /// `.when`, which is offered on every holding grant without a read.
    package let listingReadsAccountFacts: Bool
    /// The room gates with the argument each names.
    package let roomGates: [RoomGateDescriptor]
    /// The input schema.
    package let inputSchema: JSONValue
    /// The output schema.
    package let outputSchema: JSONValue
    /// The fields of the input, for argument synthesis and the account field's narrowing.
    package let inputFields: [FieldDescriptor]
    /// The arguments the framework adds by the tool's kind (`cursor`, `limit`, `client_request_id`, `wait_seconds`),
    /// listed in `inputSchema` and stripped before the input is decoded.
    package let frameworkFields: [FieldDescriptor]
    /// Codes beyond the common set: its domain failures and the type declaring them.
    package let domainFailures: DomainFailureDeclaration
    /// The MCP hints.
    package let hints: ToolHints

    /// Every class the tool may act in: its own, `alsoActsIn` and each raising rule's (the catalog summary's classes
    /// and the admission check count them all; listing counts only the first two, 5.5).
    package var allClasses: Set<ActionClass> {
        Set([actionClass]).union(alsoActsIn).union(raises.map(\.actionClass))
    }

    /// The classes listing requires the grant to have consented to.
    package var listedClasses: Set<ActionClass> {
        Set([actionClass]).union(alsoActsIn)
    }

    /// The same descriptor with `schema` as its output schema.
    func withOutputSchema(_ schema: JSONValue) -> AccessToolDescriptor {
        AccessToolDescriptor(
            name: name, title: title, description: description, authoredDescription: authoredDescription, othersSee: othersSee, asksAbout: asksAbout,
            kind: kind, baseScope: baseScope,
            raises: raises, actionClass: actionClass, alsoActsIn: alsoActsIn, effect: effect, rate: rate, latency: latency, deadline: deadline, accountGates: accountGates,
            listingReadsAccountFacts: listingReadsAccountFacts, roomGates: roomGates, inputSchema: inputSchema, outputSchema: schema,
            inputFields: inputFields, frameworkFields: frameworkFields, domainFailures: domainFailures, hints: hints)
    }

    /// Whether the input has the shared `account` field.
    package var hasAccountField: Bool {
        inputFields.contains { $0.name.rawValue == "account" }
    }

    /// The listed `Tool` object, with `account` narrowed to `accounts` when the input has that field and a list is
    /// given (5.6): optional when there is one account, required otherwise.
    package func listed(narrowingAccountTo accounts: [String]?) -> ToolDescriptor {
        ToolDescriptor(
            name: name.rawValue, title: title, description: description,
            inputSchema: accounts.map { narrowedInput(to: $0) } ?? inputSchema, outputSchema: outputSchema,
            annotations: hints.annotations(title: title))
    }

    /// The input schema with the `account` property's `enum` set to `accounts`, required when there are several.
    private func narrowedInput(to accounts: [String]) -> JSONValue {
        guard hasAccountField, case .object(var root) = inputSchema, case .object(var properties)? = root["properties"],
            case .object(var account)? = properties["account"]
        else {
            return inputSchema
        }
        account["enum"] = .array(accounts.map { .string($0) })
        properties["account"] = .object(account)
        root["properties"] = .object(properties)
        if accounts.count > 1 {
            var required: [JSONValue] = []
            if case .array(let existing)? = root["required"] {
                required = existing
            }
            if !required.contains(.string("account")) {
                required.insert(.string("account"), at: 0)
            }
            root["required"] = .array(required)
        }
        return .object(root)
    }
}

/// Which protocol a tool conforms to, with what the catalog checks of each.
package enum ToolKind: Sendable, Hashable {
    /// A `QueryTool`.
    case query
    /// A `PagedTool` with its page size.
    case paged(PageSize)
    /// A `CommandTool` with its outcome's schema, which `get_operation`'s union lists.
    case command(outcome: JSONValue)
    /// A framework `OperationTool` (`get_operation`, `cancel_operation`).
    case operation
}

/// One raising rule as data.
package struct RaiseDescriptor: Sendable, Hashable {
    /// The Boolean argument.
    package let argument: FieldName
    /// The scope it then needs.
    package let scope: AccessScope
    /// The class it then acts in.
    package let actionClass: ActionClass
    /// What it may then change.
    package let effect: CommandEffect
}

/// One room gate as data.
package struct RoomGateDescriptor: Sendable, Hashable {
    /// The gate.
    package let gate: RoomGate
    /// The `ConversationRef` argument it names.
    package let argument: FieldName
}
