package import FabricJSON
package import FabricMCP
package import FabricRuntime
package import FabricWork

/// A tool as pure data (agent access 5.8): everything the listing, the generic tests and the catalog summary read,
/// built once from the tool's declarations. Reading it constructs nothing, so the system tests may import it alone
/// (lint AA-L4).
package struct AccessToolDescriptor: Sendable, Hashable {
    /// The wire name.
    package let name: ToolName
    /// The title.
    package let title: String
    /// The description.
    package let description: String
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
    /// The room gates with the argument each names.
    package let roomGates: [RoomGateDescriptor]
    /// The input schema.
    package let inputSchema: JSONValue
    /// The output schema.
    package let outputSchema: JSONValue
    /// The fields of the input, for argument synthesis and the account field's narrowing.
    package let inputFields: [FieldDescriptor]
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
