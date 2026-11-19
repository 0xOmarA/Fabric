import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import FabricWork
import Testing

/// A secret patch that expects entries (DC 13.3; the audit's S-3): it writes only while each named entry holds one of its
/// acceptable values in the latest copy, and otherwise fails its precondition and writes nothing. EI's backup-key patches
/// expect the entries their decision read, so a key another device wrote since is neither overwritten nor removed.
struct SecretPatchExpectationTests {
    /// The default key's ID.
    static let defaultKey = try! SecretStorageKeyID("default")
    /// An older key's ID.
    static let olderKey = try! SecretStorageKeyID("older")
    /// The copy the decision read under the default key.
    static let read: JSONValue = ["iv": "aXY", "ciphertext": "cmVhZA", "mac": "bWFj"]
    /// Another device's copy written since.
    static let written: JSONValue = ["iv": "aXYy", "ciphertext": "d3JpdHRlbg", "mac": "bWFjMg"]
    /// This Mac's copy.
    static let ours: JSONObject = ["iv": "aXYz", "ciphertext": "b3Vycw", "mac": "bWFjMw"]

    /// The document with `entries` and an unknown field.
    static func document(_ entries: [(SecretStorageKeyID, JSONValue)]) -> JSONObject {
        JSONObject(members: [
            JSONObject.Member(
                key: "encrypted", value: .object(JSONObject(members: entries.map { JSONObject.Member(key: JSONKey($0.0.rawValue), value: $0.1) }))),
            JSONObject.Member(key: "org.example.unknown", value: true),
        ])
    }

    /// The outcome of `patch` merged onto `document`.
    static func merge(_ patch: SecretPatch, onto document: JSONObject?) throws -> DocumentMergeOutcome {
        let latest: LatestDocument = document.map { .present($0) } ?? .absent
        return SharedDocumentMerge.merge(try KeyedDocumentEdit(.secret(.megolmBackupV1, patch)), onto: latest, policy: .waitForUser)
    }

    /// Writing this Mac's copy under the default key, expecting the copy read there: the copy read is replaced and the
    /// rest kept; another device's copy written since fails the precondition and nothing is written.
    @Test func anAdditionWritesOnlyOverTheCopyItRead() throws {
        // Arrange
        let patch = try SecretPatch(
            addition: SecretCopy(keyID: Self.defaultKey, encrypted: Self.ours), removals: [],
            expected: [ExpectedSecretEntry(keyID: Self.defaultKey, acceptable: [Self.read])])

        // Act
        let overRead = try Self.merge(patch, onto: Self.document([(Self.defaultKey, Self.read), (Self.olderKey, Self.read)]))
        let overWritten = try Self.merge(patch, onto: Self.document([(Self.defaultKey, Self.written), (Self.olderKey, Self.read)]))

        // Assert
        #expect(overRead == .write(.content(Self.document([(Self.defaultKey, .object(Self.ours)), (Self.olderKey, Self.read)]))))
        guard case .preconditionFailed = overWritten else {
            Issue.record("another device's copy was overwritten: \(overWritten)")
            return
        }
    }

    /// Removing the older key's copy, expecting the copy read there: a copy another device wrote there since fails the
    /// precondition, and an entry expected absent that appeared does too.
    @Test func aRemovalRemovesOnlyTheCopyItRead() throws {
        // Arrange
        let removal = try SecretPatch(
            addition: nil, removals: [Self.olderKey], expected: [ExpectedSecretEntry(keyID: Self.olderKey, acceptable: [Self.read])])
        let expectingAbsent = try SecretPatch(
            addition: SecretCopy(keyID: Self.olderKey, encrypted: Self.ours), removals: [],
            expected: [ExpectedSecretEntry(keyID: Self.defaultKey, acceptable: [nil])])

        // Act
        let read = try Self.merge(removal, onto: Self.document([(Self.olderKey, Self.read)]))
        let written = try Self.merge(removal, onto: Self.document([(Self.olderKey, Self.written)]))
        let stillAbsent = try Self.merge(expectingAbsent, onto: nil)
        let appeared = try Self.merge(expectingAbsent, onto: Self.document([(Self.defaultKey, Self.written)]))

        // Assert
        #expect(read == .write(.content(Self.document([]))))
        guard case .preconditionFailed = written, case .preconditionFailed = appeared else {
            Issue.record("a changed entry was written over: \(written), \(appeared)")
            return
        }
        guard case .write = stillAbsent else {
            Issue.record("an entry expected absent and absent was not written: \(stillAbsent)")
            return
        }
    }

    /// A copy this Mac already wrote reads as applied whatever the patch expected (a write whose response was lost), and
    /// a value among several acceptable ones lets the patch write.
    @Test func anAppliedPatchAndAnyAcceptableValueWrite() throws {
        // Arrange
        let patch = try SecretPatch(
            addition: SecretCopy(keyID: Self.defaultKey, encrypted: Self.ours), removals: [Self.olderKey],
            expected: [ExpectedSecretEntry(keyID: Self.olderKey, acceptable: [Self.read, Self.written])])

        // Act
        let applied = try Self.merge(patch, onto: Self.document([(Self.defaultKey, .object(Self.ours))]))
        let second = try Self.merge(patch, onto: Self.document([(Self.olderKey, Self.written)]))

        // Assert
        #expect(applied == .alreadyApplied)
        #expect(second == .write(.content(Self.document([(Self.defaultKey, .object(Self.ours))]))))
    }

    /// The JSON form keeps the expectations, and a patch without any encodes as before they existed (no `expect`).
    @Test func expectationsRoundTripAndAPatchWithoutThemEncodesAsBefore() throws {
        // Arrange
        let expecting = try SecretPatch(
            addition: nil, removals: [Self.olderKey], expected: [ExpectedSecretEntry(keyID: Self.olderKey, acceptable: [Self.read, nil])])
        let plain = try SecretPatch(addition: nil, removals: [Self.olderKey])

        // Act
        let decoded = try SecretPatch(json: try JSONDocument.parse(expecting.jsonValue().encoded()).root)
        let plainForm = plain.jsonValue()

        // Assert
        #expect(decoded == expecting)
        #expect(plainForm == ["add": .null, "remove": [Self.olderKey.jsonValue()]])
    }
}
