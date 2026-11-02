import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S25's integration variant (C4): with Element-style "mentions and keywords only" for group rooms, the ledger's
/// decisions on the events the sync engine decrypts in an encrypted room equal tuwunel's on the same clear events in
/// an unencrypted twin room with the same members, power levels and rules (PN 1.6, 1.12).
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

    /// Alice chooses mentions and keywords only for group rooms and adds the keyword "cake" (both through
    /// `NotificationSettingsEditor`); once Alice's device has their device lists, as a running account queries them
    /// after the joins, Bob and Carol send the five messages into an encrypted room and its plaintext twin (a message
    /// from a sender whose list is still being queried waits for it, PN 1.7.6). The ledger notifies for the mention, the keyword and the moderator's `@room` only, and every decision
    /// equals tuwunel's on the twin.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func mentionsOnlyEncryptedRoomMatchesTuwunelOnThePlaintextTwin() async throws {
        try await LedgerEngine.with(suite: "w72-mentions-only") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let carol = try await fixture.peer("carol")
            let owner = try await LedgerEngine.acquire(fixture)
            try await owner.publishDeviceKeys()
            let rules = try await LedgerEngine.rules(fixture)
            let edits =
                NotificationSettingsEditor.edits(for: .groupRooms(.mentionsAndKeywordsOnly), rules: rules)
                + NotificationSettingsEditor.edits(for: .addKeyword("cake"), rules: rules)
            try await LedgerEngine.apply(edits, fixture)
            let encrypted = try await bob.createRoom(name: "encrypted", encryption: .encrypted, invite: [fixture.alice, carol.account.userID])
            let twin = try await bob.createRoom(name: "twin", encryption: .plain, invite: [fixture.alice, carol.account.userID])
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
            try await owner.syncOnce(timeout: .seconds(120)) { snapshot throws(StoreFailure) in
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
            #expect(edits.count == 3)
            #expect(fabric == tuwunel, "\(states)")
            #expect(fabric == ["plain": false, "mention": true, "keyword": true, "moderator room": true, "member room": false])
            #expect(encryptedEvents.allSatisfy { !notified.contains($0.rawValue) })
            await owner.release()
        }
    }
}
