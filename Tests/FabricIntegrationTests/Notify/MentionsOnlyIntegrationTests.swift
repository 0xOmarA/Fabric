import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricPush
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S25's comparison with tuwunel (C4): with "mentions and keywords only", set for group rooms or as each room's own
/// rule, the ledger's decisions on the events the sync engine decrypts in an encrypted room equal tuwunel's on the same
/// clear events in an unencrypted twin room with the same members, power levels and rules (PN 1.6, 1.12), under
/// tuwunel's served default rules, which the test holds equal to the spec's current defaults.
@Suite(.serialized, .scratchDirectory)
struct MentionsOnlyIntegrationTests {
    /// One message of the scenario.
    struct MentionCase: Sendable {
        /// What it exercises.
        let label: String
        /// Whether Bob (power 100) sends it; Carol (power 0) sends the others.
        let fromBob: Bool
        /// Its content.
        let content: JSONValue
    }

    /// Plain text, an intentional mention, a keyword, `@room` from a moderator and from a member, each with
    /// `m.mentions` as Element sends it.
    static func cases(alice: UserId) -> [MentionCase] {
        [
            MentionCase(label: "plain", fromBob: false, content: ["msgtype": "m.text", "body": "hello there", "m.mentions": [:]]),
            MentionCase(
                label: "mention", fromBob: false,
                content: ["msgtype": "m.text", "body": "Alice, look", "m.mentions": ["user_ids": [.string(alice.rawValue)]]]),
            MentionCase(label: "keyword", fromBob: false, content: ["msgtype": "m.text", "body": "let them eat cake", "m.mentions": [:]]),
            MentionCase(label: "moderator room", fromBob: true, content: ["msgtype": "m.text", "body": "@room meeting now", "m.mentions": ["room": true]]),
            MentionCase(label: "member room", fromBob: false, content: ["msgtype": "m.text", "body": "@room hi all", "m.mentions": ["room": true]]),
        ]
    }

    /// Where "mentions and keywords only" is set.
    enum MentionsOnlyScope: String, Sendable, CaseIterable, CustomTestStringConvertible {
        /// The group-rooms setting: `.m.rule.message` and `.m.rule.encrypted` disabled.
        case groupRooms
        /// Each room's own rule without actions, as Element writes a room set to mentions and keywords.
        case roomRule

        /// The setting's edits for the two rooms.
        func edits(rooms: [RoomId], rules: PushRuleset) -> [SharedDocumentEdit] {
            switch self {
            case .groupRooms: NotificationSettingsEditor.edits(for: .groupRooms(.mentionsAndKeywordsOnly), rules: rules)
            case .roomRule: rooms.flatMap { NotificationSettingsEditor.edits(for: .room($0, .mentionsAndKeywords), rules: rules) }
            }
        }

        /// The name in test results.
        var testDescription: String {
            rawValue
        }
    }

    /// The predefined rules (`.m.rule.` IDs) of each kind of `ruleset`, in its order, each as its canonical JSON; a
    /// rule that does not decode is kept, so a malformed predefined rule can never go unseen.
    static func predefined(in ruleset: PushRulesetDefinition) throws -> [[String]] {
        try PushRuleKind.evaluationOrder.map { kind in
            try canonical(
                ruleset.rules(of: kind).filter { rule in
                    switch rule {
                    case .valid(let definition, _): definition.ruleId.rawValue.hasPrefix(".m.rule.")
                    case .unrecognized, .malformed: true
                    }
                })
        }
    }

    /// The spec's current default rules of each kind for `user`, in spec order, each as its canonical JSON.
    static func specDefaults(for user: UserId) throws -> [[String]] {
        try PushRuleKind.evaluationOrder.map { try canonical(SpecDefaultRules.definitions(of: $0, for: user)) }
    }

    /// The canonical JSON of each rule's bytes, so the server's formatting and member order do not count.
    static func canonical(_ rules: [Decoded<PushRuleDefinition>]) throws -> [String] {
        try rules.map { String(decoding: try CanonicalJSON.encode(try $0.raw.document().root.value()), as: UTF8.self) }
    }

    /// Alice's push rules are tuwunel's served defaults, whose predefined rules are exactly the spec's current
    /// defaults (v1.19's override and underride rules, in spec order, with no content rule: the deprecated
    /// `.m.rule.contains_display_name`, `.m.rule.contains_user_name` and `.m.rule.roomnotif` are not served at all), so
    /// tuwunel's decisions here are the spec defaults' decisions. Alice chooses mentions and keywords only in `scope`
    /// and adds the keyword "cake" (both through `NotificationSettingsEditor`); once Alice's device has their device
    /// lists, as a running account queries them after the joins, Bob and Carol send the five messages into an
    /// encrypted room and its plaintext twin (a message from a sender whose list is still being queried waits for it,
    /// PN 1.7.6). The ledger notifies for the mention, the keyword and the moderator's `@room` only, and every
    /// decision equals tuwunel's on the twin.
    @Test(arguments: MentionsOnlyScope.allCases)
    func mentionsOnlyEncryptedRoomMatchesTuwunelOnThePlaintextTwin(scope: MentionsOnlyScope) async throws {
        try await LedgerEngine.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let carol = try await fixture.peer("carol")
            let owner = try await LedgerEngine.acquire(fixture)
            try await owner.publishDeviceKeys()
            let encrypted = try await bob.createRoom(name: "encrypted", encryption: .encrypted, invite: [fixture.alice, carol.account.userID])
            let twin = try await bob.createRoom(name: "twin", encryption: .plain, invite: [fixture.alice, carol.account.userID])
            let served = try await LedgerEngine.ruleset(fixture)
            let rules = PushRuleset(served, ownUserId: fixture.alice)
            let edits =
                scope.edits(rooms: [encrypted, twin], rules: rules) + NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: rules)
            try await LedgerEngine.apply(edits, fixture)
            for room in [encrypted, twin] {
                try await fixture.join(room)
                try await carol.join(room)
            }
            try await bob.syncOnce()
            try await carol.syncOnce()
            try await owner.syncOnce { snapshot throws(StoreFailure) in
                let first = try EngineProbes.ownMembership(of: encrypted, snapshot)
                let second = try EngineProbes.ownMembership(of: twin, snapshot)
                return first == 1 && second == 1
            }
            try await owner.settleIntents(prefix: "e2ee.queryKeys")
            let cases = Self.cases(alice: fixture.alice)
            var encryptedEvents: [EventId] = []
            var twinEvents: [EventId] = []
            for item in cases {
                let sender = item.fromBob ? bob : carol
                encryptedEvents.append(try await sender.sendEvent("m.room.message", item.content, to: encrypted))
                twinEvents.append(try await sender.sendEvent("m.room.message", item.content, to: twin))
            }
            let lastTwin = try #require(twinEvents.last)
            let sent = encryptedEvents

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in
                guard try EngineProbes.placed(lastTwin, in: twin, snapshot) else {
                    return false
                }
                for event in sent {
                    guard try EngineProbes.decryptedBody(event, snapshot) != nil,
                        let state = try LedgerEngine.candidate(event, in: encrypted, snapshot), state != .awaitingDecryption
                    else {
                        return false
                    }
                }
                return true
            }
            let states = try await owner.read { snapshot throws(StoreFailure) in
                try sent.map { event throws(StoreFailure) in try LedgerEngine.candidate(event, in: encrypted, snapshot) }
            }
            let notified = try await LedgerEngine.notified(fixture)
            await bob.stop()
            await carol.stop()

            // Assert
            let fabric = Dictionary(uniqueKeysWithValues: zip(cases.map(\.label), states.map { $0?.isVisible ?? false }))
            let tuwunel = Dictionary(uniqueKeysWithValues: zip(cases.map(\.label), twinEvents.map { notified.contains($0.rawValue) }))
            #expect(try Self.predefined(in: served) == Self.specDefaults(for: fixture.alice))
            #expect(edits.count == 3)
            #expect(fabric == tuwunel, "\(states)")
            #expect(fabric == ["plain": false, "mention": true, "keyword": true, "moderator room": true, "member room": false])
            #expect(encryptedEvents.allSatisfy { !notified.contains($0.rawValue) })
            await owner.release()
        }
    }
}
