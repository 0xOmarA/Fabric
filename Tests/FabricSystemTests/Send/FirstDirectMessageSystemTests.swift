import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The first message of a new direct chat and the person it was written to (EI 1.17, 1.18; spec "Sharing keys with
/// invited users" and "Recommendations": room keys go to non-cross-signed devices only when the user chose so), on a
/// `ProcessRig` against tuwunel: the app opens the chat with the production `sync.openDM` command, as File › New
/// Message does, and sends its first message; carol is matrix-nio, signed in and syncing (her device keys on the
/// server) before the chat exists, and publishes no cross-signing identity. A new direct chat shares its history
/// (`trusted_private_chat`), so the key is for carol whether she joined before the message or is still invited.
@Suite(.scratchDirectory)
struct FirstDirectMessageSystemTests {
    /// Under `crossSignedOrIdentityless`, which shares with every device of a user who publishes no identity, carol
    /// reads the message, decrypted, whether she joins after the send or before it.
    @Test(arguments: CarolJoins.allCases)
    func carolReadsTheFirstMessageWhenTheAccountSharesWithIdentitylessUsers(join: CarolJoins) async throws {
        // Arrange
        let policy = "crossSignedOrIdentityless"

        // Act
        let delivery = try await FirstDirectMessage.send(join: join, sharingPolicy: policy)

        // Assert
        #expect(delivery.decrypted == [true])
        #expect(delivery.undecryptable == 0)
        #expect(delivery.withheldCodes.isEmpty)
    }

    /// Under the app's default, `crossSignedOnly` (owner decision 15), carol's device, which no cross-signing identity
    /// signs, gets no key: one `m.room_key.withheld` with code `m.unverified` arrives instead, and the message stays
    /// unreadable for her, whether she joins after the send or before it.
    @Test(arguments: CarolJoins.allCases)
    func carolsUnsignedDeviceIsToldTheKeyIsWithheldUnderTheDefaultPolicy(join: CarolJoins) async throws {
        // Arrange
        let policy = "default"

        // Act
        let delivery = try await FirstDirectMessage.send(join: join, sharingPolicy: policy)

        // Assert
        #expect(delivery.decrypted.isEmpty)
        #expect(delivery.undecryptable == 1)
        #expect(delivery.withheldCodes == ["m.unverified"])
    }
}

/// One run of the first direct message, and what carol's nio received.
struct FirstDirectMessage: Sendable {
    /// For each `room_message` with the message's text, whether nio decrypted it.
    let decrypted: [Bool]
    /// How many events nio could not decrypt.
    let undecryptable: Int
    /// The codes of the `m.room_key.withheld` notices nio received.
    let withheldCodes: [String]

    /// The app, its account under `sharingPolicy`, opens a direct chat with carol and sends "first words", carol joining
    /// as `join` says; carol then syncs once.
    static func send(join: CarolJoins, sharingPolicy: String) async throws -> FirstDirectMessage {
        try await ProcessRig.with(test: "firstDirectMessage-\(join.rawValue)-\(sharingPolicy)") { rig in
            try await DirectPeer.with(in: rig, prefix: "carol") { carol in
                let app = try await rig.launch(.app)
                let account = try await rig.signIn("alice", through: app, sharingPolicy: sharingPolicy)
                _ = try await app.waitForOwning(account.key)
                try await rig.deviceKeysPublished(of: account)
                try await carol.syncOnce()
                let room = try await rig.openDirectChat(with: carol, account: account, through: app)
                if case .beforeTheSend = join {
                    try await carol.join(room)
                }
                try await app.submitText("first words", to: room, account: account.key)
                try await rig.settle()
                if case .afterTheSend = join {
                    try await carol.join(room)
                }
                try await carol.syncOnce()
                let received = carol.peer.events(named: "room_message").filter { (try? $0.data.decode(String.self, at: "body")) == "first words" }
                let withheld = carol.peer.events(named: "to_device").filter { (try? $0.data.decode(String.self, at: "event_type")) == "m.room_key.withheld" }
                return FirstDirectMessage(
                    decrypted: received.map { (try? $0.data.decode(Bool.self, at: "decrypted")) ?? false },
                    undecryptable: carol.peer.events(named: "undecryptable").count,
                    withheldCodes: withheld.compactMap { try? $0.data.member("content").decode(String.self, at: "code") })
            }
        }
    }
}

/// When carol joins the new direct chat, relative to its first message.
enum CarolJoins: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// She is still invited when the app sends.
    case afterTheSend
    /// She joined before the app sends.
    case beforeTheSend

    var testDescription: String {
        rawValue
    }
}

/// A nio peer on the rig's tenant, talking to the server directly.
enum DirectPeer {
    /// The folder of the EI extensions, whose trust commands publish a cross-signing identity (`ext_ei_xsign_*`).
    static var trustExtensions: URL {
        HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)
    }

    /// Runs `body` with a nio peer registered under `prefix`, logged in with `extensions` loaded, and closes it whether
    /// `body` returned or threw.
    static func with<Result: Sendable>(
        in rig: ProcessRig, prefix: String, extensions: [URL] = [], _ body: (NioPeer) async throws -> Result
    ) async throws -> Result {
        let user = try await rig.tenant.registerUser(prefix: prefix)
        let peer = try await NioPeer.start(account: user, homeserver: rig.tenant.serverURL, extensions: extensions)
        let outcome: Swift.Result<Result, any Error>
        do {
            outcome = .success(try await body(peer))
        } catch {
            outcome = .failure(error)
        }
        await peer.stop()
        return try outcome.get()
    }

    /// Publishes `peer`'s device keys and a cross-signing identity of its user, and signs its device with that
    /// identity's self-signing key, as a client with cross-signing does once signed in; `peer` needs `trustExtensions`.
    static func crossSign(_ peer: NioPeer) async throws {
        try await peer.syncOnce()
        _ = try await peer.peer.send("ext_ei_xsign_bootstrap", ["password": .string(peer.account.password)])
        _ = try await peer.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(peer.account.deviceID.rawValue)])
    }
}

extension ProcessRig {
    /// Opens a direct chat of `account` with `peer` through `host` (the production `sync.openDM` command, as File › New
    /// Message submits it) and returns the room once the peer's sync shows the invitation.
    func openDirectChat(with peer: NioPeer, account: SystemAccount, through host: ProcessRigHost) async throws -> RoomId {
        let payload: JSONValue = ["user": .string(peer.account.userID.rawValue)]
        try await host.command("submit", ["account": .string(account.key.rawValue), "raw": ["kind": "sync.openDM", "payloadVersion": 2, "payload": payload]])
        try await settle()
        let invited = try await peer.syncOnce().invited
        return try RoomId(try #require(invited.first, "\(peer.account.userID.rawValue) was invited to no room"))
    }
}
