import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Crypto state across a handover between an agent and an app `FabricHost` process on one root (backbone 3.4, 3.5; EI
/// 1.2; C3, C14, C27), on a `ProcessRig`: the new owner, another process, reads the Olm sessions the old one committed,
/// with no cache to go stale and no restart. The in-process interleavings of a handover are `RotatedKeyHandoverSystemTests`,
/// `IndexReuseSystemTests` and `HandoverNotificationSystemTests` (PN-S3: the inbound Olm ratchet handed over at
/// `e2ee.afterToDevice` and at every other point of a delivery); this one hands the account over between two processes.
@Suite(.scratchDirectory)
struct HandoverCryptoSystemTests {
    /// C14: the agent decrypts nio's first room key, which opens an inbound Olm session from nio's device; the app then
    /// takes over and sends an encrypted message, whose room key it shares with nio's device over that session (EI S10:
    /// the session that most recently decrypted), read from the store the agent wrote: the app claims no one-time key
    /// of nio's device in its whole life, and nio, syncing once after the rig settled, decrypts the message (read from
    /// what that sync gave it, so a message that never came fails at once instead of waiting). nio's next room key, over the same Olm session, reaches the app,
    /// which decrypts the message under it (BB-A7 across processes).
    @Test func agentReceivedOlmSessionUsedByAppAfterHandover() async throws {
        try await ProcessRig.with { rig in
            try await HandoverCryptoPeer.with(in: rig) { bob in
                // Arrange
                let agent = try await rig.launch(.agent)
                let account = try await rig.signIn("inbound", through: agent)
                let first = try await agent.waitForOwning(account.key)
                try await rig.settle()
                let room = try await rig.sharedRoom(account, with: bob)
                let opening = try await bob.sendText("from bob", to: room)
                let openedByTheAgent = try await rig.applied(opening, account: account, through: agent)
                let app = try await rig.launch(.app)
                try await rig.settle()
                let next = try await app.waitForOwning(account.key, after: first)

                // Act
                try await app.submitText("from the app", to: room, account: account.key)
                try await rig.settle()
                try await bob.syncOnce()
                let received = bob.peer.events(named: "room_message").filter { (try? $0.data.decode(String.self, at: "body")) == "from the app" }
                let claims = try await app.listener.log().filter { $0.path == HandoverCryptoPeer.claimPath }
                _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                let rotated = try await bob.sendText("under a new room key", to: room)
                let openedByTheApp = try await rig.applied(rotated, account: account, through: app)

                // Assert
                #expect(openedByTheAgent.body == "from bob")
                #expect(next == first + 1)
                #expect(received.map { try? $0.data.decode(Bool.self, at: "decrypted") } == [true])
                #expect(received.map { try? $0.data.decode(String.self, at: "sender") } == [account.user.userID.rawValue])
                #expect(claims.isEmpty)
                #expect(openedByTheApp.body == "under a new room key")
            }
        }
    }
}

/// Bob, the nio peer of `HandoverCryptoSystemTests`, on the rig's tenant: he talks to the server directly, outside the
/// rig's listeners, and runs the EI extensions (`ext_ei_rotate`).
enum HandoverCryptoPeer {
    /// The path of a one-time key claim.
    static let claimPath = "/_matrix/client/v3/keys/claim"

    /// Runs `body` with Bob logged in on `rig`'s tenant, and closes him whether `body` returned or threw.
    static func with<Result: Sendable>(in rig: ProcessRig, _ body: (NioPeer) async throws -> Result) async throws -> Result {
        let user = try await rig.tenant.registerUser(prefix: "bob")
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
        let bob = try await NioPeer.start(account: user, homeserver: rig.tenant.serverURL, extensions: [extensions])
        let outcome: Swift.Result<Result, any Error>
        do {
            outcome = .success(try await body(bob))
        } catch {
            outcome = .failure(error)
        }
        await bob.stop()
        return try outcome.get()
    }
}

extension ProcessRig {
    /// An encrypted room `peer` creates with `account`'s user invited, which the user joins directly at the server; the
    /// peer then syncs once, so it knows the member and the device keys the rig's settled owner published.
    fileprivate func sharedRoom(_ account: SystemAccount, with peer: NioPeer) async throws -> RoomId {
        let room = try await peer.createRoom(name: "Shared", encryption: .encrypted, invite: [account.user.userID])
        _ = try await tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: account.user)
            .requiring(status: 200..<300, path: "join")
        try await peer.syncOnce()
        return room
    }

    /// `event`'s state in `account`'s store once `host` placed it, read through `host`. Event-driven, with no deadline:
    /// each round settles the rig and reads the store; while the event is not placed, it waits for the long poll `host`
    /// has parked at its listener to finish, which on the listener's virtual clock only news from the server does (the
    /// peer's to-device room key or its message). The server answers that poll in its own time, so the answer can come
    /// between a round's settle and its reads: the host then has no poll parked while it applies the batch, and the next
    /// round's settle waits for that batch. A round that finds no poll parked and no sync finished since the last such
    /// round fails, since the host has stopped syncing. The peer sends the room key before the message, so once the
    /// message is placed the key has come too and the body read in that round is final.
    fileprivate func applied(_ event: EventId, account: SystemAccount, through host: ProcessRigHost) async throws -> EventState {
        var lastFinished: Int?
        while true {
            try await settle()
            let syncs = try await host.listener.log().filter { $0.path == SystemSync.path }
            let state = try await host.eventStates([event], account: account.key).first
            if let state, state.placements >= 1 {
                return state
            }
            if let poll = syncs.first(where: { $0.progress == .inFlight }) {
                _ = try await host.listener.finishedLog(since: poll.index) { $0.index == poll.index }
                continue
            }
            let newest = syncs.last?.index
            try #require(
                newest != nil && newest != lastFinished,
                "\(host.name) has no long poll parked at its listener and finished no sync since the last round")
            lastFinished = newest
        }
    }
}
