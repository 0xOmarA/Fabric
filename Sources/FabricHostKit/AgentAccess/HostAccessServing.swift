internal import FabricAgentAccess
internal import FabricCore
internal import FabricMCP
internal import FabricStore
internal import FabricWork
internal import Foundation
internal import Synchronization

/// The host's handle on its agent-access server (agent access 17.3): the composition attaches the service it built, and
/// the control lines read it for the probes `accessWork` and `bridgeTransfers` and for the command kinds the server's
/// operations are read with (`answerNeedsUser`). Each `accessWork` read answers the work since the previous read, so a
/// counted test reads once before a request and once after it.
///
/// ```swift
/// let serving = HostAccessServing()
/// serving.attach(service, kinds: parts.kinds)
/// let work = serving.accessWork(stores: [alice: aliceStore])   // since the last read
/// ```
final class HostAccessServing: Sendable {
    /// The attached service's parts and the readings of the last `accessWork`.
    private let state = Mutex(ServingState())

    /// Nothing attached yet.
    init() {}

    /// Attaches `service`, composed with `kinds`; the catalog and grant-set reads it made before are not counted.
    func attach(_ service: AgentAccessService, kinds: RegisteredKinds) {
        state.withLock { state in
            state.attached = AttachedService(work: service.work, transfers: service.transfers, kinds: kinds)
            state.lastAccess = service.work.reading
        }
    }

    /// The command kinds the attached server reads operations with, `nil` before one is attached.
    var kinds: RegisteredKinds? {
        state.withLock { $0.attached?.kinds }
    }

    /// The stats and reads the attached server's relays made, `nil` before one is attached.
    var transfers: [BridgeTransferRecord]? {
        state.withLock { $0.attached?.transfers.records }
    }

    /// The work since the previous read: each store's statements and rows (a store's first read counts from its first
    /// reader's open, so a counted test reads once before the request it counts), and the server's catalog and
    /// grant-set reads since the previous read or the attachment; `nil` before a service is attached.
    func accessWork(stores: [AccountKey: URL]) -> HostAccessWork? {
        let current = stores.mapValues { StoreReadWork.of($0).reading }
        return state.withLock { state -> HostAccessWork? in
            guard let attached = state.attached else {
                return nil
            }
            let access = attached.work.reading
            var perStore: [AccountKey: StoreReadReading] = [:]
            for (account, file) in stores {
                let key = file.standardizedFileURL.path(percentEncoded: false)
                let now = current[account] ?? .zero
                perStore[account] = now - (state.lastStores[key] ?? .zero)
                state.lastStores[key] = now
            }
            let since = access - state.lastAccess
            state.lastAccess = access
            return HostAccessWork(stores: perStore, access: since)
        }
    }

}

/// What `HostAccessServing` holds.
private struct ServingState {
    /// The attached service's parts.
    var attached: AttachedService?
    /// The server's reads at the last `accessWork`.
    var lastAccess = AccessWorkReading.zero
    /// Each store's reading at the last `accessWork`, by standardized path.
    var lastStores: [String: StoreReadReading] = [:]
}

/// The parts of an attached service the probes read.
private struct AttachedService {
    /// The catalog and grant-set reads.
    let work: AccessWork
    /// The relays' stats and reads.
    let transfers: BridgeTransferDirectory
    /// The command kinds.
    let kinds: RegisteredKinds
}

/// One `accessWork` answer: the work since the previous read.
struct HostAccessWork: Sendable {
    /// Each account store's statements and rows.
    let stores: [AccountKey: StoreReadReading]
    /// The catalog and grant-set reads.
    let access: AccessWorkReading
}
