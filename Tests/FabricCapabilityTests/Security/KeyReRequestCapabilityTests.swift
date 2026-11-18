import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The owner's first hour (EI 1.22), through the app as it ships against real tuwunel: Alice signs in on a new Mac
/// while her phone, another client, holds the keys of the conversation's history, and verifies the Mac minutes later.
/// The phone is a nio client with EI's drivers and the sync engine's key-delivery commands
/// (`Tests/Peers/sync/ext_sync_keys.py`, nio's own forwarding), and it behaves as a client does: it answers only a
/// device it has verified. So the unverified Mac asks nothing, and asks once the person verified it with the phone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeyReRequestCapabilityTests {
    /// Bob's messages from before the Mac say why they cannot be read, and the unverified Mac sends no request; once the
    /// person verifies the Mac with the phone, the Mac asks by itself, one request per session, the messages wait for their
    /// key ("Waiting for this message…", never a word of asking devices), the phone answers, and they become readable without any new event arriving.
    @Test func verifyingTheMacAsksTheOtherDeviceAndOpensTheHistory() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice, keyDelivery: true)
            let identity = try await phone.publishIdentity()
            let room = try await bob.createRoom(named: "History", encryption: .encrypted, members: [alice])
            try await phone.sync()
            try await bob.sync()
            let bodies = ["Before the Mac, one", "Before the Mac, two", "Before the Mac, three"]
            var sent: [EventId] = []
            for body in bodies {
                sent.append(try await bob.sendText(body, to: room))
            }
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("the history says why it cannot be read") {
                sent.allSatisfy { event in
                    if case .undecryptable(_, .sentBeforeThisDevice) = (try? app.shownItem(event))?.content { true } else { false }
                }
            }
            try await app.server.timeline.advance(by: .seconds(11))
            let unverifiedRequests = await app.keyRequests()
            let unverifiedLabel = try app.rowView(of: sent[0], in: .conversation).accessibilityLabel() ?? ""

            // Act
            let mac = try app.device
            try await Self.verifyTheMac(mac, with: phone, identity: identity, alice: alice, app: app, scenario: scenario)
            try await app.settle("the Mac asks after its verification", untilAsync: { await app.keyRequests().count == 1 })
            try await app.settle("the messages say their key is being asked for") {
                sent.allSatisfy { event in
                    if case .undecryptable(_, .askingOtherDevices) = (try? app.shownItem(event))?.content { true } else { false }
                }
            }
            let askingLabel = try app.rowView(of: sent[0], in: .conversation).accessibilityLabel() ?? ""
            try await app.server.timeline.advance(by: .seconds(11))
            try await app.settle("the request sent", untilAsync: { await app.keyRequests().allSatisfy { $0.state == .sent } })
            let asked = await app.keyRequests()
            let answered = try await phone.nio.peer.send("ext_sync_answer_key_requests", ["expect": 1])
            try await app.settle("the history readable on the Mac") {
                let shown = (try? app.shownMessages()) ?? []
                return sent.allSatisfy { event in shown.contains { $0.event == event } }
            }

            // Assert
            #expect(unverifiedRequests.isEmpty, "the unverified Mac asks nothing")
            #expect(unverifiedLabel.contains("Unable to decrypt · Sent before this Mac"))
            #expect(!unverifiedLabel.contains("Waiting for this message"))
            #expect(askingLabel.contains("Waiting for this message"))
            #expect(!askingLabel.contains("Asking"), "the row says nothing of asking devices (the owner's report of 2026-11-17)")
            #expect(asked.count == 1, "one request for the one session of Bob's three messages")
            #expect(try answered.decode(Int.self, at: "answered") == asked.count)
            #expect(try app.shownMessages().filter { sent.contains($0.event) }.map(\.text) == bodies)
        }
    }

    /// Once the person has verified the Mac with the phone, each of Bob's messages waits for its key ("Waiting for this
    /// message…") until two minutes after the request went out; the phone never answers it here,
    /// so the messages then say again why they cannot be read, and the request stays sent, so an answer that comes later
    /// is still taken.
    @Test func theMessagesSayTheKeyIsAskedForUntilTheRequestGoesUnanswered() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice, keyDelivery: true)
            let identity = try await phone.publishIdentity()
            let room = try await bob.createRoom(named: "History", encryption: .encrypted, members: [alice])
            try await phone.sync()
            try await bob.sync()
            let event = try await bob.sendText("Before the Mac", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("the message unreadable") {
                if case .undecryptable = (try? app.shownItem(event))?.content { true } else { false }
            }
            let mac = try app.device
            try await Self.verifyTheMac(mac, with: phone, identity: identity, alice: alice, app: app, scenario: scenario)

            // Act
            try await app.settle("the message says its key is being asked for while the request waits to go out") {
                if case .undecryptable(_, .askingOtherDevices(.sentBeforeThisDevice)) = (try? app.shownItem(event))?.content { true } else { false }
            }
            let waitingLabel = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""
            try await app.server.timeline.advance(by: .seconds(11))
            try await app.settle("the request sent", untilAsync: { await app.keyRequests().map(\.state) == [.sent] })
            let sentContent = try app.shownItem(event)?.content
            try await app.server.timeline.advance(by: RequestKeyKind.answerWait + .seconds(1))
            try await app.settle("the message says why it cannot be read again") {
                if case .undecryptable(_, .sentBeforeThisDevice) = (try? app.shownItem(event))?.content { true } else { false }
            }
            let unansweredLabel = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""
            let requests = await app.keyRequests()

            // Assert
            #expect(waitingLabel.contains("Waiting for this message"))
            #expect(!waitingLabel.contains("Before the Mac"))
            guard case .undecryptable(_, .askingOtherDevices(.sentBeforeThisDevice)) = sentContent else {
                Issue.record("the sent request's message does not say its key is being asked for: \(String(describing: sentContent))")
                return
            }
            #expect(unansweredLabel.contains("Unable to decrypt · Sent before this Mac"))
            #expect(!unansweredLabel.contains("Waiting for this message"))
            #expect(requests.map(\.state) == [.sent])
        }
    }
}

extension KeyReRequestCapabilityTests {
    /// The person verifies the Mac with the phone as a client does it: Settings › Verify This Mac…, the phone readies and
    /// accepts, the numbers match, both MACs check (the phone's covers the master key, which the Mac then trusts) and the
    /// phone sends the cross-signing keys; returns once the server lists the Mac signed. A phone that merely signed the
    /// Mac's device would leave the Mac trusting a master key it never checked, which counts for nothing (C64).
    static func verifyTheMac(
        _ mac: DeviceId, with phone: SecurityPeer, identity: PublishedIdentity, alice: TestAccount, app: CapabilityApp, scenario: CapabilityScenario
    ) async throws {
        _ = try await phone.nio.peer.send("ext_ei_nio_track", ["user": .string(alice.userID.rawValue)])
        let phoneKey = try await phone.deviceKey()
        let other = OtherClientVerification(peer: phone, mac: mac)
        _ = try await app.perform(.startVerification(.ownDevices))
        try other.adopt(try await OtherDeviceVerificationCapabilityTests.next("m.key.verification.request", at: other, app: app))
        let ended = try await OtherDeviceVerificationCapabilityTests.compareAndFinish(
            app: app, other: other, scenario: scenario, alice: alice, identity: identity, phoneKey: phoneKey, mac: mac)
        guard OtherDeviceVerificationCapabilityTests.verified(ended) else {
            throw CapabilitySecurityFailure.actionDidNotEnd("the Mac's verification ended \(ended)")
        }
    }
}

extension CapabilityApp {
    /// The key requests the account's store holds now.
    func keyRequests() async -> [StoredKeyRequest] {
        guard let key = try? session.surface.account.key, let coordinator = composition.process?.runtime.coordinator,
            let runtime = await coordinator.runtime(of: key)
        else {
            return []
        }
        let rows = try? await runtime.readers.read { snapshot throws(StoreFailure) -> [StoredKeyRequest] in try KeyRequestStore.all(in: snapshot) }
        return rows?.value ?? []
    }
}
