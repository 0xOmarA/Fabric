package import FabricMCP
package import FabricWork

/// Turns a command kind's status into an `OperationReport` (agent access 6.3, 10.3): one function for a call's own
/// follow-up, `get_operation` and `cancel_operation`, so a report never depends on which of them asked or on memory
/// of the call that started the operation.
///
/// | Status | Report |
/// |--------|--------|
/// | `queued` | `queued` |
/// | `running` | `running`, with `progress` when the kind measures it |
/// | `waiting(reason)` | `waiting` with the reason; `for_you_in_fabric` (a Fabric-side step) also `needs_you_in_fabric: true` |
/// | `needsUser(reason)` | `waiting` with the reason and `needs_you_in_fabric: true`: a complete answer with its handle |
/// | `succeeded(success)` | `succeeded` with the tool's `outcome(of:)` over the success |
/// | `failed(.terminal(.cancelled))`, `cancelled` | `cancelled` |
/// | `failed(failure)` | `failed` with the mapped failure (`OperationFailure(_:)`) |
///
/// An operation a Fabric-side step holds or ended also carries `approval` (`ApprovalReport`): waiting for the user's
/// approval until a stated time, or refused by the user, timed out with nothing done, or withdrawn.
package enum OperationReports {
    /// The report of `handle`, started by `tool`, in `status`; `outcome` rebuilds a succeeded operation's outcome.
    package static func report<Outcome: SchemaValue>(
        _ handle: OperationHandle, tool: ToolName, status: KindStatus, approval: StepApproval? = nil,
        outcome: (RegisteredSuccess) async throws(ToolError) -> Outcome
    ) async throws(ToolError) -> OperationReport<Outcome> {
        let report = try await report(handle, tool: tool, status: status, outcome: outcome)
        guard let approval else {
            return report
        }
        return report.with(approval: ApprovalReport(approval))
    }

    /// The report of `status` alone.
    private static func report<Outcome: SchemaValue>(
        _ handle: OperationHandle, tool: ToolName, status: KindStatus,
        outcome: (RegisteredSuccess) async throws(ToolError) -> Outcome
    ) async throws(ToolError) -> OperationReport<Outcome> {
        switch status {
        case .queued:
            return plain(handle, tool: tool, state: .queued)
        case .running(.unmeasured):
            return plain(handle, tool: tool, state: .running)
        case .running(.measured(let done, let total)):
            return OperationReport(
                operation: handle, tool: tool, state: .running, alreadyDone: nil, outcome: nil, failure: nil, waiting: nil, needsYouInFabric: nil,
                progress: OperationProgress(done: done, total: total))
        case .waiting(let reason):
            return OperationReport(
                operation: handle, tool: tool, state: .waiting, alreadyDone: nil, outcome: nil, failure: nil,
                waiting: OperationCode(reason.rawValue), needsYouInFabric: reason == .forYouInFabric ? true : nil, progress: nil)
        case .needsUser(let reason):
            return OperationReport(
                operation: handle, tool: tool, state: .waiting, alreadyDone: nil, outcome: nil, failure: nil,
                waiting: OperationCode(reason.wait.rawValue), needsYouInFabric: true, progress: nil)
        case .succeeded(let success):
            return OperationReport(
                operation: handle, tool: tool, state: .succeeded, alreadyDone: nil, outcome: try await outcome(success), failure: nil,
                waiting: nil, needsYouInFabric: nil, progress: nil)
        case .cancelled, .failed(.terminal(.cancelled)):
            return plain(handle, tool: tool, state: .cancelled)
        case .failed(let failure):
            return OperationReport(
                operation: handle, tool: tool, state: .failed, alreadyDone: nil, outcome: nil, failure: OperationFailure(failure), waiting: nil,
                needsYouInFabric: nil, progress: nil)
        }
    }

    /// The report of a plan whose requested state already held: `succeeded`, `already_done`, no handle (6.3).
    package static func alreadyDone<Outcome: SchemaValue>(tool: ToolName, outcome: Outcome) -> OperationReport<Outcome> {
        OperationReport(
            operation: nil, tool: tool, state: .succeeded, alreadyDone: true, outcome: outcome, failure: nil, waiting: nil, needsYouInFabric: nil,
            progress: nil)
    }

    /// A report with only a handle, a tool and a state.
    private static func plain<Outcome: SchemaValue>(_ handle: OperationHandle, tool: ToolName, state: OperationState) -> OperationReport<Outcome> {
        OperationReport(
            operation: handle, tool: tool, state: state, alreadyDone: nil, outcome: nil, failure: nil, waiting: nil, needsYouInFabric: nil,
            progress: nil)
    }
}
