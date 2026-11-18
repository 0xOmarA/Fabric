import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Testing

/// The live path over the search yardstick's generated corpus (`FabricTestSearchQuality`): every message, its edit and
/// its deletion stored as the sync stores them, in two orders, and the search file compared with the corpus's own truth
/// and with FTS5's vocabulary, so a token left behind anywhere, a record of a deleted message or a missing message
/// fails.
@Suite(.scratchDirectory)
struct SearchFileCorpusTests {
    /// Messages taken from the corpus: enough to hold edits, deletions and threads, few enough for a test of seconds.
    static let messageCount = 1_200
    /// After every corpus message, so no key is clamped.
    static let receiveLimit = ServerInstant(milliseconds: 1_900_000_000_000)

    /// Originals first, then every edit, then every deletion, each step in transactions of 100 as a page of history
    /// would arrive. Fails if an edit leaves its old tokens, a deletion leaves its record or tokens, or a message is
    /// missing or holds other text than the corpus says.
    @Test func editsAndDeletionsAfterTheirMessages() async throws {
        // Arrange
        let corpus = try CorpusGenerator.make(messageCount: Self.messageCount)
        let plan = CorpusEvents(corpus)
        let harness = try await SearchFileHarness.make(receiveLimit: Self.receiveLimit)

        // Act
        for (room, events) in plan.originalsByRoom {
            try await harness.store.store(events, in: room, perTransaction: 100)
        }
        for edit in plan.edits {
            try await harness.store.edit(edit.original, with: edit.edit, in: edit.room)
        }
        for deletion in plan.deletions {
            try await harness.store.redact(deletion.event, in: deletion.room)
        }
        try await harness.drain()

        // Assert
        try await Self.expectIndexMatchesCorpus(harness, plan: plan)
        await harness.close()
    }

    /// The same messages with every second edit stored before its original (the original arrives already edited), the
    /// deletions applied before the remaining edits, and each original delivered twice; drains between steps. Fails as
    /// the test above, and if the order of arrival changes what is found.
    @Test func editsBeforeOriginalsAndDeletionsBeforeEdits() async throws {
        // Arrange
        let corpus = try CorpusGenerator.make(messageCount: Self.messageCount)
        let plan = CorpusEvents(corpus)
        let harness = try await SearchFileHarness.make(receiveLimit: Self.receiveLimit)
        let early = plan.edits.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        let earlyOriginals = Set(early.map(\.original.id))
        let late = plan.edits.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)

        // Act
        for edit in early {
            try await harness.store.store([edit.edit], in: edit.room)
        }
        try await harness.drain()
        for (room, events) in plan.originalsByRoom {
            try await harness.store.store(events.filter { !earlyOriginals.contains($0.id) }, in: room, perTransaction: 100)
            try await harness.drain()
        }
        for edit in early {
            try await harness.receiveOriginal(edit.original, editedBy: edit.edit, in: edit.room)
        }
        try await harness.drain()
        for deletion in plan.deletions {
            try await harness.store.redact(deletion.event, in: deletion.room)
        }
        try await harness.drain()
        for edit in late {
            try await harness.store.edit(edit.original, with: edit.edit, in: edit.room)
        }
        for (room, events) in plan.originalsByRoom {
            try await harness.redeliver(events, in: room)
        }
        try await harness.drain()

        // Assert
        try await Self.expectIndexMatchesCorpus(harness, plan: plan)
        await harness.close()
    }

    /// The search file holds exactly the corpus's messages that are not deleted, each with its current text, the
    /// tokens of that text and nothing else, and no FTS5 row without a record; no word that an edit or a deletion took
    /// away finds its message.
    static func expectIndexMatchesCorpus(_ harness: SearchFileHarness, plan: CorpusEvents) async throws {
        let records = try await harness.records()
        let dump = try await harness.indexDump()
        let byEvent = Dictionary(uniqueKeysWithValues: records.map { ($0.event, $0) })
        #expect(Set(records.map(\.event)) == Set(plan.expectedText.keys))
        var wrongText: [String] = []
        var wrongTokens: [String] = []
        for record in records {
            if plan.expectedText[record.event] != record.text {
                wrongText.append(record.event)
            }
            let expected = Set(harness.analyzer.document(UserText(record.text)).map(\.stored))
            if dump[record.key]?["t"] ?? [] != expected {
                wrongTokens.append(record.event)
            }
        }
        let orphans = Set(dump.keys).subtracting(records.map(\.key))
        var foundByRemovedWord: [String] = []
        for (event, words) in plan.removedWords {
            guard let key = byEvent[event]?.key else {
                continue
            }
            for word in words where dump[key]?["t"]?.contains(word) == true {
                foundByRemovedWord.append("\(event): \(word)")
            }
        }
        #expect(wrongText.isEmpty, "records with another text than the corpus's: \(wrongText.prefix(5))")
        #expect(wrongTokens.isEmpty, "records whose index tokens are not their text's: \(wrongTokens.prefix(5))")
        #expect(orphans.isEmpty, "FTS5 rows without a record: \(orphans.prefix(5))")
        #expect(foundByRemovedWord.isEmpty, "messages found by a word taken away: \(foundByRemovedWord.prefix(5))")
        #expect(plan.edits.count > 5)
        #expect(plan.deletions.count > 5)
    }
}

/// The corpus as the events the sync would store: each message as `m.room.message` (a thread reply relating to its
/// root, a file as `m.file` with its name), each edit as an `m.replace` event, each deletion as a redaction of the
/// message's first text; with the truth the search file is checked against.
struct CorpusEvents {
    /// An edit to store.
    struct Edit {
        /// The original, as first sent.
        let original: TestEvent
        /// The edit.
        let edit: TestEvent
        /// Its room.
        let room: RoomId
    }

    /// A deletion to apply.
    struct Deletion {
        /// The message, as first sent.
        let event: TestEvent
        /// Its room.
        let room: RoomId
    }

    /// The originals per room, oldest first.
    let originalsByRoom: [(RoomId, [TestEvent])]
    /// The edits.
    let edits: [Edit]
    /// The deletions.
    let deletions: [Deletion]
    /// The text every message that is not deleted must have, by event ID.
    let expectedText: [String: String]
    /// For each edited or deleted message, the stored tokens of the words that only its earlier text had.
    let removedWords: [String: Set<String>]

    /// The events of `corpus`.
    init(_ corpus: Corpus) {
        let analyzer = WriterStandInAnalyzer()
        let ids = Dictionary(uniqueKeysWithValues: corpus.messages.enumerated().map { ($0.element.id, TestIDs.event("corpus-\($0.offset)")) })
        var byRoom: [RoomId: [TestEvent]] = [:]
        var roomOrder: [RoomId] = []
        var edits: [Edit] = []
        var deletions: [Deletion] = []
        var expectedText: [String: String] = [:]
        var removedWords: [String: Set<String>] = [:]
        for (index, message) in corpus.messages.enumerated() {
            let room = TestIDs.room("corpus-\(message.conversation.index)")
            let sender = message.sender.index == 0 ? SearchStore.alice : TestIDs.user("@person\(message.sender.index):fabric.test")
            let id = TestIDs.event("corpus-\(index)")
            let first: String
            switch message.history {
            case .original: first = message.text
            case .edited(let previous), .deleted(let previous): first = previous
            }
            let original = TestEvent(
                id: id, type: "m.room.message", sender: sender, timestamp: message.time,
                content: Self.content(body: first, files: message.attachments.map(\.name), threadRoot: message.threadRoot.flatMap { ids[$0] }))
            if byRoom[room] == nil {
                roomOrder.append(room)
            }
            byRoom[room, default: []].append(original)
            let firstTokens = Set(analyzer.document(UserText(first)).map(\.stored))
            switch message.history {
            case .original:
                expectedText[id.rawValue] = Self.indexedText(body: first, files: message.attachments.map(\.name))
            case .edited:
                let edit = TestEvent(
                    id: TestIDs.event("corpus-\(index)-edit"), type: "m.room.message", sender: sender, timestamp: message.time + 1,
                    content: [
                        "msgtype": "m.text", "body": .string("* \(message.text)"),
                        "m.new_content": ["msgtype": "m.text", "body": .string(message.text)],
                        "m.relates_to": ["rel_type": "m.replace", "event_id": .string(id.rawValue)],
                    ])
                edits.append(Edit(original: original, edit: edit, room: room))
                expectedText[id.rawValue] = message.text
                removedWords[id.rawValue] = firstTokens.subtracting(analyzer.document(UserText(message.text)).map(\.stored))
            case .deleted:
                deletions.append(Deletion(event: original, room: room))
                removedWords[id.rawValue] = firstTokens
            }
        }
        originalsByRoom = roomOrder.map { ($0, byRoom[$0] ?? []) }
        self.edits = edits
        self.deletions = deletions
        self.expectedText = expectedText
        self.removedWords = removedWords.filter { !$0.value.isEmpty }
    }

    /// A message's content: text, or a file named by its first file when it carries one, in its thread if any.
    static func content(body: String, files: [String], threadRoot: EventId?) -> JSONValue {
        var members: [JSONObject.Member] = []
        if let file = files.first {
            members += [.init(key: "msgtype", value: "m.file"), .init(key: "body", value: .string(body.isEmpty ? file : body)),
                        .init(key: "filename", value: .string(file)), .init(key: "url", value: "mxc://fabric.test/file")]
        } else {
            members += [.init(key: "msgtype", value: "m.text"), .init(key: "body", value: .string(body))]
        }
        if let threadRoot {
            members.append(.init(key: "m.relates_to", value: ["rel_type": "m.thread", "event_id": .string(threadRoot.rawValue)]))
        }
        return .object(JSONObject(members: members))
    }

    /// The text the classifier extracts from such a content: the body, then the file name when it differs.
    static func indexedText(body: String, files: [String]) -> String {
        guard let file = files.first else {
            return body
        }
        let shown = body.isEmpty ? file : body
        return shown == file ? shown : shown + "\n" + file
    }
}
