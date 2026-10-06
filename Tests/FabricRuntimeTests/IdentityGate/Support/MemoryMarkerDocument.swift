import FabricCore
import FabricE2EE
import FabricJSON
import FabricSync
import FabricWork
import Synchronization

/// This device's rollback marker held in memory, merged with DC's real `advanceMarker` rule
/// (`SharedDocumentMerge` over `RollbackMarkerPatch`, DC 13.3), so the kind is checked against the merge rule
/// it runs with in production, with the server replaced by a value the test sets and inspects.
final class MemoryMarkerDocument: RollbackMarkerEditing {
    /// The device whose marker this is.
    private let device: DeviceId
    /// The document, the request counts and a scripted overwrite.
    private let state = Mutex(MemoryMarkerState())

    /// An absent marker for `device`.
    init(device: DeviceId) {
        self.device = device
    }

    /// Replaces the document, as another writer would.
    func set(_ document: MarkerCopy) {
        state.withLock { $0.document = document }
    }

    /// Makes the next `put` land and then be overwritten with `document` before anyone reads it.
    func overwriteAfterNextPut(with document: MarkerCopy) {
        state.withLock { $0.overwrite = document }
    }

    /// The document now.
    var document: MarkerCopy { state.withLock { $0.document } }

    /// `GET` requests so far.
    var gets: Int { state.withLock { $0.gets } }

    /// `PUT` requests so far.
    var puts: Int { state.withLock { $0.puts } }

    /// The document.
    func fetchLatest(trace: TraceID) async throws(RemoteFailure) -> MarkerCopy {
        state.withLock { state in
            state.gets += 1
            return state.document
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

    /// Stores the content, then applies a scripted overwrite.
    func put(_ write: MarkerWrite, trace: TraceID) async throws(RemoteFailure) {
        state.withLock { state in
            state.puts += 1
            state.document = state.overwrite ?? .present(write.content)
            state.overwrite = nil
        }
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

/// What the memory marker keeps.
private struct MemoryMarkerState {
    /// The document.
    var document = MarkerCopy.absent
    /// `GET` requests.
    var gets = 0
    /// `PUT` requests.
    var puts = 0
    /// The content the next `put` is overwritten with.
    var overwrite: MarkerCopy?
}

/// Records every retirement the kind asks for and answers `recorded`.
final class RecordingRetirements: GateRetirementSink {
    /// The reasons recorded, in order.
    private let recorded = Mutex<[MarkerRetirement]>([])

    /// An empty recorder.
    init() {}

    /// The reasons recorded so far.
    var reasons: [MarkerRetirement] { recorded.withLock { $0 } }

    /// Records `reason`.
    func record(_ reason: MarkerRetirement) async -> RetirementRecording {
        recorded.withLock { $0.append(reason) }
        return .recorded
    }
}
