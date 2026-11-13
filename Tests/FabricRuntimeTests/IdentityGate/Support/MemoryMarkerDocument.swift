import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricSync
import FabricWork
import Synchronization

/// The shared `app.fabric.rollback_markers` document held in memory, merged with DC's real `advanceMarker` rule
/// (`SharedDocumentMerge` over `RollbackMarkerPatch`, DC 13.3), so the kind is checked against the merge rule
/// it runs with in production, with the server replaced by a value the test sets and inspects. The test reads and
/// sets this device's entry (`document`, `set`); `whole` is the document with every device's entry.
final class MemoryMarkerDocument: RollbackMarkerEditing {
    /// The device whose marker this is.
    private let device: DeviceId
    /// The document, the request counts and a scripted overwrite.
    private let state = Mutex(MemoryMarkerState())

    /// An absent marker for `device`.
    init(device: DeviceId) {
        self.device = device
    }

    /// Replaces this device's entry (`.absent` removes it), as another writer would.
    func set(_ entry: MarkerCopy) {
        state.withLock { $0.document = Self.document(with: entry, of: device, in: $0.document) }
    }

    /// Replaces the whole document.
    func setWhole(_ document: MarkerCopy) {
        state.withLock { $0.document = document }
    }

    /// Makes the next `put` land and then have this device's entry overwritten with `entry` before anyone reads it.
    func overwriteAfterNextPut(with entry: MarkerCopy) {
        state.withLock { $0.overwrite = entry }
    }

    /// This device's entry now.
    var document: MarkerCopy {
        guard case .present(let whole) = whole else {
            return .absent
        }
        switch RollbackMarkerDocument.entry(of: device.rawValue, in: whole) {
        case .absent: return .absent
        case .present(let entry): return .present(entry)
        case .undecodable: return .present(JSONObject())
        }
    }

    /// The whole document now.
    var whole: MarkerCopy { state.withLock { $0.document } }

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
            state.document = .present(write.content)
            if let overwrite = state.overwrite {
                state.document = Self.document(with: overwrite, of: device, in: state.document)
            }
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

    /// `document` with `entry` as `device`'s entry.
    private static func document(with entry: MarkerCopy, of device: DeviceId, in document: MarkerCopy) -> MarkerCopy {
        let base: JSONObject =
            switch document {
            case .absent: JSONObject()
            case .present(let object): object
            }
        let marker: JSONObject? =
            switch entry {
            case .absent: nil
            case .present(let object): object
            }
        return .present(RollbackMarkerDocument.setting(marker, for: device.rawValue, in: base) ?? base)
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
