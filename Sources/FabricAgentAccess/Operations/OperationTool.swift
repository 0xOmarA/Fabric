package import FabricJSON
internal import FabricCore
package import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricWork

/// A framework tool over the caller's own operations (agent access 15.15, 15.16): `get_operation` and
/// `cancel_operation`. Its body reaches operations only through `OperationDesk`, which answers for the client the
/// command's origin names and rebuilds an outcome with the tool that started the operation, so these tools need no edit
/// when a command tool is added. The cancel route it uses runs no class check and needs no step (4.2 rule 5).
package protocol OperationTool: AccessTool where Output == OperationReport<CatalogOutcome> {
    /// The body.
    static func run(_ input: Input, _ context: OperationContext) async throws(ToolError) -> Output
}

/// A command tool's outcome as `get_operation` carries it: the outcome the tool that started the operation rebuilt,
/// already encoded by that tool's own shape. Its listed schema is the union of the catalog's command tools' outcomes,
/// which the catalog writes when it builds (15.15).
package struct CatalogOutcome: SchemaValue, Hashable {
    /// The encoded outcome.
    package let value: JSONValue

    /// An outcome encoded by its tool's shape.
    package init(_ value: JSONValue) {
        self.value = value
    }

    /// Any object; the catalog lists the union of its command tools' outcome schemas in its place.
    package static var schema: JSONSchema {
        JSONSchema(["type": "object", "description": "What the operation made, shaped by the tool named in tool."])
    }

    /// Any object (the kit reads outputs back).
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .object, let value = try? schemaJSON.value() else {
            throw .invalid(JSONPointer.root, .type(.object))
        }
        self.value = value
    }

    /// The encoded outcome.
    package func schemaJSON() -> JSONValue {
        value
    }
}

/// Handed to an operation tool's body.
package struct OperationContext: Sendable {
    /// The caller's operations.
    package let desk: OperationDesk
}

/// The caller's operations (agent access 4.8, 6.3, 15.15, 15.16): found through the `access_operation` index, or, when
/// the index has no row (a recreated `agent.sqlite`), on each granted account in turn; answered only when the
/// command's origin names the caller; an outcome rebuilt by the tool the origin names.
package struct OperationDesk: Sendable {
    /// The calling client.
    let client: ClientKey
    /// The client's grants that hold the tool's scope, in account order.
    let grants: [AccessGrant]
    /// The gateway.
    let gateway: CommandGateway
    /// The command tools that rebuild reports, by name.
    let reporters: [ToolName: OperationReporter]
    /// The tool asking, which a cancellation's origin names.
    let tool: ToolName

    /// The report of `handle` now; another client's, or one nothing names, is `operation_not_found`.
    package func report(of handle: OperationHandle) async throws(ToolError) -> OperationReport<CatalogOutcome> {
        let found = try await find(handle)
        return try await report(found.record, grant: found.grant)
    }

    /// Cancels `handle` through the cancel route and answers its report: `cancelled` for a withdrawn command, its
    /// final report unchanged for a finished one, `not_cancellable` for a kind with no cancel rule past the inbox, and
    /// `tooLate` when the owner's import of the cancel declined it (the operation may already have taken effect).
    package func cancel(_ handle: OperationHandle) async throws(ToolError) -> CancelAnswer {
        let found = try await find(handle)
        switch try await gateway.cancel(handle.command, account: found.grant.account, client: client, tool: tool) {
        case .record(let record):
            return .report(try await report(record, grant: found.grant))
        case .declined:
            return .tooLate
        }
    }

    /// The operation and the grant of its account: the index's account first, then every grant in order.
    ///
    /// The index is a hint that a recreated `agent.sqlite` may have lost (4.3), so an index that cannot be read only
    /// means every account is searched. An account that does not hold the operation (`operation_not_found`, or
    /// `account_not_found` for an account removed since, whose operations went with it) moves the search on. Any other
    /// failure, an account whose store or keys cannot be read, is remembered and answered when no other account holds
    /// the operation: a store failure is `account_unavailable`, never "not found" (10.3, backbone 5.5), so a model is
    /// never told to submit again an operation that may exist.
    private func find(_ handle: OperationHandle) async throws(ToolError) -> FoundOperation {
        let indexed = try? await gateway.index.entry(of: handle.command)
        let candidates = grants.filter { $0.account == indexed?.account } + grants.filter { $0.account != indexed?.account }
        var unreadable: ToolError?
        for grant in candidates {
            do throws(ToolError) {
                let record = try await gateway.operation(handle.command, account: grant.account, client: client)
                return FoundOperation(record: record, grant: grant)
            } catch ToolError.operationNotFound, ToolError.accountNotFound {
                continue
            } catch {
                unreadable = unreadable ?? error
            }
        }
        throw unreadable ?? .operationNotFound
    }

    /// The report of `record`, rebuilt by the tool its origin names.
    private func report(_ record: OperationRecord, grant: AccessGrant) async throws(ToolError) -> OperationReport<CatalogOutcome> {
        guard case .agentAccess(let origin) = record.origin, let reporter = reporters[ToolName(wire: origin.tool.rawValue)] else {
            throw .operationNotFound
        }
        return try await reporter.report(record, grant, gateway)
    }
}

/// An operation found on one of the caller's accounts.
private struct FoundOperation {
    /// The operation.
    let record: OperationRecord
    /// The grant of its account.
    let grant: AccessGrant
}

/// One command tool's report builder, erased when the catalog is built.
struct OperationReporter: Sendable {
    /// Builds the report of an operation the tool started, its outcome encoded by the tool's shape.
    let report: @Sendable (OperationRecord, AccessGrant, CommandGateway) async throws(ToolError) -> OperationReport<CatalogOutcome>
}

/// What `cancel_operation`'s cancel route answered.
package enum CancelAnswer: Sendable {
    /// The operation's report after the cancel: `cancelled`, or its final report when it had finished.
    case report(OperationReport<CatalogOutcome>)
    /// The cancel was declined: the operation may already have taken effect, and it goes on.
    case tooLate
}
