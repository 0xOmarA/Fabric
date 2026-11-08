import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// The binding of a store to its device identity across hosts of one root (backbone 3.1; EI 1.6, 1.7, 1.9; C9, C13), on
/// the in-process `HostRig`, whose members share the root's keychain file and boot session as processes of one Mac do: a
/// store restored behind its Keychain mirror, or a store that is gone, is retired before any outbound crypto, so no old
/// Olm or Megolm state and no old device identity is ever used again. Every reading follows a settle of the rig.
@Suite(.scratchDirectory)
struct IdentityCustodySystemTests {
    /// C13 (system counterpart of W7.4's integration test, real sends): the account directory is copied while no member
    /// runs; an agent then sends three encrypted messages and replenishes one-time keys after Bob claimed 40 of them,
    /// which advances the custody watermark mirrored into the shared keychain; the copy is restored in the same boot
    /// session. The next agent's custody check finds the store behind the mirror and retires the account: the registry
    /// shows it retired, the agent never owned it, and the server receives no send, no to-device message and no key
    /// upload after the restore.
    @Test
    func sameBootDirectoryRestoreIsRetiredBeforeAnyOutboundUseSystem() async throws {
        try await HostRig.with(named: "custody-restore") { rig in
            // Arrange
            let custody = try await CustodyRig.make(in: rig, localpart: "restore")
            try await custody.owner.quit()
            let directory = custody.directory
            let snapshot = try TestScratch.newFolder(named: "custody-snapshot").appending(path: "account", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: directory, to: snapshot)
            let sender = try await rig.launch(.agent)
            _ = try await sender.waitForOwning(custody.account.key)
            try await rig.time.settle()
            for index in 1...3 {
                try await sender.submitText("before the restore \(index)", to: custody.room, account: custody.account.key)
            }
            try await rig.time.settle()
            let uploadsBefore = rig.server.count(matching: CustodyRig.keysUpload)
            for _ in 1...40 {
                try await custody.claimOneTimeKey()
            }
            _ = try await custody.bob.send(text: "after the claims", in: custody.room)
            try await rig.time.settle()
            let uploadsAfterTheClaims = rig.server.count(matching: CustodyRig.keysUpload)
            let sentBeforeTheRestore = rig.model.timeline(of: custody.room).filter {
                $0.sender == custody.account.user.userId.rawValue && $0.type == "m.room.encrypted"
            }.count
            try await sender.quit()
            try FileManager.default.removeItem(at: directory)
            try FileManager.default.copyItem(at: snapshot, to: directory)
            let mark = rig.server.exchanges.count

            // Act
            let restored = try await rig.launch(.agent)
            try await rig.time.settle()
            let stage = try await restored.stage(of: custody.account.key)
            let outbound = CustodyRig.outbound(in: Array(rig.server.exchanges.dropFirst(mark)))

            // Assert
            #expect(sentBeforeTheRestore == 3)
            #expect(uploadsAfterTheClaims > uploadsBefore)
            #expect(stage?.hasPrefix("retired") == true)
            #expect(outbound.isEmpty, "outbound after the restore: \(outbound)")
            #expect(!restored.ownership(of: custody.account.key).contains { $0.state == "owning" })
        }
    }

    /// C9: the account's directory is deleted while no member runs. The next agent's custody check finds no store and
    /// retires the account without creating one (the agent never creates stores), so the server receives no key upload
    /// for the old device; a new sign-in of the user is a new device, whose owner publishes that device's keys while
    /// the old device's keys at the server stay as they were. That the server gives the new sign-in a new device ID
    /// and deletes the old device on request are the server's behaviour, not Fabric's, and not checked here.
    @Test
    func deletedStoreNeverReusesDeviceIdentity() async throws {
        try await HostRig.with(named: "custody-deleted") { rig in
            // Arrange
            let custody = try await CustodyRig.make(in: rig, localpart: "deleted")
            try await custody.owner.quit()
            try FileManager.default.removeItem(at: custody.directory)
            let mark = rig.server.exchanges.count

            // Act
            let successor = try await rig.launch(.agent)
            try await rig.time.settle()
            let stage = try await successor.stage(of: custody.account.key)
            let directoryAfter = FileManager.default.fileExists(atPath: custody.directory.path(percentEncoded: false))
            let uploadsForTheOldDevice = rig.server.exchanges.dropFirst(mark).filter { exchange in
                CustodyRig.keysUpload.matches(exchange.request) && exchange.request.caller == .bearer(custody.account.user.accessToken)
            }
            let app = try await rig.launch(.app)
            let fresh = try rig.model.addDevice(for: custody.account.user)
            let provisioned = try await app.command(
                "provision",
                [
                    "user": .string(fresh.userId.rawValue), "device": .string(fresh.deviceId.rawValue),
                    "accessToken": .string(fresh.accessToken.revealForAuthorizationHeader()), "homeserver": .string(HostRig.homeserver),
                ])
            let freshKey = try provisioned.decode(AccountKey.self, at: "account")
            _ = try await app.waitForOwning(freshKey)
            try await rig.time.settle()
            let devices = rig.model.devices(of: custody.account.user.userId)
            let oldDeviceUploads = rig.server.exchanges.dropFirst(mark).filter { exchange in
                CustodyRig.keysUpload.matches(exchange.request) && exchange.request.caller == .bearer(custody.account.user.accessToken)
            }

            // Assert
            #expect(stage?.hasPrefix("retired") == true)
            #expect(!directoryAfter)
            #expect(uploadsForTheOldDevice.isEmpty)
            #expect(oldDeviceUploads.isEmpty)
            #expect(freshKey != custody.account.key)
            #expect(fresh.deviceId != custody.account.user.deviceId)
            #expect(devices.first { $0.id == fresh.deviceId }?.hasKeys == true)
            #expect(!successor.ownership(of: custody.account.key).contains { $0.state == "owning" })
        }
    }
}

/// An account of a `HostRig` signed in through an agent that owns it, with Bob in an encrypted room the account joined:
/// the custody scenarios' starting point.
struct CustodyRig: Sendable {
    /// `POST /keys/upload`.
    static let keysUpload = RequestPattern(.post, "/_matrix/client/v3/keys/upload")

    /// The rig.
    let rig: HostRig
    /// The agent that owns the account.
    let owner: RigHost
    /// The account.
    let account: RigAccount
    /// Bob, at the server.
    let bob: InProcessPeer
    /// Bob's account at the server.
    let bobAccount: ModelAccount
    /// The encrypted room.
    let room: RoomId

    /// Launches an agent that signs `localpart` in and owns it, and has the account join an encrypted room Bob made;
    /// returns once the rig settled.
    static func make(in rig: HostRig, localpart: String) async throws -> CustodyRig {
        IdleServer.answer(rig.server)
        let owner = try await rig.launch(.agent)
        let account = try await rig.signIn(localpart, through: owner)
        _ = try await owner.waitForOwning(account.key)
        let bobAccount = try rig.model.registerUser("bob")
        let bob = try InProcessPeer(connection: rig.server, account: bobAccount)
        try await bob.uploadKeys(oneTimeKeys: 5)
        let room = try await bob.createRoom(inviting: [account.user.userId])
        try await rig.time.settle()
        try await owner.command("submit", ["account": .string(account.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
        try await rig.time.settle()
        _ = try await bob.sync()
        return CustodyRig(rig: rig, owner: owner, account: account, bob: bob, bobAccount: bobAccount, room: room)
    }

    /// The account's directory in the rig's root.
    var directory: URL {
        rig.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
    }

    /// Bob claims one of the account's device's one-time keys at the server directly.
    func claimOneTimeKey() async throws {
        let body: JSONValue = [
            "one_time_keys": .object(
                JSONObject(members: [
                    JSONObject.Member(
                        key: JSONKey(account.user.userId.rawValue),
                        value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(account.user.deviceId.rawValue), value: "signed_curve25519")])))
                ]))
        ]
        let request = ServerRequest(.post, "/_matrix/client/v3/keys/claim", body: .bytes(body.encoded()), caller: .bearer(bobAccount.accessToken))
        guard case .answered(let answer) = await rig.server.exchange(request), answer.status == 200 else {
            throw CustodyRigFailure.claimRefused
        }
    }

    /// The sends, to-device messages and key uploads among `exchanges`: what a retired store may never cause.
    static func outbound(in exchanges: [ServerExchange]) -> [String] {
        exchanges.map(\.request.path).filter { path in
            path.contains("/send/") || path.contains("/sendToDevice/") || path == "/_matrix/client/v3/keys/upload"
        }
    }
}

/// Why a custody scenario step failed.
enum CustodyRigFailure: Error, Equatable {
    /// The server refused Bob's claim of a one-time key.
    case claimRefused
}

extension HostEndpoint {
    /// The registry stage of `account` as this host's `status` answers it.
    func stage(of account: AccountKey) async throws -> String? {
        try await command("status").member("accounts").elements().first { (try? $0.decode(AccountKey.self, at: "account")) == account }
            .flatMap { try? $0.decode(String.self, at: "stage") }
    }
}
