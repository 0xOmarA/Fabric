import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Ignored users in the thread summaries and poll tallies (DC 9.9 "Ignored users"; spec "Ignoring users": clients
/// de-aggregate child events of ignored users, and a server's aggregation already leaves them out): read time leaves
/// their replies and votes out, the stored aggregates never change, and unignoring shows them again.
@Suite(.scratchDirectory)
struct IgnoredAggregateTests {
    /// The timeline has the storage identity from its window read. Both routes must resolve the same
    /// edit, replies, room assignment and reactions, including ignored senders.
    @Test func alreadyLocatedRowsReadTheSameRelations() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("located")
        try await fixture.store([
            .message("root", "topic", timestamp: 100),
            .edit("edit", of: "root", "revised", timestamp: 200),
            .reaction("applause", to: "root", key: "👏", sender: RelationsFixture.alice),
            .reaction("hidden", to: "root", key: "👏", sender: RelationsFixture.carol),
            .threadReply("reply", root: "root", "first", sender: RelationsFixture.bob),
            .threadReply("ignored", root: "root", "second", sender: RelationsFixture.carol),
        ], in: room)
        try await IgnoredUserRows.ignore(RelationsFixture.carol, writer: fixture.writer)

        // Act
        let equal = try await fixture.read { snapshot throws(StoreFailure) in
            for key in ["root", "reply", "ignored", "applause", "edit"] {
                let id = EventID.make(key)
                guard case .interned(let row) = try snapshot.lookup(id),
                    try RelationsRead.effectiveContent(of: id, in: snapshot) == RelationsRead.effectiveContent(of: row.nid, in: snapshot),
                    try RelationsRead.threadAssignment(of: id, in: snapshot) == RelationsRead.threadAssignment(of: row.nid, in: snapshot),
                    try RelationsRead.threadSummary(of: id, in: snapshot) == RelationsRead.threadSummary(of: row.nid, in: snapshot),
                    try RelationsRead.reactions(on: id, in: snapshot) == RelationsRead.reactions(on: row.nid, in: snapshot)
                else { return false }
            }
            return true
        }

        // Assert
        #expect(equal)
    }

    /// While carol is ignored her reply leaves the thread's count, and the latest reply (with the activity the thread
    /// list orders by) moves back to bob's newest shown reply; unignoring her restores both, and the stored summaries
    /// never differ from a rebuild.
    @Test func ignoredSenderRepliesLeaveThreadSummaryUntilUnignored() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("ignored-thread")
        try await fixture.store([.message("root", "topic", sender: RelationsFixture.alice)], in: room)
        try await fixture.store([.threadReply("reply-bob", root: "root", "first", sender: RelationsFixture.bob)], in: room)
        try await fixture.store([.threadReply("reply-carol", root: "root", "second", sender: RelationsFixture.carol)], in: room)
        try await fixture.place([EventID.make("reply-bob"), EventID.make("reply-carol")], in: room, from: 10)

        // Act
        try await IgnoredUserRows.ignore(RelationsFixture.carol, writer: fixture.writer)
        let ignored = try await Self.summary(of: "root", in: fixture)
        try await IgnoredUserRows.unignore(RelationsFixture.carol, writer: fixture.writer)
        let restored = try await Self.summary(of: "root", in: fixture)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(ignored?.replies == .exact(1))
        #expect(ignored?.knownReplies == 1)
        #expect(ignored?.latest == EventID.make("reply-bob"))
        #expect(restored?.replies == .exact(2))
        #expect(restored?.latest == EventID.make("reply-carol"))
        #expect((ignored?.activityCommit ?? .max) < (restored?.activityCommit ?? .min))
        #expect(audit.mismatches == [])
    }

    /// The first screen uses room order rather than insertion order, taking the newest visible replies up to the budget.
    @Test func replyPreviewUsesRoomOrderAndSkipsIgnoredSenders() async throws {
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("preview")
        let root = EventID.make("root")
        try await fixture.store([.message("root", "topic", sender: RelationsFixture.alice)], in: room)
        for id in ["first", "last", "middle", "hidden"] {
            let sender = id == "hidden" ? RelationsFixture.carol : RelationsFixture.bob
            try await fixture.store([.threadReply(id, root: "root", id, sender: sender)], in: room)
        }
        let order = ["first", "middle", "hidden", "last"].map { EventID.make($0) }
        try await fixture.place(order, in: room, from: 10)
        try await IgnoredUserRows.ignore(RelationsFixture.carol, writer: fixture.writer)
        let replies = try await fixture.read { snapshot throws(StoreFailure) -> [EventId] in
            guard case .summary(let summary) = try RelationsRead.threadSummary(of: root, in: snapshot) else { return [] }
            return try RelationsRead.previewReplies(of: root, summary: summary, limit: 2, in: snapshot)
        }
        #expect(replies == [EventID.make("middle"), EventID.make("last")])
    }

    /// A thread whose every reply an ignored user sent has no shown reply.
    @Test func threadWithOnlyIgnoredRepliesReadsNoReplies() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("ignored-only")
        try await fixture.store(
            [
                .message("root", "topic", sender: RelationsFixture.alice),
                .threadReply("reply-carol", root: "root", "only carol", sender: RelationsFixture.carol),
            ], in: room)

        // Act
        try await IgnoredUserRows.ignore(RelationsFixture.carol, writer: fixture.writer)
        let read = try await fixture.read { snapshot throws(StoreFailure) in try RelationsRead.threadSummary(of: EventID.make("root"), in: snapshot) }

        // Assert
        #expect(read == .noReplies)
    }

    /// The server's bundled `m.thread.count` already leaves ignored users out, so it is compared with the shown count:
    /// two replies stored, one of them carol's, against the server's two read "at least 2" while she is ignored.
    @Test func serverCountIsComparedWithShownCount() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("server-count")
        let bobReply = TestEvent.threadReply("reply-bob", root: "root", "from bob", sender: RelationsFixture.bob)
        let bundle: JSONValue = [
            "m.relations": ["m.thread": ["latest_event": try JSONDocument.parse(bobReply.raw).root.value(), "count": 2, "current_user_participated": false]]
        ]
        try await fixture.store(
            [
                TestEvent("root", content: ["msgtype": "m.text", "body": "root"], unsigned: bundle), bobReply,
                .threadReply("reply-carol", root: "root", "from carol", sender: RelationsFixture.carol, timestamp: 2_000),
            ], in: room)
        let shownAll = try await Self.summary(of: "root", in: fixture)

        // Act
        try await IgnoredUserRows.ignore(RelationsFixture.carol, writer: fixture.writer)
        let shownWithout = try await Self.summary(of: "root", in: fixture)

        // Assert
        #expect(shownAll?.replies == .exact(2))
        #expect(shownWithout?.replies == .approximate(atLeast: 2))
        #expect(shownWithout?.knownReplies == 1)
    }

    /// While carol and bob are ignored carol's vote leaves the tally, but bob's stays, since he started the poll (his end
    /// event must keep ending it); unignoring them counts carol's vote again.
    @Test func ignoredVotersLeaveTheTallyUntilUnignored() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("ignored-poll")
        let poll = EventID.make("poll")
        let reference: JSONValue = ["rel_type": "m.reference", "event_id": .string(poll.rawValue)]
        try await fixture.store(
            [
                TestEvent(
                    "poll", type: "m.poll.start", sender: RelationsFixture.bob, timestamp: 10,
                    content: [
                        "m.poll": [
                            "kind": "m.disclosed", "max_selections": 1, "question": ["m.text": [["body": "Lunch?"]]],
                            "answers": [["m.id": "a", "m.text": [["body": "Soup"]]], ["m.id": "b", "m.text": [["body": "Salad"]]]],
                        ]
                    ]),
                TestEvent(
                    "alice-vote", type: "m.poll.response", sender: RelationsFixture.alice, timestamp: 100,
                    content: ["m.relates_to": reference, "m.selections": ["a"]]),
                TestEvent(
                    "carol-vote", type: "m.poll.response", sender: RelationsFixture.carol, timestamp: 110,
                    content: ["m.relates_to": reference, "m.selections": ["b"]]),
                TestEvent(
                    "bob-vote", type: "m.poll.response", sender: RelationsFixture.bob, timestamp: 120,
                    content: ["m.relates_to": reference, "m.selections": ["b"]]),
            ], in: room)
        let fold = PollFold(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        try await IgnoredUserRows.ignore(RelationsFixture.carol, writer: fixture.writer)
        try await IgnoredUserRows.ignore(RelationsFixture.bob, writer: fixture.writer)
        let ignored = try await fixture.read { snapshot throws(StoreFailure) in try fold.tally(of: poll, in: snapshot) }
        try await IgnoredUserRows.unignore(RelationsFixture.carol, writer: fixture.writer)
        try await IgnoredUserRows.unignore(RelationsFixture.bob, writer: fixture.writer)
        let restored = try await fixture.read { snapshot throws(StoreFailure) in try fold.tally(of: poll, in: snapshot) }

        // Assert
        #expect(
            ignored
                == .tally(
                    PollTally(
                        answers: [
                            PollAnswerVotes(answerID: "a", voters: 1, people: [RelationsFixture.alice]),
                            PollAnswerVotes(answerID: "b", voters: 1, people: [RelationsFixture.bob]),
                        ], voters: 2, spoiled: 0,
                        undecrypted: 0, state: .open, ownVote: .voted(["a"]))))
        #expect(
            restored
                == .tally(
                    PollTally(
                        answers: [
                            PollAnswerVotes(answerID: "a", voters: 1, people: [RelationsFixture.alice]),
                            PollAnswerVotes(answerID: "b", voters: 2, people: [RelationsFixture.bob, RelationsFixture.carol]),
                        ], voters: 3, spoiled: 0,
                        undecrypted: 0, state: .open, ownVote: .voted(["a"]))))
    }

    /// The summary of the thread of `root`, `nil` without replies.
    static func summary(of root: String, in fixture: RelationsFixture) async throws -> ThreadSummary? {
        let read = try await fixture.read { snapshot throws(StoreFailure) in try RelationsRead.threadSummary(of: EventID.make(root), in: snapshot) }
        guard case .summary(let summary) = read else {
            return nil
        }
        return summary
    }
}
