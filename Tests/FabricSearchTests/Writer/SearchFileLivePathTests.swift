import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The search file's live path (search engine options 4.4; the writer's brief, point 1): a message that becomes
/// readable gets its record and tokens, an edit replaces them, a redaction removes them, a thread reply is marked, an
/// eviction keeps them, whatever order the pieces arrive in. Every test drives the account store as the sync writes
/// it, lets the store's transaction write the outbox (`SearchFileStage`) and the drain write the search file.
@Suite(.scratchDirectory)
struct SearchFileLivePathTests {
    /// The room.
    static let room = TestIDs.room("live-path")

    /// A message in clear gets its record with its text, conversation, sender and key, its word tokens, and its field
    /// tokens. Fails if the drain drops a message, stores another text, or writes no field tokens.
    @Test func clearMessageGetsItsRecordAndTokens() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let message = TestEvent.text("clear", "Quarterly planning notes", at: 1_700_000_000_000)

        // Act
        let counts = try await harness.receive([message], in: Self.room)

        // Assert
        let record = try #require(try await harness.record(message))
        #expect(record.text == "Quarterly planning notes")
        #expect(record.room == Self.room.rawValue)
        #expect(record.sender == SearchStore.bob.rawValue)
        #expect(record.key >> 16 == 1_700_000_000_000)
        #expect(record.analysis == 1)
        #expect(try await harness.events(withWord: "planning") == [message.id.rawValue])
        #expect(try await harness.events(withWord: "plann", mark: .form) == [message.id.rawValue])
        #expect(try await harness.events(withField: .conversation(Self.room)) == [message.id.rawValue])
        #expect(try await harness.events(withField: .sender(SearchStore.bob)) == [message.id.rawValue])
        #expect(counts.written == 1)
        await harness.close()
    }

    /// An encrypted message without its key gets no record and counts as waiting; its key's arrival writes it in the
    /// drain of the decrypting commit. Fails if a message waiting for keys is indexed from its ciphertext, or if a late
    /// key is not followed.
    @Test func lateKeyIndexesTheMessageThen() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let secret = TestEvent.encrypted("secret", at: 1_700_000_000_000)
        let waiting = try await harness.receive([secret], in: Self.room)
        let recordBefore = try await harness.record(secret)

        // Act
        try await harness.store.decrypt(secret, in: Self.room, content: ["msgtype": "m.text", "body": "launch codes"])
        let counts = try await harness.drain()

        // Assert
        #expect(recordBefore == nil)
        #expect(waiting.waitingForKey == 1)
        #expect(try await harness.record(secret)?.text == "launch codes")
        #expect(try await harness.events(withWord: "launch") == [secret.id.rawValue])
        #expect(counts.written == 1)
        await harness.close()
    }

    /// An edit replaces the record's text and tokens under the same key: the new words find it, the old ones no longer
    /// do. Fails if an edit leaves the old tokens (the deliberate mistake: no delete of the old FTS5 row) or moves the
    /// message in time.
    @Test func editReplacesTextAndTokensUnderTheSameKey() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let original = TestEvent.text("original", "meeting on tuesday", at: 1_700_000_000_000)
        let edit = TestEvent.edit("edit", of: original, body: "meeting on wednesday", at: 1_700_000_100_000)
        try await harness.receive([original], in: Self.room)
        let keyBefore = try #require(try await harness.record(original)).key

        // Act
        try await harness.store.edit(original, with: edit, in: Self.room)
        let counts = try await harness.drain()

        // Assert
        let record = try #require(try await harness.record(original))
        #expect(record.text == "meeting on wednesday")
        #expect(record.key == keyBefore)
        #expect(try await harness.events(withWord: "wednesday") == [original.id.rawValue])
        #expect(try await harness.events(withWord: "tuesday").isEmpty)
        #expect(try await harness.record(edit) == nil)
        #expect(counts.replaced == 1)
        #expect(try await harness.records().count == 1)
        await harness.close()
    }

    /// An edit stored before its original: the edit alone writes nothing, and the original arrives already edited, so
    /// only the edited text is found. Fails if the edit event is indexed as a message of its own or the original is
    /// indexed with its first text.
    @Test func editBeforeTheOriginal() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let original = TestEvent.text("late-original", "draft budget", at: 1_700_000_000_000)
        let edit = TestEvent.edit("early-edit", of: original, body: "final budget", at: 1_700_000_100_000)
        try await harness.receive([edit], in: Self.room)
        let afterEdit = try await harness.records()

        // Act
        try await harness.receiveOriginal(original, editedBy: edit, in: Self.room)
        try await harness.drain()

        // Assert
        #expect(afterEdit.isEmpty)
        #expect(try await harness.records().map(\.event) == [original.id.rawValue])
        #expect(try await harness.record(original)?.text == "final budget")
        #expect(try await harness.events(withWord: "draft").isEmpty)
        #expect(try await harness.events(withWord: "final") == [original.id.rawValue])
        await harness.close()
    }

    /// A redaction removes the record and every token of the message, field tokens included. Fails if a deletion
    /// leaves the record (the deliberate mistake: no delete of the record) or its FTS5 row.
    @Test func redactionRemovesRecordAndTokens() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let kept = TestEvent.text("kept", "harmless words", at: 1_700_000_000_000)
        let removed = TestEvent.text("removed", "regrettable words", at: 1_700_000_001_000)
        try await harness.receive([kept, removed], in: Self.room)

        // Act
        try await harness.store.redact(removed, in: Self.room)
        let counts = try await harness.drain()

        // Assert
        #expect(try await harness.records().map(\.event) == [kept.id.rawValue])
        #expect(try await harness.events(withWord: "regrettable").isEmpty)
        #expect(try await harness.events(withWord: "words") == [kept.id.rawValue])
        #expect(try await harness.events(withField: .conversation(Self.room)) == [kept.id.rawValue])
        #expect(counts.removed == 1)
        await harness.close()
    }

    /// A redaction before the edit: the message is gone and the later edit does not bring it back with the edited
    /// text. Fails if an edit of a redacted message is indexed.
    @Test func redactionBeforeTheEdit() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let original = TestEvent.text("doomed", "old secret", at: 1_700_000_000_000)
        let edit = TestEvent.edit("doomed-edit", of: original, body: "new secret", at: 1_700_000_100_000)
        try await harness.receive([original], in: Self.room)
        try await harness.store.redact(original, in: Self.room)
        try await harness.drain()

        // Act
        try await harness.store.edit(original, with: edit, in: Self.room)
        try await harness.drain()

        // Assert
        #expect(try await harness.records().isEmpty)
        #expect(try await harness.events(withWord: "secret").isEmpty)
        await harness.close()
    }

    /// A key that arrives after the redaction of an encrypted message never indexes it. Fails if a late decryption
    /// writes a redacted message.
    @Test func keyAfterTheRedaction() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let secret = TestEvent.encrypted("redacted-secret", at: 1_700_000_000_000)
        try await harness.receive([secret], in: Self.room)
        try await harness.store.redact(secret, in: Self.room)
        try await harness.drain()

        // Act
        try await harness.store.decrypt(secret, in: Self.room, content: ["msgtype": "m.text", "body": "redacted payload"])
        try await harness.drain()

        // Assert
        #expect(try await harness.records().isEmpty)
        #expect(try await harness.events(withWord: "payload").isEmpty)
        await harness.close()
    }

    /// The same event delivered twice, and the same outbox drained twice, leave one record and one FTS5 row. Fails if
    /// a second delivery writes a second record or a second row.
    @Test func sameEventTwiceLeavesOneRecord() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let message = TestEvent.text("twice", "duplicate delivery", at: 1_700_000_000_000)
        try await harness.receive([message], in: Self.room)

        // Act
        let second = try await harness.receive([message], in: Self.room)
        let third = try await harness.drain()

        // Assert
        #expect(try await harness.records().count == 1)
        #expect(try await harness.events(withWord: "duplicate") == [message.id.rawValue])
        #expect(second.written == 0)
        #expect(second.replaced == 0)
        #expect(third == SearchWriteCounts())
        await harness.close()
    }

    /// An evicted message keeps its record and tokens (part D's decision: eviction never removes a search record).
    /// Fails if eviction is treated as a deletion.
    @Test func evictionKeepsTheRecord() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let message = TestEvent.text("old", "ancient history", at: 1_600_000_000_000)
        try await harness.receive([message], in: Self.room)

        // Act
        try await harness.store.evict(message, in: Self.room)
        try await harness.drain()

        // Assert
        #expect(try await harness.record(message)?.text == "ancient history")
        #expect(try await harness.events(withWord: "ancient") == [message.id.rawValue])
        await harness.close()
    }

    /// A thread reply is marked `thread` with its root, and its own messages `own`. Fails if a reply loses its thread
    /// or the person's own messages are not marked.
    @Test func threadReplyAndOwnMessageAreMarked() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let root = TestEvent.text("root", "release plan", at: 1_700_000_000_000)
        let reply = threadReply("reply", to: root, body: "looks good https://example.test/plan", at: 1_700_000_001_000, sender: SearchStore.alice)

        // Act
        try await harness.receive([root, reply], in: Self.room)

        // Assert
        let stored = try #require(try await harness.record(reply))
        #expect(stored.threadRoot == root.id.rawValue)
        #expect(stored.kinds == SearchMessageKinds([.link, .thread, .own]))
        #expect(try await harness.record(root)?.kinds == SearchMessageKinds([]))
        #expect(try await harness.events(withField: .thread(root.id)) == [reply.id.rawValue])
        #expect(try await harness.events(withField: .kind(.own)) == [reply.id.rawValue])
        await harness.close()
    }

    /// Two messages of the same millisecond get two keys of that millisecond. Fails if the second overwrites the first.
    @Test func messagesOfOneMillisecondGetTwoKeys() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let first = TestEvent.text("same-ms-1", "alpha", at: 1_700_000_000_000)
        let second = TestEvent.text("same-ms-2", "beta", at: 1_700_000_000_000)

        // Act
        try await harness.receive([first, second], in: Self.room)

        // Assert
        let keys = try await harness.records().map(\.key)
        #expect(keys.count == 2)
        #expect(Set(keys.map { $0 >> 16 }) == [1_700_000_000_000])
        #expect(Set(keys).count == 2)
        await harness.close()
    }

    /// Once the search file holds a commit, the next store transaction deletes its outbox rows; rows of a commit the
    /// file does not hold stay. Fails if rows pile up or go before the file holds them.
    @Test func appliedOutboxRowsAreDeletedByTheNextCommit() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        try await harness.receive([TestEvent.text("a", "first", at: 1_700_000_000_000)], in: Self.room)
        let afterFirst = try await harness.outbox()

        // Act
        try await harness.store.store([TestEvent.text("b", "second", at: 1_700_000_001_000)], in: Self.room)
        let beforeSecondDrain = try await harness.outbox()

        // Assert
        #expect(afterFirst.count == 1)
        #expect(beforeSecondDrain.count == 1)
        #expect(beforeSecondDrain != afterFirst)
        #expect(try await harness.appliedCommit() > 0)
        await harness.close()
    }

    /// What a store commit wrote and no drain applied (the app ended between the two files' commits) is redone at the
    /// next open, exactly once: a third open redoes nothing. Fails if an outbox entry is redone twice (the deliberate
    /// mistake: the search file's applied commit not written) or never.
    @Test func outboxIsRedoneOnceAtTheNextOpen() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let root = harness.store.root
        let messages = (0..<3).map { TestEvent.text("unsent-\($0)", "pending word\($0)", at: 1_700_000_000_000 + Int64($0)) }
        try await harness.store.store(messages, in: Self.room)
        await harness.close()

        // Act
        let second = try await SearchFileHarness.open(root: root)
        let afterSecond = try await second.records()
        await second.close()
        let third = try await SearchFileHarness.open(root: root)

        // Assert
        #expect(second.recovered.redone == 3)
        #expect(second.recovered.written == 3)
        #expect(afterSecond.map(\.event) == messages.map(\.id.rawValue))
        #expect(third.recovered.redone == 0)
        #expect(third.recovered.written == 0)
        #expect(try await third.records().count == 3)
        await third.close()
    }
}
