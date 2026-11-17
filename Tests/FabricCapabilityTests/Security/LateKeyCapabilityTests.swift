import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A Mac that joins a conversation already under way, and a key that comes late, through the app as it ships against
/// real tuwunel. Bob is a nio client whose sync key-delivery commands (`Tests/Peers/sync/ext_sync_keys.py`) encrypt with
/// nio's own Megolm session and Olm channel: one send keeps the session's key from the new Mac, a later command sends
/// it, so when the key arrives is decided by the peer and not by Fabric.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LateKeyCapabilityTests {
    /// Alice signs in on a new Mac while her phone and Bob talk; Bob's next message reaches the Mac without its key, and
    /// the row says the key was not received (the unverified Mac can ask no device, so nothing under way could bring it
    /// and the row does not wait: the lead's decision of 2026-11-17), never Bob's words; once Bob's device sends the key
    /// after the row turned, the same row shows
    /// his words, and the message from before the Mac still says it predates it. The key's arrival changes that row only:
    /// every other loaded row keeps its view and its configuration (owner 2026-11-17, rows drawn again), and the row
    /// draws its words.
    @Test func aNewMacShowsWaitingForALateKeyThenTheMessage() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob", keyDelivery: true)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            try await phone.sync()
            try await bob.sync()
            let before = try await bob.sendText("Before the new Mac", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let mac = try app.device

            // Act
            let late = try await bob.nio.peer.send(
                "ext_sync_send_withheld",
                [
                    "room": .string(room.rawValue), "count": 1, "bodies": ["After the Mac joined"], "user_id": .string(alice.userID.rawValue),
                    "device_id": .string(mac.rawValue),
                ])
            let sent = try late.member("sent").elements()
            let event = try #require(try sent.first?.decode(EventId.self, at: "event_id"))
            let session = try #require(try sent.first?.decode(String.self, at: "session_id"))
            try await app.settle("the late message waiting for its key") {
                if case .undecryptable(_, .keyNotYetReceived) = (try? app.shownItem(event))?.content { true } else { false }
            }
            let waitingLabel = try app.rowView(of: event, in: .conversation).accessibilityLabel() ?? ""
            let beforeRow = try app.shownItem(before)?.content
            let lateRow = try app.shownItem(event)?.id
            let rowsBefore = try app.loadedRowViews()
            let released = try await bob.nio.peer.send(
                "ext_sync_release_held",
                ["session_ids": [.string(session)], "user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue)])
            try await app.settle("the late message readable") { (try? app.shownMessages().contains { $0.event == event }) == true }
            let rowsAfter = try app.loadedRowViews()
            let touched = rowsBefore.filter { id, was in id != lateRow && rowsAfter[id].map { $0 != was } == true }.map { "\($0.key)" }
            let drawsWords = try !app.rowView(of: event, in: .conversation).textView.lineFrames.isEmpty

            // Assert
            #expect(waitingLabel.contains("Unable to decrypt · Key not received"), "\(waitingLabel)")
            #expect(!waitingLabel.contains("After the Mac joined"))
            if case .undecryptable(_, let reason) = beforeRow {
                #expect(reason == .sentBeforeThisDevice)
            } else {
                Issue.record("the message from before the Mac is not undecryptable: \(String(describing: beforeRow))")
            }
            #expect(try released.decode(Int.self, at: "released") == 1)
            #expect(try app.shownMessages().first { $0.event == event }?.text == "After the Mac joined")
            #expect(rowsBefore.count > 1)
            #expect(touched.isEmpty, "rows made again or configured again by the key's arrival: \(touched)")
            #expect(drawsWords)
        }
    }
}
