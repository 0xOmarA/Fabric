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
    func sharedRoom(_ account: SystemAccount, with peer: NioPeer) async throws -> RoomId {
        let room = try await peer.createRoom(name: "Shared", encryption: .encrypted, invite: [account.user.userID])
        _ = try await tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: account.user)
            .requiring(status: 200..<300, path: "join")
        try await peer.syncOnce()
        return room
    }

    /// `event`'s state in `account`'s store once `host` placed it, read through `host` (`awaitStore`). The body read in
    /// that round is whatever the store holds then: a message placed before its room key reads `nil`.
    func applied(_ event: EventId, account: SystemAccount, through host: ProcessRigHost) async throws -> EventState {
        try await awaitStore(through: host, "the placement of \(event.rawValue)") {
            try await host.eventStates([event], account: account.key).first.flatMap { $0.placements >= 1 ? $0 : nil }
        }
    }

    /// The first value `read` returns from `host`'s store. Event-driven, with no deadline: each round settles the rig
    /// and reads; while `read` returns `nil`, it waits for the long poll `host` has parked at its listener to finish,
    /// which on the listener's virtual clock only news from the server does (a peer's to-device message or room
    /// event). The server answers that poll in its own time, so the answer can come between a round's settle and its
    /// read: the host then has no poll parked while it applies the batch, and the next round's settle waits for that
    /// batch. A round that finds no poll parked and no sync finished since the last such round fails, naming `what`,
    /// since the host has stopped syncing and what it waits for will not come.
    func awaitStore<Value>(through host: ProcessRigHost, _ what: String, _ read: () async throws -> Value?) async throws -> Value {
        var lastFinished: Int?
        while true {
            try await settle()
            let syncs = try await host.listener.log().filter { $0.path == SystemSync.path }
            if let value = try await read() {
                return value
            }
            if let poll = syncs.first(where: { $0.progress == .inFlight }) {
                _ = try await host.listener.finishedLog(since: poll.index) { $0.index == poll.index }
                continue
            }
            let newest = syncs.last?.index
            try #require(
                newest != nil && newest != lastFinished,
                "\(host.name) has no long poll parked at its listener and finished no sync since the last round, waiting for \(what)")
            lastFinished = newest
        }
    }
}
