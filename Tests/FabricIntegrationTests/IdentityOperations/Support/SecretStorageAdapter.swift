import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricSync
import FabricWork

/// The conformance FabricRuntime gives `SecretStorageEditing` (EI 5.2 D8; reference code for W9.1): DC's
/// `SharedDocumentEditor` for the requests and `SharedDocumentMerge` over DC's own secret-storage patches for
/// the rules (DC 13.3), so EI's patches are merged exactly as DC writes them.
struct SharedDocumentSecretEditor: SecretStorageEditing {
    /// DC's editor of the account's documents.
    let editor: SharedDocumentEditor

    /// `GET` the document; 404 is `.absent`.
    func fetchLatest(_ document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) -> DocumentCopy {
        guard let key = try? EventType(document.eventType) else {
            throw .classified(.localFault)
        }
        switch try await editor.fetchLatest(.globalAccountData(key), trace: trace) {
        case .absent: return .absent
        case .present(let object): return .present(object)
        }
    }

    /// DC 13.3's merge of the patch.
    func merge(_ patch: SecretStoragePatch, onto latest: DocumentCopy) -> PatchMerge {
        guard let edit = Self.edit(for: patch) else {
            return .preconditionFailed
        }
        switch SharedDocumentMerge.merge(edit, onto: Self.document(latest), policy: .waitForUser) {
        case .write(.content(let content)): return .write(DocumentWrite(content: content))
        case .alreadyApplied: return .alreadyApplied
        case .needsAttention: return .needsAttention
        case .preconditionFailed, .write(.pushRule), .write(.tag): return .preconditionFailed
        }
    }

    /// `PUT` the frozen content once.
    func put(_ write: DocumentWrite, to document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) {
        guard let key = try? EventType(document.eventType) else {
            throw .classified(.localFault)
        }
        try await editor.put(.content(write.content), to: .globalAccountData(key), trace: trace)
    }

    /// DC 13.2's read-back check.
    func isApplied(_ patch: SecretStoragePatch, in latest: DocumentCopy) -> Bool {
        guard let edit = Self.edit(for: patch) else {
            return false
        }
        return SharedDocumentMerge.isEffectPresent(edit, in: Self.document(latest))
    }

    /// DC's edit for EI's patch.
    private static func edit(for patch: SecretStoragePatch) -> KeyedDocumentEdit? {
        do {
            switch patch {
            case .describeKey(let id, let description):
                return try KeyedDocumentEdit(.secretStorageKey(try SecretStorageKeyID(id.rawValue), .describeKey(description)))
            case .clearKey(let id, let written):
                return try KeyedDocumentEdit(.secretStorageKey(try SecretStorageKeyID(id.rawValue), .clearKey(written: written)))
            case .secret(let name, let change):
                let addition = try change.addition.map { copy in
                    SecretCopy(keyID: try SecretStorageKeyID(copy.keyId.rawValue), encrypted: copy.encrypted)
                }
                let removals = Set(try change.removals.map { try SecretStorageKeyID($0.rawValue) })
                let expected = try change.expected.map { expectation in
                    ExpectedSecretEntry(keyID: try SecretStorageKeyID(expectation.keyId.rawValue), acceptable: expectation.acceptable)
                }
                return try KeyedDocumentEdit(.secret(name, try SecretPatch(addition: addition, removals: removals, expected: expected)))
            case .defaultKey(.unconditional(let to)):
                return try KeyedDocumentEdit(.defaultKey(.switchDefault(to: try SecretStorageKeyID(to.rawValue))))
            case .defaultKey(.compareAndSet(let expected, let to)):
                let expectation: ExpectedDefaultKey =
                    switch expected {
                    case .none: .none
                    case .key(let id): .key(try SecretStorageKeyID(id.rawValue))
                    }
                return try KeyedDocumentEdit(.defaultKey(.compareAndSwitch(expected: expectation, to: try SecretStorageKeyID(to.rawValue))))
            case .keyBackup(.enabled):
                return try KeyedDocumentEdit(.keyBackup(.set(.enabled)))
            case .keyBackup(.disabled):
                return try KeyedDocumentEdit(.keyBackup(.set(.disabled)))
            }
        } catch {
            return nil
        }
    }

    /// The copy in DC's form.
    private static func document(_ copy: DocumentCopy) -> LatestDocument {
        switch copy {
        case .absent: .absent
        case .present(let object): .present(object)
        }
    }
}
