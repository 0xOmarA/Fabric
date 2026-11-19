import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Reaction aggregates (DC 8.4, 8.9; spec event_annotations.md).
///
/// Expected counts come from the spec's counting rules applied by hand to the scenario; the third-party
/// variant with nio and tuwunel is `RelationsInteropTests.reactionCountsMatchTuwunelRelations`.
@Suite(.scratchDirectory)
struct ReactionAggregateTests {
    /// Keys with and without a variation selector group into one count, a sender's duplicates count once, a
    /// redaction applied in a later commit removes its reaction, and reactions whose redaction arrived first
    /// (in an earlier commit or earlier in the same commit) are stored redacted and never count.
    @Test func variationSelectorAndDelayedRedactionCounts() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("reactions")
        try await fixture.store(
            [
                .message("target", "react to me"),
                .reaction("thumb-alice", to: "target", key: "👍", sender: RelationsFixture.alice),
                .reaction("thumb-carol", to: "target", key: "👍\u{FE0F}", sender: RelationsFixture.carol),
                .reaction("thumb-bob", to: "target", key: "👍", sender: RelationsFixture.bob),
                .reaction("thumb-carol-again", to: "target", key: "👍", sender: RelationsFixture.carol),
                .redaction("early-redaction", of: "party-carol"),
            ], in: room)
        try await fixture.store(
            [
                .reaction("heart-bob", to: "target", key: "❤\u{FE0F}", sender: RelationsFixture.bob),
                .reaction("heart-alice", to: "target", key: "❤", sender: RelationsFixture.alice),
                .reaction("party-carol", to: "target", key: "🎉", sender: RelationsFixture.carol),
                .redaction("same-batch-redaction", of: "wave-bob"),
                .reaction("wave-bob", to: "target", key: "👋", sender: RelationsFixture.bob),
            ], in: room)
        let before = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("target"), in: snapshot)
        }

        // Act
        try await fixture.store([.redaction("late-redaction", of: "thumb-bob")], in: room)
        let after = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("target"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(
            before == [
                ReactionGroup(key: "👍", groupKey: "👍", count: 3, own: .confirmed(EventID.make("thumb-alice"))),
                ReactionGroup(key: "❤\u{FE0F}", groupKey: "❤", count: 2, own: .confirmed(EventID.make("heart-alice"))),
            ])
        #expect(
            after == [
                ReactionGroup(key: "👍", groupKey: "👍", count: 2, own: .confirmed(EventID.make("thumb-alice"))),
                ReactionGroup(key: "❤\u{FE0F}", groupKey: "❤", count: 2, own: .confirmed(EventID.make("heart-alice"))),
            ])
        #expect(audit.mismatches == [])
    }

    /// DC 9.9 "Ignored users": while carol is ignored her annotations leave the counts at read time (a key only she
    /// used is not shown, and a key she sent first is shown as the first shown sender sent it); unignoring her shows
    /// them again, and the stored aggregates never differ from a rebuild.
    @Test func ignoredSenderAnnotationsLeaveCountsUntilUnignored() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("ignored-reactions")
        try await fixture.store(
            [
                .message("target", "react to me"),
                .reaction("thumb-carol", to: "target", key: "👍\u{FE0F}", sender: RelationsFixture.carol),
                .reaction("thumb-bob", to: "target", key: "👍", sender: RelationsFixture.bob),
                .reaction("thumb-carol-again", to: "target", key: "👍", sender: RelationsFixture.carol),
                .reaction("party-carol", to: "target", key: "🎉", sender: RelationsFixture.carol),
                .reaction("heart-alice", to: "target", key: "❤", sender: RelationsFixture.alice),
            ], in: room)

        // Act
        try await IgnoredUserRows.ignore(RelationsFixture.carol, writer: fixture.writer)
        let ignored = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("target"), in: snapshot)
        }
        try await IgnoredUserRows.unignore(RelationsFixture.carol, writer: fixture.writer)
        let restored = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("target"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(
            ignored == [
                ReactionGroup(key: "❤", groupKey: "❤", count: 1, own: .confirmed(EventID.make("heart-alice"))),
                ReactionGroup(key: "👍", groupKey: "👍", count: 1, own: .none),
            ])
        #expect(
            restored == [
                ReactionGroup(key: "❤", groupKey: "❤", count: 1, own: .confirmed(EventID.make("heart-alice"))),
                ReactionGroup(key: "🎉", groupKey: "🎉", count: 1, own: .none),
                ReactionGroup(key: "👍\u{FE0F}", groupKey: "👍", count: 2, own: .none),
            ])
        #expect(audit.mismatches == [])
    }

    /// A bundle cannot bring back what Fabric saw redacted: the target's bundled annotation counts are
    /// ignored, a re-delivered unredacted copy of a redacted reaction keeps the stored redacted row, and a
    /// thread reply taken from the root's bundle and later redacted leaves no summary although the bundle
    /// still claims nine replies (DC 8.9).
    @Test func bundledCountCannotResurrectRedactedReaction() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("bundles")
        let reply = TestEvent.threadReply("bundled-reply", root: "root", "in the thread", sender: RelationsFixture.carol)
        let replyJSON = try JSONDocument.parse(reply.raw).root.value()
        let bundle: JSONValue = [
            "m.relations": [
                "m.annotation": ["chunk": [["type": "m.reaction", "key": "👍", "count": 5]]],
                "m.thread": ["latest_event": replyJSON, "count": 9, "current_user_participated": false],
            ]
        ]
        let root = TestEvent("root", content: ["msgtype": "m.text", "body": "root"], unsigned: bundle)
        let reaction = TestEvent.reaction("thumb", to: "root", key: "👍", sender: RelationsFixture.bob)
        let served = try TimelineEvent(json: JSONDocument.parse(root.raw).root, room: .container(room))
        let relating = BundledRelatingEvents.of(served).events.compactMap { decoded -> EventId? in
            guard case .valid(let event, _) = decoded else { return nil }
            return event.eventId
        }
        try await fixture.store([root, reaction, reply], in: room)
        let withReply = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadSummary(of: EventID.make("root"), in: snapshot)
        }
        try await fixture.store([.redaction("redact-thumb", of: "thumb"), .redaction("redact-reply", of: "bundled-reply")], in: room)

        // Act
        try await fixture.store([root, reaction, reply], in: room)
        let reactions = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("root"), in: snapshot)
        }
        let summary = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadSummary(of: EventID.make("root"), in: snapshot)
        }
        let thumbRelation = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.relation(of: EventID.make("thumb"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(relating == [EventID.make("bundled-reply")])
        #expect(withReply.replies == .approximate(atLeast: 9))
        #expect(reactions == [])
        #expect(summary == .noReplies)
        if case .relation(let kept) = thumbRelation {
            #expect(kept.rawType == "m.annotation" && kept.validity == .redacted && kept.target == EventID.make("redact-thumb"))
        } else {
            Issue.record("the removed reaction kept no relation row: \(thumbRelation)")
        }
        #expect(audit.mismatches == [])
    }

    /// The user's outgoing reaction counts at once and is replaced by the real reaction in the transaction
    /// that stores it, so the count never doubles; a queued edit shows beside the confirmed content.
    @Test func outgoingReactionCountsOnceThroughReconciliation() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("outgoing")
        try await fixture.store(
            [.message("target", "hi"), .message("mine", "typo", sender: RelationsFixture.alice)], in: room)
        try await fixture.queueReaction("txn-thumb", key: "👍", to: EventID.make("target"), in: room)
        try await fixture.store([.reaction("thumb-bob", to: "target", key: "👍", sender: RelationsFixture.bob)], in: room)
        let provisional = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("target"), in: snapshot)
        }

        // Act
        try await fixture.unqueue(
            "txn-thumb", target: EventID.make("target"), in: room,
            alongside: [.reaction("thumb-alice", to: "target", key: "👍", sender: RelationsFixture.alice)])
        try await fixture.queueEdit("txn-edit", of: EventID.make("mine"), body: "fixed", in: room)
        let confirmed = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("target"), in: snapshot)
        }
        let queuedEdit = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.effectiveContent(of: EventID.make("mine"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(provisional == [ReactionGroup(key: "👍", groupKey: "👍", count: 2, own: .outgoing(try TransactionId("txn-thumb")))])
        #expect(confirmed == [ReactionGroup(key: "👍", groupKey: "👍", count: 2, own: .confirmed(EventID.make("thumb-alice")))])
        #expect(queuedEdit.queued == .queued(try TransactionId("txn-edit")))
        #expect(queuedEdit.edit == .unedited)
        #expect(audit.mismatches == [])
    }

    /// A valid annotation row stored under another room, naming a target, is stale (a valid annotation lies in
    /// its target's home) and counts for nothing: when a new reaction to the target commits, `apply` counts only
    /// the annotations of the target's room, as the whole-room rebuild does, and names the group by the real
    /// reaction's key although the stale row is older and sent another form of it; the audit finds nothing.
    @Test func applyIgnoresAStaleAnnotationRowOfAnotherRoom() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("applyStaleAnnotation")
        let elsewhere = RoomID.make("applyStaleAnnotationElsewhere")
        try await fixture.store([.message("apply-stale-target", "react to me")], in: room)
        try await fixture.store(
            [.reaction("apply-stale-annotation", to: "apply-stale-target", key: "👍\u{FE0F}", sender: RelationsFixture.carol)], in: elsewhere)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.revalidate(EventID.make("apply-stale-annotation"), txn: &txn)
        }

        // Act
        try await fixture.store([.reaction("apply-stale-real", to: "apply-stale-target", key: "👍", sender: RelationsFixture.bob)], in: room)
        let reactions = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("apply-stale-target"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(reactions == [ReactionGroup(key: "👍", groupKey: "👍", count: 1, own: .none)])
        #expect(audit.mismatches == [])
    }

    /// Aggregates whose values are right but whose stored home is another room are rewritten under the target's
    /// room by `apply` as soon as a commit touches the target, here with a reaction from another room that is
    /// invalid (`crossRoom`) and so leaves every count as it is: the values alone compare equal, so only the home
    /// check finds them. Afterwards the aggregate's one home is the target's room and the audit of both rooms
    /// finds nothing.
    @Test func applyMovesEqualAggregatesStoredUnderAStaleHome() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("applyHomeTarget")
        let elsewhere = RoomID.make("applyHomeElsewhere")
        try await fixture.store(
            [.message("apply-home-target", "react to me"), .reaction("apply-home-real", to: "apply-home-target", key: "👍", sender: RelationsFixture.bob)],
            in: room)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.moveAggregates(of: EventID.make("apply-home-target"), to: elsewhere, txn: &txn)
        }

        // Act
        try await fixture.store(
            [.reaction("apply-home-foreign", to: "apply-home-target", key: "👍", sender: RelationsFixture.carol)], in: elsewhere)
        let homes = try await fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(AggregateHomes.of, EventID.make("apply-home-target").rawValue)
        }
        let reactions = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("apply-home-target"), in: snapshot)
        }
        let foreign = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.relation(of: EventID.make("apply-home-foreign"), in: snapshot).validity
        }
        let audit = try await fixture.audit([room, elsewhere])

        // Assert
        #expect(homes == [room.rawValue])
        #expect(reactions == [ReactionGroup(key: "👍", groupKey: "👍", count: 1, own: .none)])
        #expect(foreign == .invalid(.crossRoom))
        #expect(audit.mismatches == [])
    }

    /// An annotation of an annotation or of an edit is ignored (spec "Event annotations").
    @Test func annotationOfAnAnnotationIsIgnored() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("nested")
        let events: [TestEvent] = [
            .message("target", "hi"),
            .reaction("thumb", to: "target", key: "👍", sender: RelationsFixture.bob),
            .reaction("thumb-on-thumb", to: "thumb", key: "👀", sender: RelationsFixture.carol),
            .edit("edit", of: "target", "hello", timestamp: 2_000),
            .reaction("thumb-on-edit", to: "edit", key: "👀", sender: RelationsFixture.carol),
        ]

        // Act
        try await fixture.store(events, in: room)
        let validities = try await fixture.read { snapshot throws(StoreFailure) in
            try ["thumb", "thumb-on-thumb", "thumb-on-edit"].map { name throws(StoreFailure) in
                try RelationsRead.relation(of: EventID.make(name), in: snapshot).validity
            }
        }
        let onThumb = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.reactions(on: EventID.make("thumb"), in: snapshot)
        }

        // Assert
        #expect(validities == [.valid, .invalid(.targetIsRelation), .invalid(.targetIsRelation)])
        #expect(onThumb == [])
    }
}

extension ThreadSummaryRead {
    /// The shown reply count, `nil` without replies.
    var replies: ThreadReplyCount? {
        switch self {
        case .summary(let summary): summary.replies
        case .noReplies: nil
        }
    }
}

extension EffectiveContentRead {
    /// The queued edit, `nil` when not computed.
    var queued: QueuedEdit? {
        switch self {
        case .computed(let content): content.queuedEdit
        case .notComputed: nil
        }
    }
}
