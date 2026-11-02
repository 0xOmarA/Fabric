import FabricCore
import FabricE2EE
import FabricStore

/// Reading a flow's phase after one sync.
extension VerificationDevice {
    /// Syncs once and settles, then returns the phase of flow `id`, which must be one `matches` accepts: what the step
    /// waits for is on the server before the sync (the counterpart's command returned once the server took it), so
    /// one sync either brings it or the step failed, and no loop or long poll stands in for that.
    @discardableResult
    func syncExpecting(_ id: FlowID, _ what: String, _ matches: @Sendable (VerificationPhase) -> Bool) async throws -> VerificationPhase {
        try await sync()
        guard let phase = try await phase(id), matches(phase) else {
            throw StepExpectation.notReached(what, try await phase(id))
        }
        return phase
    }
}

/// A step of a flow that did not land.
enum StepExpectation: Error {
    /// After its sync the flow was not where the step expected; the phase it was in.
    case notReached(String, VerificationPhase?)
}
