import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Room keys across processes and kills (backbone 2.2, 2.6; EI 1.16, 1.17, 1.18; C39, C40): a key share interrupted by
/// a handover still ends in a decryptable event, and a to-device batch interrupted by a kill loses no key.
@Suite(.serialized, .scratchDirectory)
struct KeyDeliverySystemTests {
    /// C39: the owning agent sends an encrypted message to a room with nio, whose device it has no Olm session with; the
    /// proxy forwards its `/keys/claim` and holds the answer. An app launches while the claim is held and takes over;
    /// the held answer is released only after. nio decrypts the message, which the server holds once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func handoverDuringHeldClaimSendsDecryptableEvent() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("claim", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
            try await scenario.proxy.addRule(.exactPath("/_matrix/client/v3/keys/claim"), .hold(name: "claim", until: .release), times: 1)
            try await agent.submitText("sent across the handover", to: room, account: account.key)
            try await eventually("the agent's claim is held", timeout: .seconds(60)) {
                try await scenario.proxy.pending().holds.contains("claim")
            }

            // Act
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            try await scenario.proxy.release(name: "claim")
            let received = try await bob.waitForMessage(body: "sent across the handover", timeout: .seconds(90))
            let stored = try await scenario.serverMessages(in: room, as: bob.account).filter { event in
                (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue
                    && (try? event.decode(String.self, at: "type")) == "m.room.encrypted"
            }

            // Assert
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            #expect(stored.count == 1)
            #expect(try received.data.decode(String.self, at: "event_id") == stored.first?.decode(String.self, at: "event_id"))
        }
    }

    /// C40: 20 runs; in each, nio sends 50 messages in 50 Megolm sessions while no host runs, so their 50 room keys wait
    /// as to-device messages for one batch; an agent armed to die after the k-th to-device event of a batch (k varying
    /// over the runs) is killed in the middle of applying it, and the next agent applies the batch again: the store holds
    /// the Megolm session of every one of the 1,000 messages from its first index (the messages beyond the timeline
    /// window of the catch-up are not placed until a gap fill, so the keys are the oracle), and the newest message of
    /// every run decrypts.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(20)))
    func toDeviceBatchKilledMidwayLosesNoRoomKey() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let first = try await scenario.launch(.agent)
            let account = try await scenario.signIn("todevice", through: first)
            try await first.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let opening = try await bob.sendText("opening", to: room)
            try await scenario.waitForDecrypted(opening, in: room, account: account, through: first)
            try await first.quit()
            var crashes = 0
            var sent: [EventId] = []

            // Act
            for run in 0..<20 {
                for index in 0..<50 {
                    _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                    sent.append(try await bob.sendText("run \(run) key \(index)", to: room))
                }
                let point = run * 2 + 1
                let doomed = try await scenario.launch(
                    .agent, crashPoints: [CrashPointRule(name: "e2ee.afterToDevice", index: .exactly(point), action: .terminate)])
                if try await doomed.waitForCrashPoint() {
                    crashes += 1
                }
                let survivor = try await scenario.launch(.agent)
                if let newest = sent.last {
                    try await scenario.waitForDecrypted(newest, in: room, account: account, through: survivor)
                }
                try await survivor.quit()
            }
            let reader = try await scenario.launch(.agent)
            try await reader.waitForOwning(account.key)
            let stored = try await reader.probe("megolmSessions", account: account.key).member("sessions").elements().compactMap { session -> String? in
                guard (try? session.decode(Int64.self, at: "firstIndex")) == 0 else {
                    return nil
                }
                return try? session.decode(String.self, at: "session")
            }
            let used = try await scenario.serverMessages(in: room, as: bob.account).filter { event in
                sent.contains { $0.rawValue == (try? event.decode(String.self, at: "event_id")) }
            }.compactMap { try? $0.member("content").decode(String.self, at: "session_id") }
            let timeline = try await reader.timeline(of: room, account: account.key)

            // Assert
            #expect(crashes == 20)
            #expect(used.count == sent.count)
            #expect(Set(used).isSubset(of: Set(stored)))
            #expect(Set(timeline.map(\.event)).count == timeline.count)
        }
    }
}
