import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Verification with another user in their direct chat against tuwunel with a nio peer (EI 1.18, 1.24; DC 9.5, 12):
/// Fabric's start creates the chat, sends the request encrypted for both users' devices only once the chat is
/// confirmed in room state, records the flow under the request's event ID, and follows the peer's in-room answer.
/// nio (vodozemac) decrypting the request and the flow's phase after nio's encrypted `ready` are the oracles; the
/// `ready` content is composed from the spec text by the test (weaker oracle for its shape: nio has no in-room
/// verification of its own).
@Suite(.scratchDirectory)
struct InRoomVerificationTests {
    /// Starting a verification with bob, who shares no direct chat with Alice, creates one, sends bob the
    /// `m.key.verification.request` (bob joins and reads it from the chat's history; nio decrypts it: addressed to
    /// bob, from Alice's device, offering SAS), and
    /// creates Alice's flow under its event ID; bob's in-room `ready` moves that flow to `ready` with bob's device
    /// fixed as the peer.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func verificationWithAUserCreatesTheirChatSendsTheRequestAndFollowsTheirReady() async throws {
        try await EngineFixture.with(suite: "irv-dm") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            try await bob.syncOnce()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            let reader = VerificationFlowReader(device: owner.own)
            let bobUser = bob.account.userID
            let bobDevice = bob.account.deviceID

            // Act
            let observed = try await owner.running { _ in
                let outcome = try await owner.write { txn throws(StoreFailure) in try owner.verification.start(.user(bobUser), in: &txn) }
                let flow = try await eventuallyFinds("Alice's request is recorded as a flow", timeout: .seconds(120), interval: .milliseconds(50)) {
                    try await owner.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot).first }
                }
                guard case .inRoom(let room) = flow.transport else {
                    throw HarnessFailure.malformed(what: "the flow's transport", reason: "not in a room: \(flow.transport)")
                }
                try await eventually("bob is invited to the chat", timeout: .seconds(60), interval: .milliseconds(100)) {
                    try await bob.syncOnce().invited.contains(room.rawValue)
                }
                try await bob.join(room)
                let request = try await eventuallyFinds("bob reads the request in the chat's history", timeout: .seconds(60), interval: .milliseconds(200)) {
                    () async throws -> JSONView? in
                    let page = try await bob.peer.send("room_messages", ["room": .string(room.rawValue), "dir": "b", "limit": 50])
                    return try page.member("events").elements().first { (try? $0.decode(String.self, at: "event_id")) == flow.id.rawValue }
                }
                let ready: JSONValue = [
                    "from_device": .string(bobDevice.rawValue), "methods": ["m.sas.v1"],
                    "m.relates_to": ["rel_type": "m.reference", "event_id": .string(flow.id.rawValue)],
                ]
                try await bob.syncOnce()
                _ = try await bob.peer.send("send_event", ["room": .string(room.rawValue), "type": "m.key.verification.ready", "content": ready])
                let answered = try await eventuallyFinds("bob's ready reaches the flow", timeout: .seconds(90), interval: .milliseconds(50)) {
                    try await owner.read { snapshot throws(StoreFailure) -> FlowSummary? in
                        guard let current = try reader.flow(flow.id, in: snapshot), case .ready = current.phase else {
                            return nil
                        }
                        return current
                    }
                }
                return ObservedVerification(outcome: outcome, request: request, answered: answered)
            }
            await owner.release()
            await bob.stop()
            let content = observed.request["source"]?["content"]

            // Assert
            #expect(observed.outcome == .requestedInRoom)
            #expect(try observed.request.decode(Bool.self, at: "decrypted"))
            #expect(try content?.decode(String.self, at: "msgtype") == "m.key.verification.request")
            #expect(try content?.decode(String.self, at: "to") == bobUser.rawValue)
            #expect(try content?.decode(String.self, at: "from_device") == owner.own.device.rawValue)
            #expect(try content?.decode([String].self, at: "methods").contains("m.sas.v1") == true)
            #expect(observed.answered.role == .initiator)
            #expect(observed.answered.peerUser == bobUser)
            #expect(observed.answered.peerDevice == bobDevice)
        }
    }
}

/// What the scenario observed while the engines ran.
struct ObservedVerification: Sendable {
    /// What `start` returned.
    let outcome: StartOutcome
    /// nio's description of the request event it received.
    let request: JSONView
    /// The flow once bob's `ready` reached it.
    let answered: FlowSummary
}
