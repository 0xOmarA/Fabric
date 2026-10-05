import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Edit selection and effective content (DC 8.2, 8.3, D20; spec event_replacements.md).
///
/// The oracle here is the spec's text (the greatest `origin_server_ts`, ties by the lexicographically
/// greatest event ID, and the validity list); the third-party check against tuwunel's bundled replacement
/// is `RelationsInteropTests.editSelectionMatchesTuwunelBundledReplacement`.
@Suite(.scratchDirectory)
struct EditSelectionTests {
    /// The winning edit is the valid replacement with the greatest timestamp, the lexicographically greater
    /// event ID breaking a tie, whatever the arrival order; replacements from another sender, without
    /// `m.new_content`, or of an edit are ignored even though their timestamps are greater, and edits stored
    /// before their original become valid when it arrives.
    @Test func editSelectionFollowsSpecOrder() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let forward = RoomID.make("forward")
        let backward = RoomID.make("backward")
        func events(_ prefix: String) -> [TestEvent] {
            [
                .message("\(prefix)-original", "first", timestamp: 100),
                .edit("\(prefix)-edit-a", of: "\(prefix)-original", "tie loser", timestamp: 300),
                .edit("\(prefix)-edit-b", of: "\(prefix)-original", "tie winner", timestamp: 300),
                .edit("\(prefix)-edit-early", of: "\(prefix)-original", "older", timestamp: 200),
                .edit("\(prefix)-foreign", of: "\(prefix)-original", "not the sender", sender: RelationsFixture.carol, timestamp: 900),
                TestEvent(
                    "\(prefix)-no-new-content", timestamp: 950,
                    content: [
                        "msgtype": "m.text", "body": "* no new content",
                        "m.relates_to": ["rel_type": "m.replace", "event_id": .string(EventID.make("\(prefix)-original").rawValue)],
                    ]),
                .edit("\(prefix)-edit-of-edit", of: "\(prefix)-edit-b", "nested", timestamp: 990),
            ]
        }
        let forwardEvents = events("f")
        let backwardEvents = events("b").reversed()

        // Act
        try await fixture.store(Array(forwardEvents.prefix(3)), in: forward)
        try await fixture.store(Array(forwardEvents.dropFirst(3)), in: forward)
        try await fixture.store(Array(backwardEvents.prefix(4)), in: backward)
        try await fixture.store(Array(backwardEvents.dropFirst(4)), in: backward)
        let results = try await fixture.read { snapshot throws(StoreFailure) in
            [
                try RelationsRead.effectiveContent(of: EventID.make("f-original"), in: snapshot),
                try RelationsRead.effectiveContent(of: EventID.make("b-original"), in: snapshot),
            ]
        }
        let validities = try await fixture.read { snapshot throws(StoreFailure) in
            try ["f-foreign", "f-no-new-content", "f-edit-of-edit", "b-edit-early"].map { name throws(StoreFailure) in
                try RelationsRead.relation(of: EventID.make(name), in: snapshot)
            }
        }
        let audit = try await fixture.audit([forward, backward])

        // Assert
        #expect(results.first?.edit == .edited(by: EventID.make("f-edit-b")))
        #expect(results.first?.editCount == 3)
        #expect(results.last?.edit == .edited(by: EventID.make("b-edit-b")))
        #expect(results.last?.editCount == 3)
        #expect(validities.map(\.validity) == [.invalid(.senderMismatch), .invalid(.missingNewContent), .invalid(.targetIsReplacement), .valid])
        #expect(audit.mismatches == [])
    }

    /// Redacting the latest edit reverts the effective content to the previous edit, with the content version
    /// it had before that edit existed; redacting the original then shows no edit at all, while the remaining
    /// edit's relation stays valid (it is not redacted itself) (C90).
    @Test func redactedLatestEditReverts() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("revert")
        try await fixture.store([.message("original", "hello", timestamp: 100), .edit("edit-1", of: "original", "hello one", timestamp: 200)], in: room)
        let versionWithFirstEdit = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("original"), in: snapshot)
        }
        try await fixture.store([.edit("edit-2", of: "original", "hello two", timestamp: 300)], in: room)
        let beforeRedaction = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("original"), in: snapshot)
        }

        // Act
        try await fixture.store([.redaction("redact-edit-2", of: "edit-2", timestamp: 400)], in: room)
        let afterEditRedaction = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("original"), in: snapshot)
        }
        try await fixture.store([.redaction("redact-original", of: "original", timestamp: 500)], in: room)
        let afterOriginalRedaction = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("original"), in: snapshot)
        }
        let firstEditRelation = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.relation(of: EventID.make("edit-1"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(beforeRedaction.edit == .edited(by: EventID.make("edit-2")))
        #expect(afterEditRedaction.edit == .edited(by: EventID.make("edit-1")))
        #expect(afterEditRedaction.editCount == 1)
        #expect(afterEditRedaction.version == versionWithFirstEdit.version)
        #expect(afterEditRedaction.version != beforeRedaction.version)
        #expect(afterOriginalRedaction.edit == .unedited)
        #expect(afterOriginalRedaction.editCount == 0)
        #expect(firstEditRelation.validity == .valid)
        #expect(audit.mismatches == [])
    }

    /// An encrypted replacement stays `pendingDecryption` and does not apply until its payload decrypts with
    /// `m.new_content`; then it wins, and the content version changes with the decryption.
    @Test func encryptedEditAppliesOnlyAfterItsPayloadDecrypts() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("encrypted")
        let ciphertext: JSONValue = ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "session_id": "s", "device_id": "D", "sender_key": "k"]
        var editContent = ciphertext
        if case .object(var object) = editContent {
            object[JSONKey("m.relates_to")] = ["rel_type": "m.replace", "event_id": .string(EventID.make("secret").rawValue)]
            editContent = .object(object)
        }
        try await fixture.store(
            [
                TestEvent("secret", type: "m.room.encrypted", timestamp: 100, content: ciphertext),
                TestEvent("secret-edit", type: "m.room.encrypted", timestamp: 200, content: editContent),
            ], in: room)
        let pending = try await fixture.read { snapshot throws(StoreFailure) in
            (try RelationsRead.relation(of: EventID.make("secret-edit"), in: snapshot),
             try RelationsRead.effectiveContent(of: EventID.make("secret"), in: snapshot))
        }

        // Act
        try await fixture.decrypt(
            EventID.make("secret-edit"), in: room, type: "m.room.message",
            content: ["msgtype": "m.text", "body": "* better", "m.new_content": ["msgtype": "m.text", "body": "better"]])
        let decrypted = try await fixture.read { snapshot throws(StoreFailure) in
            (try RelationsRead.relation(of: EventID.make("secret-edit"), in: snapshot),
             try RelationsRead.effectiveContent(of: EventID.make("secret"), in: snapshot))
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(pending.0.validity == .pendingDecryption)
        #expect(pending.1.edit == .unedited)
        #expect(decrypted.0.validity == .valid)
        #expect(decrypted.1.edit == .edited(by: EventID.make("secret-edit")))
        #expect(decrypted.1.version != pending.1.version)
        #expect(audit.mismatches == [])
    }

    /// A valid replacement row stored under another room, naming an original, is stale (a valid replacement lies
    /// in its original's room) and counts for nothing: when a new edit of the original commits, `apply` selects
    /// among the original's own room's replacements only, as the whole-room rebuild does, so the new edit wins
    /// over the stale row's later timestamp, the edit count is two, and the audit finds nothing.
    @Test func applyIgnoresAStaleReplacementRowOfAnotherRoom() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("applyStale")
        let elsewhere = RoomID.make("applyStaleElsewhere")
        try await fixture.store(
            [.message("apply-stale-original", "first", timestamp: 100), .edit("apply-stale-edit", of: "apply-stale-original", "second", timestamp: 200)],
            in: room)
        try await fixture.store([.message("apply-stale-neighbour", "hi", timestamp: 100)], in: elsewhere)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.strayReplacement(of: EventID.make("apply-stale-original"), in: room, storedUnder: elsewhere, txn: &txn)
        }

        // Act
        try await fixture.store([.edit("apply-stale-later", of: "apply-stale-original", "third", timestamp: 300)], in: room)
        let effective = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("apply-stale-original"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(effective.edit == .edited(by: EventID.make("apply-stale-later")))
        #expect(effective.editCount == 2)
        #expect(audit.mismatches == [])
    }
}

extension RelationRead {
    /// The validity of a stored relation, `nil` without one.
    var validity: RelationRowValidity? {
        switch self {
        case .relation(let relation): relation.validity
        case .none: nil
        }
    }
}

extension EffectiveContentRead {
    /// The edit state, `nil` when not computed.
    var edit: EditState? {
        switch self {
        case .computed(let content): content.edit
        case .notComputed: nil
        }
    }

    /// The edit count, `nil` when not computed.
    var editCount: Int64? {
        switch self {
        case .computed(let content): content.editCount
        case .notComputed: nil
        }
    }

    /// The content version, `nil` when not computed.
    var version: [UInt8]? {
        switch self {
        case .computed(let content): content.contentVersion
        case .notComputed: nil
        }
    }
}
