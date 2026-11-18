import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// An edit that cannot be decrypted yet (the lead's rule of 2026-11-16): search holds exactly what the conversation
/// shows. While the edit waits for its key the record keeps the original's text and is marked edited; in the step in
/// which the edit decrypts, the record's text and tokens are replaced, so the old wording stops being found then.
@Suite(.scratchDirectory)
struct SearchFileUndecryptedEditTests {
    /// The room.
    static let room = TestIDs.room("undecrypted-edit")
    /// The original.
    static let original = TestEvent.text("plan", "meeting on tuesday", at: 1_700_000_000_000)
    /// Its edit, encrypted, its relation in clear.
    static let edit = TestEvent(
        id: TestIDs.event("plan-edit"), type: "m.room.encrypted", timestamp: 1_700_000_100_000,
        content: [
            "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAedit", "session_id": "late-session", "sender_key": "key",
            "device_id": "DEVICE", "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.id.rawValue)],
        ])
    /// The edit's payload once decrypted.
    static let payload: JSONValue = [
        "msgtype": "m.text", "body": "* meeting on wednesday",
        "m.new_content": ["msgtype": "m.text", "body": "meeting on wednesday"],
    ]

    /// The edit arrives without its key, then decrypts: until then the original's words find the message, marked
    /// edited; from the decrypting step on only the edited words do. Fails if the old tokens survive the decryption,
    /// or if the undecryptable edit makes the message unfindable.
    @Test func editArrivesUndecryptableThenDecrypts() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        try await harness.receive([Self.original], in: Self.room)
        try await harness.store.edit(Self.original, with: Self.edit, in: Self.room)
        try await harness.drain()
        let waiting = try #require(try await harness.record(Self.original))
        let foundWhileWaiting = try await harness.events(withWord: "tuesday")

        // Act
        try await harness.decryptEdit(Self.edit, of: Self.original, in: Self.room, payload: Self.payload)
        try await harness.drain()

        // Assert
        #expect(waiting.text == "meeting on tuesday")
        #expect(waiting.kinds.contains(.edited))
        #expect(foundWhileWaiting == [Self.original.id.rawValue])
        let decrypted = try #require(try await harness.record(Self.original))
        #expect(decrypted.text == "meeting on wednesday")
        #expect(decrypted.key == waiting.key)
        #expect(try await harness.events(withWord: "tuesday").isEmpty)
        #expect(try await harness.events(withWord: "wednesday") == [Self.original.id.rawValue])
        await harness.close()
    }

    /// The edit's key arrives before the edit: the edit is readable when it is stored, and the step that stores it
    /// replaces the original's words. Fails if the old tokens survive the edit.
    @Test func keyForTheEditArrivesFirst() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        try await harness.receive([Self.original], in: Self.room)

        // Act
        try await harness.storeDecryptedEdit(Self.edit, of: Self.original, in: Self.room, payload: Self.payload)
        try await harness.drain()

        // Assert
        let record = try #require(try await harness.record(Self.original))
        #expect(record.text == "meeting on wednesday")
        #expect(record.kinds.contains(.edited))
        #expect(try await harness.events(withWord: "tuesday").isEmpty)
        #expect(try await harness.events(withWord: "wednesday") == [Self.original.id.rawValue])
        await harness.close()
    }

    /// The original is deleted while its edit waits for a key; the key comes later: neither wording is ever found
    /// again. Fails if the deletion leaves tokens or the late decryption brings the message back.
    @Test func originalDeletedWhileTheEditWaits() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        try await harness.receive([Self.original], in: Self.room)
        try await harness.store.edit(Self.original, with: Self.edit, in: Self.room)
        try await harness.drain()
        try await harness.store.redact(Self.original, in: Self.room)
        try await harness.drain()

        // Act
        try await harness.decryptEdit(Self.edit, of: Self.original, in: Self.room, payload: Self.payload)
        try await harness.drain()

        // Assert
        #expect(try await harness.records().isEmpty)
        #expect(try await harness.events(withWord: "tuesday").isEmpty)
        #expect(try await harness.events(withWord: "wednesday").isEmpty)
        #expect(try await harness.indexDump().isEmpty)
        await harness.close()
    }
}
