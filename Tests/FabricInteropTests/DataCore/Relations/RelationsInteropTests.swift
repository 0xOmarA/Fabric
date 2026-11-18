import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Differential tests of the relations index against tuwunel (DC 20.2: relation sets, thread membership
/// and the latest edit; bundles are labelled hints, so the bundled values are compared only where tuwunel
/// computes them from the same rule).
///
/// Events are sent as alice, bob and carol through an application service that stamps each `origin_server_ts` one
/// second after the previous one (the tests check tuwunel serves those stamps), read back from tuwunel exactly as
/// served, and ingested into a Fabric store; Fabric's answers are then compared with
/// tuwunel's own: the bundled `m.replace` of `/event` (tuwunel's newest valid replacement), the
/// `/relations` sets, and the bundled `m.thread` summary.
@Suite(.scratchDirectory) struct RelationsInteropTests {
    /// After each phase (two edits and a foreign edit, a newer edit, the redaction of that edit), Fabric's
    /// winning edit is the replacement tuwunel bundles, and the redaction reverts both to the previous edit.
    @Test func editSelectionMatchesTuwunelBundledReplacement() async throws {
        try await TuwunelInstance.withInstance(try RelationsInteropScenario.variant()) { instance in
            // Arrange
            let scenario = try await RelationsInteropScenario.start(instance: instance)
            let store = try await RelationsInteropStore.make(ownUser: scenario.alice.userID)
            var feed = ServedEventFeed()
            let original = try await scenario.send("m.room.message", ["msgtype": "m.text", "body": "original"], as: scenario.alice)
            func edit(_ body: String) -> JSONValue {
                [
                    "msgtype": "m.text", "body": .string("* \(body)"), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
                    "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)],
                ]
            }
            _ = try await scenario.send("m.room.message", edit("one"), as: scenario.alice)
            _ = try await scenario.send("m.room.message", edit("two"), as: scenario.alice)
            _ = try await scenario.send("m.room.message", edit("not mine"), as: scenario.bob)
            var phases: [EditComparison] = []

            // Act
            try await feed.deliver(try await scenario.timeline(), to: store, room: scenario.room)
            phases.append(try await EditComparison.take(original, scenario: scenario, store: store))
            let latest = try await scenario.send("m.room.message", edit("three"), as: scenario.alice)
            try await feed.deliver(try await scenario.timeline(), to: store, room: scenario.room)
            phases.append(try await EditComparison.take(original, scenario: scenario, store: store))
            _ = try await scenario.redact(latest, as: scenario.alice)
            try await feed.deliver(try await scenario.timeline(), to: store, room: scenario.room)
            phases.append(try await EditComparison.take(original, scenario: scenario, store: store))
            let audit = try await store.audit(scenario.room)
            await scenario.nio.stop()

            // Assert
            #expect(try await scenario.servedStampsOfSentEvents() == scenario.stamps.all)
            #expect(phases.count == 3)
            #expect(phases.allSatisfy { $0.tuwunel != nil })
            #expect(phases.map(\.fabric) == phases.map { $0.tuwunel.map(EditState.edited) })
            #expect(phases[1].tuwunel == latest)
            #expect(phases[2].tuwunel == phases[0].tuwunel)
            #expect(audit.mismatches == [])
        }
    }

    /// Fabric's reaction counts equal tuwunel's annotation set grouped by key without variation selectors in
    /// NFC, distinct senders per key: a key sent with and without U+FE0F counts once per sender, a reaction
    /// redacted later stops counting, and an unredacted copy of a reaction delivered after its redaction is
    /// stored redacted and never counts.
    @Test func reactionCountsMatchTuwunelRelations() async throws {
        try await TuwunelInstance.withInstance(try RelationsInteropScenario.variant()) { instance in
            // Arrange
            let scenario = try await RelationsInteropScenario.start(instance: instance)
            let store = try await RelationsInteropStore.make(ownUser: scenario.alice.userID)
            var feed = ServedEventFeed()
            let target = try await scenario.send("m.room.message", ["msgtype": "m.text", "body": "react"], as: scenario.alice)
            func react(_ key: String, as account: TestAccount) async throws -> EventId {
                try await scenario.send(
                    "m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": .string(key)]], as: account)
            }
            _ = try await react("👍", as: scenario.alice)
            _ = try await react("👍\u{FE0F}", as: scenario.bob)
            _ = try await react("👍", as: scenario.carol)
            _ = try await react("👍\u{FE0F}", as: scenario.carol)
            _ = try await react("❤\u{FE0F}", as: scenario.bob)
            _ = try await react("❤", as: scenario.alice)
            let party = try await react("🎉", as: scenario.carol)
            let rocket = try await react("🚀", as: scenario.bob)
            let unredactedRocket = try await scenario.event(rocket)
            let early = try await scenario.timeline()
            try await feed.deliver(
                try early.root.member("chunk").elements().filter { (try? $0.decode(EventId.self, at: "event_id")) != rocket }, to: store,
                room: scenario.room)

            // Act
            _ = try await scenario.redact(party, as: scenario.carol)
            let rocketRedaction = try await scenario.redact(rocket, as: scenario.bob)
            let served = try await scenario.timeline()
            let redactionViews = try served.root.member("chunk").elements().filter { view in
                (try? view.decode(EventId.self, at: "event_id")) == rocketRedaction
            }
            try await feed.deliver(redactionViews, to: store, room: scenario.room)
            try await feed.deliver([unredactedRocket.root], to: store, room: scenario.room)
            try await feed.deliver(served, to: store, room: scenario.room)
            let rocketRelation = try await store.read { snapshot throws(StoreFailure) in try RelationsRead.relation(of: rocket, in: snapshot) }
            let fabric = try await store.read { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: target, in: snapshot) }
            let annotations = try await scenario.relations(of: target, type: "m.annotation")
            var expected: [String: Set<String>] = [:]
            for annotation in annotations {
                let document = try await scenario.event(annotation)
                let key = try document.root.member("content").member("m.relates_to").decode(String.self, at: "key")
                expected[ReactionKeyRule.group(key), default: []].insert(try document.root.decode(String.self, at: "sender"))
            }
            let audit = try await store.audit(scenario.room)
            await scenario.nio.stop()

            // Assert
            #expect(try await scenario.servedStampsOfSentEvents() == scenario.stamps.all)
            #expect(annotations.count == 6)
            #expect(Dictionary(uniqueKeysWithValues: fabric.map { ($0.groupKey, $0.count) }) == expected.mapValues { Int64($0.count) })
            #expect(expected["👍"]?.count == 3)
            #expect(
                { if case .relation(let removed) = rocketRelation { removed.rawType == "m.annotation" && removed.validity == .redacted } else { false } }(),
                "the removed rocket keeps only that it was an annotation, counted nowhere: \(rocketRelation)")
            #expect(audit.mismatches == [])
        }
    }

    /// Fabric's thread membership equals tuwunel's `/relations` thread set, a reaction and an edit of a
    /// reply join the reply's thread, and the thread summary's count and latest reply equal the `m.thread`
    /// aggregation tuwunel bundles in the root.
    @Test func threadMembershipMatchesTuwunelRelations() async throws {
        try await TuwunelInstance.withInstance(try RelationsInteropScenario.variant()) { instance in
            // Arrange
            let scenario = try await RelationsInteropScenario.start(instance: instance)
            let store = try await RelationsInteropStore.make(ownUser: scenario.alice.userID)
            var feed = ServedEventFeed()
            let root = try await scenario.send("m.room.message", ["msgtype": "m.text", "body": "root"], as: scenario.alice)
            func reply(_ body: String, as account: TestAccount) async throws -> EventId {
                try await scenario.send(
                    "m.room.message",
                    ["msgtype": "m.text", "body": .string(body), "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue)]],
                    as: account)
            }
            let first = try await reply("first", as: scenario.bob)
            _ = try await reply("second", as: scenario.carol)
            _ = try await reply("third", as: scenario.alice)
            let reaction = try await scenario.send(
                "m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(first.rawValue), "key": "👍"]], as: scenario.carol)
            let edit = try await scenario.send(
                "m.room.message",
                [
                    "msgtype": "m.text", "body": "* first!", "m.new_content": ["msgtype": "m.text", "body": "first!"],
                    "m.relates_to": ["rel_type": "m.replace", "event_id": .string(first.rawValue)],
                ], as: scenario.bob)
            let served = try await scenario.timeline()

            // Act
            for view in try served.root.member("chunk").elements() {
                try await feed.deliver([view], to: store, room: scenario.room)
            }
            let ids = try served.root.member("chunk").elements().map { try $0.decode(EventId.self, at: "event_id") }
            let fabric = try await store.read { snapshot throws(StoreFailure) in
                try ids.map { id throws(StoreFailure) in ThreadMember(id: id, assignment: try RelationsRead.threadAssignment(of: id, in: snapshot)) }
            }
            let summary = try await store.read { snapshot throws(StoreFailure) in try RelationsRead.threadSummary(of: root, in: snapshot) }
            let threadSet = try await scenario.relations(of: root, type: "m.thread")
            let bundled = try await scenario.event(root).root.member("unsigned").member("m.relations").member("m.thread")
            let audit = try await store.audit(scenario.room)
            await scenario.nio.stop()

            // Assert
            #expect(try await scenario.servedStampsOfSentEvents() == scenario.stamps.all)
            let inThread = Set(fabric.filter { $0.assignment == .thread(root: root) }.map(\.id))
            #expect(threadSet.count == 3)
            #expect(inThread == Set(threadSet).union([reaction, edit]))
            #expect(summary.knownReplies == (try bundled.decode(Int64.self, at: "count")))
            #expect(summary.latestReply == (try bundled.member("latest_event").decode(EventId.self, at: "event_id")))
            #expect(audit.mismatches == [])
        }
    }
}

/// Fabric's and tuwunel's latest edit of an original at one moment.
private struct EditComparison: Sendable {
    /// Fabric's effective edit.
    let fabric: EditState?
    /// The replacement tuwunel bundles in the original, when it bundles one.
    let tuwunel: EventId?

    /// Reads both sides now.
    static func take(_ original: EventId, scenario: RelationsInteropScenario, store: RelationsInteropStore) async throws -> EditComparison {
        let read = try await store.read { snapshot throws(StoreFailure) in try RelationsRead.effectiveContent(of: original, in: snapshot) }
        let served = try await scenario.event(original)
        let bundled = served.root["unsigned"]?["m.relations"]?["m.replace"].flatMap { try? $0.decode(EventId.self, at: "event_id") }
        let fabric: EditState? =
            switch read {
            case .computed(let content): content.edit
            case .notComputed: nil
            }
        return EditComparison(fabric: fabric, tuwunel: bundled)
    }
}

/// One served event with Fabric's thread assignment.
private struct ThreadMember: Sendable {
    /// The event.
    let id: EventId
    /// Its assignment.
    let assignment: ThreadAssignmentRead
}

/// The grouping rule of DC 8.4 restated for the oracle: variation selectors removed, then NFC.
private enum ReactionKeyRule {
    /// The grouping key of `key`.
    static func group(_ key: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: key.unicodeScalars.filter { !(0xFE00...0xFE0F).contains($0.value) && !(0xE0100...0xE01EF).contains($0.value) })
        return String(scalars).precomposedStringWithCanonicalMapping
    }
}

extension ThreadSummaryRead {
    /// The known reply count, zero without replies.
    fileprivate var knownReplies: Int64 {
        switch self {
        case .summary(let summary): summary.knownReplies
        case .noReplies: 0
        }
    }

    /// The latest reply, `nil` without replies.
    fileprivate var latestReply: EventId? {
        switch self {
        case .summary(let summary): summary.latest
        case .noReplies: nil
        }
    }
}
