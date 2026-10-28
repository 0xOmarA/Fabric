import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness

/// Waiting for a flow's phase.
extension VerificationDevice {
    /// Syncs and settles until the flow `id` is in a phase `matches` accepts.
    func waitForPhase(_ id: FlowID, _ what: String, rounds: Int = 20, _ matches: @escaping @Sendable (VerificationPhase) -> Bool) async throws {
        let reader = VerificationFlowReader(device: own)
        try await syncUntil(what, rounds: rounds) { txn throws(StoreFailure) in
            guard let flow = try reader.flow(id, in: txn) else {
                return false
            }
            return matches(flow.phase)
        }
    }
}
