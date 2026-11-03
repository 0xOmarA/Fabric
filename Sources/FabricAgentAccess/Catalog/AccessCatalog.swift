package import FabricMCP
package import FabricRuntime
package import FabricWork

/// The tools a server offers, in listing order (agent access 5.8). Building it checks every entry, so a broken
/// definition throws and never ships; `AccessCatalog.production()` is built by a unit test.
package struct AccessCatalog: Sendable {
    /// The tools in listing order.
    package let tools: [AnyAccessTool]
    /// The tools by wire name: the one place a string selects code.
    private let byName: [ToolName: AnyAccessTool]

    /// Builds and checks a catalog of `entries`, listed in the given order.
    package init(entries: [AccessCatalogEntry]) throws(CatalogFailure) {
        var byName: [ToolName: AnyAccessTool] = [:]
        var tools: [AnyAccessTool] = []
        var domainCodes: [String: ObjectIdentifier] = [:]
        for entry in entries {
            switch entry {
            case .tool(let tool):
                if let failure = tool.declarationFailure {
                    throw failure
                }
                try Self.check(tool.descriptor)
                guard byName[tool.descriptor.name] == nil else {
                    throw .duplicateName(tool.descriptor.name)
                }
                // One code, one declaring type: a second type with the same code conflicts even when its
                // registration is identical, since the two could drift apart later (5.8).
                let declaration = tool.descriptor.domainFailures
                for failure in declaration.registrations {
                    if let earlier = domainCodes[failure.code.rawValue], earlier != declaration.type {
                        throw .domainCodeConflict(tool.descriptor.name, failure.code.rawValue)
                    }
                    domainCodes[failure.code.rawValue] = declaration.type
                }
                byName[tool.descriptor.name] = tool
                tools.append(tool)
            }
        }
        self.tools = tools
        self.byName = byName
    }

    /// The same, written as a list of metatypes.
    package init(@AccessCatalogBuilder _ entries: () -> [AccessCatalogEntry]) throws(CatalogFailure) {
        try self.init(entries: entries())
    }

    /// This catalog followed by `other`'s entries (production plus fixtures, in the test host).
    package func adding(_ other: AccessCatalog) throws(CatalogFailure) -> AccessCatalog {
        try AccessCatalog(entries: (tools + other.tools).map { .tool($0) })
    }

    /// Pure metadata for the generic tests and the catalog summary.
    package var descriptors: [AccessToolDescriptor] {
        tools.map(\.descriptor)
    }

    /// The tool a client named, or `nil` for an unknown name.
    package func tool(named name: ToolName) -> AnyAccessTool? {
        byName[name]
    }

    /// The classes the catalog offers at `scope`, for the sheet's generated sentence and the grant's consented
    /// classes (4.2): every class of every tool that `scope` admits in any way.
    package func offeredClasses(at scope: AccessScope) -> Set<ActionClass> {
        Set(descriptors.flatMap(\.allClasses).filter { ScopeAdmission.admission(of: $0, at: scope) != .refused })
    }

    /// The checks of 5.8 that a descriptor alone can answer.
    private static func check(_ tool: AccessToolDescriptor) throws(CatalogFailure) {
        guard tool.name.isValid else {
            throw .invalidName(tool.name)
        }
        guard !tool.description.isEmpty, tool.description.count <= ToolDescription.maximumCharacters else {
            throw .descriptionLength(tool.name)
        }
        guard !tool.title.isEmpty else {
            throw .missingTitle(tool.name)
        }
        for field in tool.inputFields {
            guard field.name.isValid else {
                throw .invalidFieldName(tool.name, field.name.rawValue)
            }
            guard !field.doc.isEmpty else {
                throw .undocumentedField(tool.name, field.name)
            }
        }
        guard Set(tool.inputFields.map(\.name)).count == tool.inputFields.count else {
            throw .duplicateField(tool.name)
        }
        try InputSchemaRules.check(tool.inputSchema, tool: tool.name)
        // A room gate and a raising rule are decided under the one account step 8 resolves; a tool with no account
        // field resolves none when the client has several, and one account's facts must never decide for another.
        guard tool.hasAccountField || (tool.roomGates.isEmpty && tool.raises.isEmpty) else {
            throw .accountFieldMissing(tool.name)
        }
        for actionClass in tool.listedClasses {
            guard ScopeAdmission.admission(of: actionClass, at: tool.baseScope) != .refused else {
                throw .classRefusedAtScope(tool.name, actionClass)
            }
        }
        for raise in tool.raises {
            guard raise.scope >= tool.baseScope else {
                throw .raiseBelowBase(tool.name, raise.argument)
            }
            guard ScopeAdmission.admission(of: raise.actionClass, at: raise.scope) == .admitted else {
                throw .raiseNeedsStep(tool.name, raise.argument)
            }
        }
        if case .command = tool.effect {
            throw .commandEffectOnQuery(tool.name)
        }
        guard tool.baseScope == .read else {
            throw .queryAboveRead(tool.name)
        }
        var codes: Set<String> = []
        for failure in tool.domainFailures.registrations {
            guard FieldName.isValid(failure.code.rawValue), !ToolError.commonCodes.contains(failure.code.rawValue) else {
                throw .invalidDomainCode(tool.name, failure.code.rawValue)
            }
            // Two cases of one type with one code would give a code two sentences.
            guard codes.insert(failure.code.rawValue).inserted else {
                throw .domainCodeConflict(tool.name, failure.code.rawValue)
            }
        }
    }
}

/// One entry of a catalog.
package enum AccessCatalogEntry: Sendable {
    /// A tool, erased once at build.
    case tool(AnyAccessTool)

    /// A query tool's entry.
    package static func tool<Tool: QueryTool>(_ tool: Tool.Type) -> AccessCatalogEntry {
        .tool(AnyAccessTool(query: tool))
    }
}

/// Builds catalog entries from a list of metatypes.
@resultBuilder
package enum AccessCatalogBuilder {
    /// One query tool.
    package static func buildExpression<Tool: QueryTool>(_ tool: Tool.Type) -> [AccessCatalogEntry] {
        [.tool(tool)]
    }

    /// Entries already built.
    package static func buildExpression(_ entries: [AccessCatalogEntry]) -> [AccessCatalogEntry] {
        entries
    }

    /// The entries in order.
    package static func buildBlock(_ parts: [AccessCatalogEntry]...) -> [AccessCatalogEntry] {
        parts.flatMap { $0 }
    }
}

/// Why a catalog refused an entry (agent access 5.8); each names the tool.
package enum CatalogFailure: Error, Sendable, Hashable {
    /// The name breaks the grammar.
    case invalidName(ToolName)
    /// Two entries share a name.
    case duplicateName(ToolName)
    /// The description is empty or over 1,200 characters.
    case descriptionLength(ToolName)
    /// The title is empty.
    case missingTitle(ToolName)
    /// A field name breaks the grammar.
    case invalidFieldName(ToolName, String)
    /// A field has no documentation.
    case undocumentedField(ToolName, FieldName)
    /// Two fields share a name.
    case duplicateField(ToolName)
    /// The input schema breaks a rule of 5.2.
    case inputSchema(ToolName, InputSchemaViolation)
    /// A class the tool acts in is refused at its base scope.
    case classRefusedAtScope(ToolName, ActionClass)
    /// A raising rule names a scope below the base.
    case raiseBelowBase(ToolName, FieldName)
    /// A raising rule's class is not admitted without a step at its scope.
    case raiseNeedsStep(ToolName, FieldName)
    /// A key path of a gate or raising rule names no input field.
    case unknownArgument(ToolName)
    /// A choice gate does not cover every case.
    case partialChoice(ToolName)
    /// A query tool declares a command effect.
    case commandEffectOnQuery(ToolName)
    /// A query tool's base scope is above `.read`.
    case queryAboveRead(ToolName)
    /// A domain failure's code is not snake_case or is a common code.
    case invalidDomainCode(ToolName, String)
    /// Two failure types, or two cases of one type, declare one code.
    case domainCodeConflict(ToolName, String)
    /// More than one account field.
    case accountFields(ToolName)
    /// A room gate or a raising rule on a tool with no account field.
    case accountFieldMissing(ToolName)
}

extension ToolError {
    /// The codes of `ToolError`'s own cases, which no domain failure may reuse.
    package static let commonCodes: Set<String> = [
        "invalid_argument", "account_required", "account_not_found", "account_unavailable", "conversation_not_found",
        "not_in_conversation", "event_not_found", "person_not_found", "operation_not_found", "not_supported",
        "needs_full_account", "facts_unknown", "not_permitted_in_conversation", "scope_insufficient", "client_not_approved",
        "client_denied", "client_unidentifiable", "rate_limited", "busy", "too_many_waits", "cursor_invalid", "cursor_expired",
        "waiting_for_owner", "server_unreachable", "result_too_large", "fabric_restarted", "internal_fault",
    ]
}
