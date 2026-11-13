import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricSync
import FabricWork

/// The conformance FabricRuntime gives `GateRetirementSink`: FabricAccount's `AccountRetirement`, with the
/// marker's reasons as the registry's `RetirementReason`.
struct RegistryRetirements: GateRetirementSink {
    /// The registry.
    let registry: AccountRegistry
    /// The account.
    let account: AccountKey

    /// Retires the account; an account already retired counts as recorded.
    func record(_ reason: MarkerRetirement) async -> RetirementRecording {
        let mapped: RetirementReason =
            switch reason {
            case .serverAhead: .rolledBack(.serverAhead)
            case .storeIdentityConflict: .storeIdentityConflict
            }
        do {
            _ = try await AccountRetirement(registry: registry).retire(account, reason: mapped)
            return .recorded
        } catch {
            return .notRecorded
        }
    }
}

/// The owner's `OutboundCustody` as FabricRuntime composes it: the identity gate's wait, then the custody
/// mirror for each output's watermark (EI 1.7).
struct GateCustody: OutboundCustody {
    /// The gate.
    let gate: IdentityGateObserver
    /// The lease's mirror.
    let mirror: CustodyMirror

    /// Returns once the gate is confirmed (or the waiting task is cancelled).
    func awaitOutboundAllowed() async {
        _ = await gate.awaitConfirmed()
    }

    /// Returns once the Keychain item records `watermark`.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        switch await mirror.ensure(atLeast: watermark) {
        case .mirrored(_): .mirrored
        case .leaseEnded: .leaseEnded
        case .cancelled: .cancelled
        }
    }
}
