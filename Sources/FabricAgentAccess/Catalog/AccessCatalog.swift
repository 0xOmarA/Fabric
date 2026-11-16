internal import FabricJSON
package import FabricMCP
package import FabricRuntime
package import FabricWork

/// The tools a server offers, in listing order (agent access 5.8). Building it checks every entry, so a broken
/// definition throws and never ships; `AccessCatalog.production()` is built by a unit test. An operation tool's
/// `outcome` is listed as the union of the command tools' outcomes, generated here, so a new command tool extends
/// `get_operation`'s schema with no edit (15.15).
package struct AccessCatalog: Sendable {
    /// The tools in listing order.
    package let tools: [AnyAccessTool]
    /// The event kinds in the order the hub tries them: every kind before the kinds it refines (8.3).
    package let eventKinds: [AnyEventKind]
    /// The resources in registration order, their templates parsed.
    package let resources: [CatalogResource]
    /// The tools by wire name: the one place a string selects code.
    private let byName: [ToolName: AnyAccessTool]
    /// The command tools' report builders by name, for `get_operation` and `cancel_operation`.
    let reporters: [ToolName: OperationReporter]

    /// Builds and checks a catalog of `entries`, listed in the given order.
    package init(entries: [AccessCatalogEntry]) throws(CatalogFailure) {
        var byName: [ToolName: AnyAccessTool] = [:]
        var tools: [AnyAccessTool] = []
        var kinds: [AnyEventKind] = []
        var resources: [AnyAccessResource] = []
        var domainCodes: [String: ObjectIdentifier] = [:]
        for entry in entries {
            switch entry {
            case .eventKind(let kind):
                kinds.append(kind)
            case .resource(let resource):
                resources.append(resource)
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
        let outcomes = tools.compactMap { tool -> JSONValue? in
            guard case .command(let outcome) = tool.descriptor.kind else {
                return nil
            }
            return outcome
        }
        let listed = tools.map { tool in
            guard case .operation = tool.descriptor.kind, !outcomes.isEmpty else {
                return tool
            }
            return tool.withOutputSchema(Self.outcomeUnion(tool.descriptor.outputSchema, outcomes: outcomes))
        }
        self.tools = listed
        self.byName = Dictionary(uniqueKeysWithValues: listed.map { ($0.descriptor.name, $0) })
        reporters = Dictionary(uniqueKeysWithValues: listed.compactMap { tool in tool.reporter.map { (tool.descriptor.name, $0) } })
        eventKinds = try EventKindOrder.checked(kinds)
        var checked: [CatalogResource] = []
        for resource in resources {
            checked.append(try CatalogResource(resource))
        }
        try Self.check(checked, tools: self.byName, kinds: Set(kinds.map(\.name)))
        self.resources = checked
    }

    /// The resources' checks (9, 5.8): one resource per template, each mirroring a tool of this catalog that reads,
    /// and changed only by kinds the catalog registers.
    private static func check(_ resources: [CatalogResource], tools: [ToolName: AnyAccessTool], kinds: Set<EventKindName>) throws(CatalogFailure) {
        var templates: Set<String> = []
        for entry in resources {
            guard templates.insert(entry.template.text).inserted else {
                throw .duplicateResource(entry.template.text)
            }
            guard let tool = tools[entry.resource.read.tool] else {
                throw .resourceReadsNoTool(entry.template.text)
            }
            switch tool.descriptor.kind {
            case .query, .paged: break
            case .command, .operation: throw .resourceReadsNoTool(entry.template.text)
            }
            for kind in entry.resource.changedBy where !kinds.contains(kind) {
                throw .unknownEventKind(kind)
            }
        }
    }

    /// The kinds a filter naming `requested` reads (8.3): each named kind, every kind that refines one of them, and
    /// `messages_missing` whenever one of them is built from room events. A name the catalog does not register is
    /// `invalid_argument` at the tool's schema, so it never reaches here.
    package func expandedKinds(_ requested: Set<EventKindName>) -> Set<EventKindName> {
        var expanded = requested
        var grew = true
        while grew {
            grew = false
            for kind in eventKinds where !expanded.contains(kind.name) {
                if let refined = kind.refines, expanded.contains(refined) {
                    expanded.insert(kind.name)
                    grew = true
                }
            }
        }
        if eventKinds.contains(where: { expanded.contains($0.name) && $0.arrivals.readsRoomEvents }) {
            expanded.insert(MessagesMissingEvent.name)
        }
        return expanded
    }

    /// An operation tool's output schema with `outcome` listed as any of the command tools' outcomes.
    private static func outcomeUnion(_ schema: JSONValue, outcomes: [JSONValue]) -> JSONValue {
        guard case .object(var root) = schema, case .object(var properties)? = root["properties"] else {
            return schema
        }
        properties["outcome"] = [
            "anyOf": .array(outcomes), "description": "What the operation made, shaped by the tool named in tool.",
        ]
        root["properties"] = .object(properties)
        return .object(root)
    }

    /// The same, written as a list of metatypes.
    package init(@AccessCatalogBuilder _ entries: () -> [AccessCatalogEntry]) throws(CatalogFailure) {
        try self.init(entries: entries())
    }

    /// This catalog followed by `other`'s entries (production plus fixtures, in the test host).
    package func adding(_ other: AccessCatalog) throws(CatalogFailure) -> AccessCatalog {
        let entries: [AccessCatalogEntry] =
            (tools + other.tools).map { .tool($0) } + (eventKinds + other.eventKinds).map { .eventKind($0) }
            + (resources + other.resources).map { .resource($0.resource) }
        return try AccessCatalog(entries: entries)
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
        guard !tool.authoredDescription.isEmpty, tool.authoredDescription.count <= ToolDescription.maximumCharacters else {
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
        try checkKind(tool)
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

extension AccessCatalog {
    /// The checks of 5.8 that depend on the tool's kind: a query or paged tool reads at `.read`; a paged tool has a
    /// usable page size and an account field (its cursor is sealed under one account); a command tool declares a command
    /// effect at `.readAndSend`, has an account field and no raising rule; an operation tool reads or withdraws only.
    private static func checkKind(_ tool: AccessToolDescriptor) throws(CatalogFailure) {
        switch tool.kind {
        case .query, .paged:
            if case .command = tool.effect {
                throw .commandEffectOnQuery(tool.name)
            }
            guard tool.baseScope == .read else {
                throw .queryAboveRead(tool.name)
            }
            if case .paged(let size) = tool.kind {
                guard size.isValid else {
                    throw .pageSize(tool.name)
                }
                guard tool.hasAccountField else {
                    throw .accountFieldMissing(tool.name)
                }
            }
        case .command:
            guard case .command = tool.effect else {
                throw .commandWithoutCommandEffect(tool.name)
            }
            guard tool.baseScope == .readAndSend else {
                throw .commandBelowReadAndSend(tool.name)
            }
            guard tool.hasAccountField else {
                throw .accountFieldMissing(tool.name)
            }
            guard tool.raises.isEmpty else {
                throw .raiseOnCommand(tool.name)
            }
        case .operation:
            switch tool.effect {
            case .readsLocalState, .command(.removes): break
            case .reads, .waits, .command(.adds), .command(.reachesState), .command(.replaces): throw .operationToolEffect(tool.name)
            }
            guard tool.actionClass == .read, tool.alsoActsIn.isEmpty, tool.raises.isEmpty else {
                throw .operationToolEffect(tool.name)
            }
        }
    }
}

/// One entry of a catalog: a tool, an event kind or a resource (agent access 5.8, 8.3, 9).
package enum AccessCatalogEntry: Sendable {
    /// A tool, erased once at build.
    case tool(AnyAccessTool)
    /// An event kind, erased once at build.
    case eventKind(AnyEventKind)
    /// A resource, erased once at build.
    case resource(AnyAccessResource)

    /// An event kind's entry.
    package static func eventKind<Kind: AccessEventKind>(_ kind: Kind.Type) -> AccessCatalogEntry {
        .eventKind(AnyEventKind(kind))
    }

    /// A resource's entry; a template that does not parse is refused when the catalog is built.
    package static func resource<Resource: AccessResource>(_ resource: Resource.Type) -> AccessCatalogEntry {
        .resource(AnyAccessResource(resource))
    }

    /// A query tool's entry.
    package static func tool<Tool: QueryTool>(_ tool: Tool.Type) -> AccessCatalogEntry {
        .tool(AnyAccessTool(query: tool))
    }

    /// A paged tool's entry.
    package static func tool<Tool: PagedTool>(_ tool: Tool.Type) -> AccessCatalogEntry {
        .tool(AnyAccessTool(paged: tool))
    }

    /// A command tool's entry.
    package static func tool<Tool: CommandTool>(_ tool: Tool.Type) -> AccessCatalogEntry {
        .tool(AnyAccessTool(command: tool))
    }

    /// A framework operation tool's entry.
    package static func tool<Tool: OperationTool>(_ tool: Tool.Type) -> AccessCatalogEntry {
        .tool(AnyAccessTool(operation: tool))
    }
}

/// Builds catalog entries from a list of metatypes.
@resultBuilder
package enum AccessCatalogBuilder {
    /// One query tool.
    package static func buildExpression<Tool: QueryTool>(_ tool: Tool.Type) -> [AccessCatalogEntry] {
        [.tool(tool)]
    }

    /// One paged tool.
    package static func buildExpression<Tool: PagedTool>(_ tool: Tool.Type) -> [AccessCatalogEntry] {
        [.tool(tool)]
    }

    /// One command tool.
    package static func buildExpression<Tool: CommandTool>(_ tool: Tool.Type) -> [AccessCatalogEntry] {
        [.tool(tool)]
    }

    /// One framework operation tool.
    package static func buildExpression<Tool: OperationTool>(_ tool: Tool.Type) -> [AccessCatalogEntry] {
        [.tool(tool)]
    }

    /// One event kind.
    package static func buildExpression<Kind: AccessEventKind>(_ kind: Kind.Type) -> [AccessCatalogEntry] {
        [.eventKind(kind)]
    }

    /// One resource.
    package static func buildExpression<Resource: AccessResource>(_ resource: Resource.Type) -> [AccessCatalogEntry] {
        [.resource(resource)]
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
    /// A room gate or a raising rule on a tool with no account field, or a paged or command tool without one.
    case accountFieldMissing(ToolName)
    /// An input field takes the name of an argument the framework adds by the tool's kind.
    case frameworkArgumentTaken(ToolName)
    /// A paged tool's page size is not between 1 and 200 with its default within it.
    case pageSize(ToolName)
    /// A command tool declares no command effect.
    case commandWithoutCommandEffect(ToolName)
    /// A command tool's base scope is not `.readAndSend`.
    case commandBelowReadAndSend(ToolName)
    /// A command tool declares a raising rule (a plan's class is checked as a plan).
    case raiseOnCommand(ToolName)
    /// A `FileInput` field in a tool whose class takes no files (7.7, 4.2).
    case fileInputWithoutFiles(ToolName)
    /// An operation tool does more than read or withdraw the caller's own operations.
    case operationToolEffect(ToolName)
    /// An event kind's name breaks the grammar.
    case invalidEventKindName(EventKindName)
    /// Two event kinds share a name.
    case duplicateEventKind(EventKindName)
    /// A kind refines, or a resource names, a kind the catalog does not register.
    case unknownEventKind(EventKindName)
    /// Refinements form a cycle through this kind.
    case refinementCycle(EventKindName)
    /// Two kinds' arrival filters overlap and neither refines the other (8.3).
    case eventKindsOverlap(EventKindName, EventKindName)
    /// A resource's template does not parse.
    case resourceTemplate(String)
    /// Two resources share a template.
    case duplicateResource(String)
    /// A resource mirrors no query or paged tool of the catalog.
    case resourceReadsNoTool(String)
}

extension ToolError {
    /// The codes of `ToolError`'s own cases, which no domain failure may reuse.
    package static let commonCodes: Set<String> = [
        "invalid_argument", "account_required", "account_not_found", "account_unavailable", "conversation_not_found",
        "not_in_conversation", "event_not_found", "person_not_found", "operation_not_found", "not_supported",
        "needs_full_account", "facts_unknown", "not_permitted_in_conversation", "scope_insufficient", "client_not_approved",
        "client_denied", "client_unidentifiable", "rate_limited", "busy", "too_many_waits", "cursor_invalid", "cursor_expired",
        "waiting_for_owner", "server_unreachable", "result_too_large", "fabric_restarted", "internal_fault", "no_pending_invite",
        "server_refused", "request_id_conflict", "not_cancellable", "confirmation_required", "confirmation_declined", "too_large",
        "file_not_allowed", "file_unreadable", "file_not_prepared", "person_blocked", "encrypted_conversations_excluded",
        "other_server_not_allowed",
    ]
}
