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
/// (`Tests/Peers/sync/ext_sync_keys.py`, nio's own forwarding), and it behaves as a client does: it leaves the
/// requests of the unverified Mac unanswered, and answers those that come once it has signed the Mac.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeyReRequestCapabilityTests {
    /// Bob's messages from before the Mac stay unreadable while the phone ignores the Mac's first requests; once the
    /// phone signs the Mac, the Mac asks again by itself, a new request per session, the phone answers them, and the
    /// messages become readable without any new event arriving.
    @Test func verifyingTheMacAsksTheOtherDeviceAgainAndOpensTheHistory() async throws {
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
            try await app.settle("the history unreadable on the Mac") { (try? Set(app.shownUndecryptable()).isSuperset(of: sent)) == true }
            try await app.settle("the Mac's first request opened", untilAsync: { await app.keyRequests().count == 1 })
            try await app.server.timeline.advance(by: .seconds(11))
            try await app.settle("the Mac's first requests sent", untilAsync: {
                let rows = await app.keyRequests()
                return rows.count == 1 && rows.allSatisfy { $0.state == .sent }
            })
            let first = Set(await app.keyRequests().map(\.requestID))
            try await phone.sync()

            // Act
            let mac = try app.device
            _ = try await phone.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(mac.rawValue)])
            try await app.settle("the Mac asks again after its verification", untilAsync: {
                let rows = await app.keyRequests()
                return !rows.isEmpty && Set(rows.map(\.requestID)).isDisjoint(with: first)
            })
            try await app.server.timeline.advance(by: .seconds(11))
            try await app.settle("the new requests sent", untilAsync: { await app.keyRequests().allSatisfy { $0.state == .sent } })
            let again = await app.keyRequests()
            let answered = try await phone.nio.peer.send("ext_sync_answer_key_requests", ["expect": 1])
            try await app.settle("the history readable on the Mac") {
                let shown = (try? app.shownMessages()) ?? []
                return sent.allSatisfy { event in shown.contains { $0.event == event } }
            }

            // Assert
            #expect(first.count == 1, "one request for the one session of Bob's three messages")
            #expect(again.count == 1)
            #expect(try answered.decode(Int.self, at: "answered") == again.count)
            #expect(try app.shownMessages().filter { sent.contains($0.event) }.map(\.text) == bodies)
        }
    }

    /// While the Mac asks the phone for the key of Bob's messages, each of them says so ("Asking your other devices for
    /// this message's key…"), from the moment the request opens until two minutes after it went out; the phone never
    /// answers the unverified Mac, so the messages then say again why they cannot be read, and the request stays sent,
    /// so an answer that comes later is still taken.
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

            // Act
            try await app.settle("the message says its key is being asked for while the request waits to go out") {
                if case .undecryptable(_, .askingOtherDevices(.sentBeforeThisDevice)) = (try? app.shownItem(event))?.content { true } else { false }
            }
            let waitingLabel = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""
            try await app.server.timeline.advance(by: .seconds(11))
            try await app.settle("the request sent", untilAsync: { await app.keyRequests().map(\.state) == [.sent] })
            try await phone.sync()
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
