import FabricCore
import FabricJSON
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Crypto state across handovers between an agent and an app `FabricHost` on one root (backbone 3.4, 3.5; EI 1.2;
/// C3, C14, C27): the new owner reads the Olm sessions the old one committed, with no cache to go stale and no restart.
@Suite(.serialized, .scratchDirectory)
struct HandoverCryptoSystemTests {
    /// BB-A7: the agent decrypts nio's first room key, which opens an Olm session from nio's device; then, 100 times,
    /// ownership moves (an app launches, or the running app quits and the agent takes over) while nio, after a random
    /// pause of up to 400 ms, rotates its Megolm session and shares the new room key over that same Olm session. Every
    /// message is decrypted by whichever host owns the account when its key arrives, without either host restarting.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(20)))
    func newOwnerDecryptsWithoutRestartAfterHandover() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("olm", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let opening = try await bob.sendText("olm-0", to: room)
            try await scenario.waitForDecrypted(opening, in: room, account: account, through: agent)
            var generator = SeededGenerator(seed: 0xA7)
            let iterations = 100
            var app: SystemHost?
            var events: [EventId] = [opening]

            // Act
            for index in 1...iterations {
                let pause = Duration.milliseconds(Int64.random(in: 0...400, using: &generator))
                let current = app
                async let handover: SystemHost? = HandoverStep.run(scenario: scenario, app: current)
                try await Task.sleep(for: pause)
                _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                let event = try await bob.sendText("olm-\(index)", to: room)
                app = try await handover
                try await scenario.waitForDecrypted(event, in: room, account: account, through: agent)
                events.append(event)
            }
            let decrypted = try await agent.timeline(of: room, account: account.key).filter { entry in
                events.contains { $0.rawValue == entry.event } && entry.body != nil
            }

            // Assert
            #expect(decrypted.count == iterations + 1)
            #expect(Set(decrypted.compactMap(\.body)).count == iterations + 1)
            #expect(!agent.hasExited)
        }
    }

    /// C14: the agent decrypts nio's first room key, which opens an inbound Olm session from nio's device; the app then
    /// takes over and sends an encrypted message, whose room key it shares with nio's device over that session (EI S10:
    /// the session that most recently decrypted), read from the store the agent wrote: the app claims no one-time key
    /// of nio's device, and nio decrypts the message.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func agentReceivedOlmSessionUsedByAppAfterHandover() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("inbound", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let opening = try await bob.sendText("from bob", to: room)
            try await scenario.waitForDecrypted(opening, in: room, account: account, through: agent)
            _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            let mark = try await scenario.logMark()

            // Act
            try await app.submitText("from the app", to: room, account: account.key)
            let received = try await bob.waitForMessage(body: "from the app", timeout: .seconds(60))
            let claims = try await scenario.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/keys/claim" }

            // Assert
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            #expect(try received.data.decode(String.self, at: "sender") == account.user.userID.rawValue)
            #expect(claims.isEmpty)
        }
    }
}

/// One handover of BB-A7's storm: an app launches (the agent yields to it) or the running app quits (the agent takes
/// over).
enum HandoverStep {
    /// Runs the handover away from `app`'s state; returns the app that runs afterwards, if any.
    static func run(scenario: SystemScenario, app: SystemHost?) async throws -> SystemHost? {
        guard let app else {
            return try await scenario.launch(.app)
        }
        try await app.quit()
        return nil
    }
}

extension SystemScenario {
    /// Waits until `account`'s store, read through `host`, holds `event` placed in a main sequence with EI's decryption.
    func waitForDecrypted(_ event: EventId, in room: RoomId, account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(60)) async throws {
        try await eventually("\(event.rawValue) is decrypted", timeout: timeout, interval: .milliseconds(50)) {
            ((try? await host.eventStates([event], account: account.key)) ?? []).contains { $0.placements >= 1 && $0.body != nil }
        }
    }
}
