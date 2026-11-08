import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricSync
import FabricWork

/// The conformance FabricRuntime gives `RollbackMarkerEditing` (EI 5.2 D8): DC's `SharedDocumentEditor` for the
/// requests and `SharedDocumentMerge` over `RollbackMarkerPatch.advanceMarker` for the rule (DC 13.3), on
/// `app.fabric.rollback_marker.<device_id>`.
struct SharedDocumentMarkerEditor: RollbackMarkerEditing {
    /// The device whose marker this is.
    let device: DeviceId
    /// DC's editor of the account's documents.
    let editor: SharedDocumentEditor
    /// The marker's document.
    let key: SharedDocumentKey

    /// The editor of `device`'s marker.
    init(device: DeviceId, editor: SharedDocumentEditor) throws {
        self.device = device
        self.editor = editor
        key = .globalAccountData(try EventType("app.fabric.rollback_marker.\(device.rawValue)"))
    }

    /// `GET /user/{u}/account_data/app.fabric.rollback_marker.<device_id>`; 404 is `.absent`.
    func fetchLatest(trace: TraceID) async throws(RemoteFailure) -> MarkerCopy {
        switch try await editor.fetchLatest(key, trace: trace) {
        case .absent: .absent
        case .present(let content): .present(content)
        }
    }

    /// DC 13.3's merge of `advanceMarker`.
    func merge(_ advance: MarkerAdvance, onto latest: MarkerCopy) -> MarkerMerge {
        guard let edit = edit(for: advance) else {
            return .preconditionFailed
        }
        switch SharedDocumentMerge.merge(edit, onto: Self.document(latest), policy: .waitForUser) {
        case .write(.content(let content)): return .write(MarkerWrite(content: content))
        case .alreadyApplied: return .alreadyApplied
        case .write(.pushRule), .write(.tag), .needsAttention, .preconditionFailed: return .preconditionFailed
        }
    }

    /// `PUT` the frozen content once.
    func put(_ write: MarkerWrite, trace: TraceID) async throws(RemoteFailure) {
        try await editor.put(.content(write.content), to: key, trace: trace)
    }

    /// DC 13.2's read-back check.
    func isApplied(_ advance: MarkerAdvance, in latest: MarkerCopy) -> Bool {
        guard let edit = edit(for: advance) else {
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: Self.document(latest))
    }

    /// The typed patch for `advance`.
    private func edit(for advance: MarkerAdvance) -> KeyedDocumentEdit? {
        guard let store = try? MarkerStoreID(advance.store.text), let watermark = try? MarkerWatermark(advance.watermark) else {
            return nil
        }
        return try? KeyedDocumentEdit(.rollbackMarker(device, .advanceMarker(store, watermark)))
    }

    /// The copy in DC's form.
    private static func document(_ copy: MarkerCopy) -> LatestDocument {
        switch copy {
        case .absent: .absent
        case .present(let content): .present(content)
        }
    }
}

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
