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
/// device it has verified. So the unverified Mac asks nothing, and asks once the phone has signed it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeyReRequestCapabilityTests {
    /// Bob's messages from before the Mac say why they cannot be read, and the unverified Mac sends no request; once the
    /// phone signs the Mac, the Mac asks by itself, one request per session, the messages say their key is being asked
    /// for, the phone answers, and they become readable without any new event arriving.
    @Test func verifyingTheMacAsksTheOtherDeviceAndOpensTheHistory() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice, keyDelivery: true)
            try await phone.publishIdentity()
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
            try await phone.sync()
            _ = try await phone.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(mac.rawValue)])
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
            #expect(unverifiedLabel.contains("Sent before you signed in on this Mac"))
            #expect(!unverifiedLabel.contains("Asking your other devices"))
            #expect(askingLabel.contains("Asking your other devices for this message's key…"))
            #expect(asked.count == 1, "one request for the one session of Bob's three messages")
            #expect(try answered.decode(Int.self, at: "answered") == asked.count)
            #expect(try app.shownMessages().filter { sent.contains($0.event) }.map(\.text) == bodies)
        }
    }

    /// Once the phone has verified the Mac, each of Bob's messages says its key is being asked for ("Asking your other
    /// devices for this message's key…") until two minutes after the request went out; the phone never answers it here,
    /// so the messages then say again why they cannot be read, and the request stays sent, so an answer that comes later
    /// is still taken.
    @Test func theMessagesSayTheKeyIsAskedForUntilTheRequestGoesUnanswered() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice, keyDelivery: true)
            try await phone.publishIdentity()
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
            try await phone.sync()
            _ = try await phone.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(mac.rawValue)])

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
            #expect(waitingLabel.contains("Asking your other devices for this message's key…"))
            #expect(!waitingLabel.contains("Before the Mac"))
            guard case .undecryptable(_, .askingOtherDevices(.sentBeforeThisDevice)) = sentContent else {
                Issue.record("the sent request's message does not say its key is being asked for: \(String(describing: sentContent))")
                return
            }
            #expect(unansweredLabel.contains("Sent before you signed in on this Mac"))
            #expect(!unansweredLabel.contains("Asking your other devices"))
            #expect(requests.map(\.state) == [.sent])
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
