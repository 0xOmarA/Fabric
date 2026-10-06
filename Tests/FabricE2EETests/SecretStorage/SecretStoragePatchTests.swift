import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import Testing

/// The typed secret-storage patches of EI 1.25: each has the inverse compensation runs, entry changes refuse
/// patches that do nothing or remove what they add, and every patch survives its persisted form unchanged.
struct SecretStoragePatchTests {
    /// `describeKey` ↔ `clearKey`, `addEncryption` → `removeEncryption` of exactly the added key ID, the
    /// compare-and-set switch back to what it expected; a removal, an unconditional switch, a switch from no
    /// default and the backup preference have none.
    @Test func everyPatchHasTheInverseCompensationRuns() throws {
        // Arrange
        let new = try SecretStorageKeyId("new")
        let old = try SecretStorageKeyId("old")
        let description = object(["algorithm": "m.secret_storage.v1.aes-hmac-sha2"])
        let copy = SecretEntryCopy(keyId: new, encrypted: object(["iv": "a", "ciphertext": "b", "mac": "c"]))
        let patches: [SecretStoragePatch] = [
            .describeKey(new, description), .secret(.crossSigningMaster, .adding(copy)),
            .secret(.megolmBackupV1, try SecretEntryChange(addition: copy, removals: [old])),
            .defaultKey(.compareAndSet(expected: .key(old), to: new)), .secret(.crossSigningMaster, try SecretEntryChange(addition: nil, removals: [old])),
            .defaultKey(.unconditional(to: new)), .defaultKey(.compareAndSet(expected: .none, to: new)), .keyBackup(.enabled),
        ]

        // Act
        let inverses = patches.map(\.inverse)

        // Assert
        #expect(
            inverses == [
                .clearKey(new, written: description), .secret(.crossSigningMaster, try SecretEntryChange(addition: nil, removals: [new])),
                .secret(.megolmBackupV1, try SecretEntryChange(addition: nil, removals: [new])), .defaultKey(.compareAndSet(expected: .key(new), to: old)),
                nil, nil, nil, nil,
            ])
        #expect(patches.map(\.document) == [.keyDescription(new), .secret(.crossSigningMaster), .secret(.megolmBackupV1), .defaultKey, .secret(.crossSigningMaster), .defaultKey, .defaultKey, .keyBackup])
    }

    /// An entry change that neither adds nor removes, or removes the key ID it adds, is refused with its reason;
    /// removals are kept in byte order whatever order they were given in.
    @Test func entryChangesRefuseEmptyAndSelfDefeatingChanges() throws {
        // Arrange
        let id = try SecretStorageKeyId("k")
        let copy = SecretEntryCopy(keyId: id, encrypted: JSONObject())
        let ids = try ["zeta", "alpha", "Mid"].map { try SecretStorageKeyId($0) }

        // Act
        let empty = Result { () throws(SecretPatchError) in try SecretEntryChange(addition: nil, removals: []) }
        let selfDefeating = Result { () throws(SecretPatchError) in try SecretEntryChange(addition: copy, removals: [id]) }
        let ordered = try SecretEntryChange(addition: nil, removals: Set(ids)).removals

        // Assert
        #expect(throws: SecretPatchError.empty) { try empty.get() }
        #expect(throws: SecretPatchError.removesItsAddition) { try selfDefeating.get() }
        #expect(ordered.map(\.rawValue) == ["Mid", "alpha", "zeta"])
    }

    /// Every patch round-trips through its persisted JSON form, and an empty key ID or an unknown tag is refused.
    @Test func patchesRoundTripTheirPersistedForm() throws {
        // Arrange
        let new = try SecretStorageKeyId("new")
        let old = try SecretStorageKeyId("old")
        let patches: [SecretStoragePatch] = [
            .describeKey(new, object(["algorithm": "x", "iv": "y"])), .clearKey(new, written: object(["algorithm": "x"])),
            .secret(.unknown("org.example.secret"), try SecretEntryChange(addition: SecretEntryCopy(keyId: new, encrypted: object(["iv": "1"])), removals: [old])),
            .defaultKey(.unconditional(to: new)), .defaultKey(.compareAndSet(expected: .none, to: new)), .defaultKey(.compareAndSet(expected: .key(old), to: new)),
            .keyBackup(.disabled),
        ]

        // Act
        let decoded = try patches.map { try SecretStoragePatch(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }
        let emptyId = Result { () throws(SecretStorageValueError) in try SecretStorageKeyId("") }
        let unknown = try JSONDocument.parse(Array(#"["replaceAll", {}]"#.utf8))
        let unknownTag = Result { () throws(JSONDecodingError) in try SecretStoragePatch(json: unknown.root) }

        // Assert
        #expect(decoded == patches)
        #expect(throws: SecretStorageValueError.invalidKeyId) { try emptyId.get() }
        #expect(throws: JSONDecodingError.self) { try unknownTag.get() }
    }
}

/// A JSON object of string members, in key order.
private func object(_ members: [String: String]) -> JSONObject {
    JSONObject(members: members.sorted { $0.key < $1.key }.map { JSONObject.Member(key: JSONKey($0.key), value: .string($0.value)) })
}
