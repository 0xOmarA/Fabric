import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Verifying a person by QR code, through the app as it ships against real tuwunel (`end_to_end_encryption.md` "QR
/// codes"). No nio client scans codes, so Bob's side is EI's driver speaking the spec's to-device messages
/// (`ext_ei_verify_send`/`ext_ei_verify_drain`), and the test decodes the code itself: the weaker oracle is the spec's
/// byte layout read here, not a third-party scanner. The code's bytes come from the sheet's model, the bytes its image
/// encodes, rather than from the image's pixels.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct QRVerificationCapabilityTests {
    /// Bob's device asks to verify Alice and can scan; Alice accepts and her sheet shows a code that names her master key
    /// and Bob's as tuwunel publishes them; Bob returns the code's secret in `m.reciprocate.v1`; the sheet asks whether
    /// Bob's screen showed the scan, Alice confirms, the sheet ends verified naming Bob, and tuwunel lists Bob's master key
    /// signed by Alice's user-signing key. The request's timestamp is on tuwunel's clock, which the app measures its age
    /// by: the time tuwunel gave the room's newest event, read as Bob's client reads it.
    @Test func bobScansAlicesCodeAndAliceSignsHisIdentity() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let bobIdentity = try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Keys", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle(identity: "This Mac's identity published") { $0 == .verified }
            let mac = try app.device
            let aliceKeys = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice)
            let aliceMaster = try #require(aliceKeys.master?.key)
            let txn = UUID().uuidString
            let path = "/_matrix/client/v3/rooms/\(room.rawValue)/messages?dir=b&limit=1"
            let newest = try await bob.nio.peer.send("raw_request", ["method": "GET", "path": .string(path)])
            let timestamp = try JSONDocument.parse(Array(try newest.decode(String.self, at: "body").utf8)).root
                .member("chunk").elements()[0].member("origin_server_ts").value()
            let peer = QRPeer(peer: bob, user: alice.userID, device: mac, txn: txn)

            // Act
            try await peer.send(
                "m.key.verification.request",
                [
                    "from_device": .string(bob.device.rawValue), "methods": ["m.qr_code.scan.v1", "m.reciprocate.v1"],
                    "timestamp": timestamp, "transaction_id": .string(txn),
                ])
            let sheet = try await app.settle(sheet: "the incoming request's sheet") { $0 == .incomingRequest }
            await app.press(.accept, on: sheet)
            try await app.settle(sheet: "the code shown") {
                if case .choosingMethod(let choices) = $0 { choices.shownCode != nil } else { false }
            }
            guard case .choosingMethod(let choices) = sheet.state.step, let bytes = choices.shownCode else {
                Issue.record("no code shown: \(sheet.state.step)")
                return
            }
            let ready = try await peer.take("m.key.verification.ready")
            let code = try #require(SpecQRCode(bytes))
            try await peer.send(
                "m.key.verification.start",
                ["from_device": .string(bob.device.rawValue), "method": "m.reciprocate.v1", "secret": .string(code.secret), "transaction_id": .string(txn)])
            try await app.settle(sheet: "the sheet asks whether Bob scanned") { $0 == .peerScanned }
            await app.press(.confirmQRScanned, on: sheet)
            try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }
            let done = try await peer.take("m.key.verification.done")
            try await peer.send("m.key.verification.done", ["transaction_id": .string(txn)])
            let aliceUserSigning = try #require(try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice).userSigning?.key)
            try await app.settle("Alice's signature of Bob's master key at tuwunel", untilAsync: {
                let keys = try? await scenario.server.publishedKeys(of: bob.user, device: bob.device, as: alice)
                return keys?.master?.signers[alice.userID.rawValue]?.contains("ed25519:\(aliceUserSigning)") == true
            })
            let bobKeys = try await scenario.server.publishedKeys(of: bob.user, device: bob.device, as: alice)

            // Assert
            #expect(try ready.member("methods").elements().map { try $0.string() }.contains("m.qr_code.show.v1"))
            #expect(code.mode == 0x00)
            #expect(code.flow == txn)
            #expect(code.firstKey == aliceMaster)
            #expect(code.secondKey == bobIdentity.master)
            #expect((try? done.decode(String.self, at: "transaction_id")) == txn)
            guard case .finished(.verified(let subjects)) = sheet.state.step else {
                Issue.record("the sheet did not end verified: \(sheet.state.step)")
                return
            }
            #expect(subjects.user == bob.user)
            #expect(subjects.masterKey?.base64 == bobIdentity.master)
            #expect(bobKeys.master?.key == bobIdentity.master)
            #expect(bobKeys.master?.signers[alice.userID.rawValue]?.contains("ed25519:\(aliceUserSigning)") == true)
        }
    }
}

/// A verification code read by the spec's layout ("QR codes": `MATRIX`, version 0x02, the mode, the flow ID's length
/// as two big-endian bytes, the flow ID, two 32-byte keys, the secret), apart from Fabric's codec.
struct SpecQRCode {
    /// The mode byte.
    let mode: UInt8
    /// The flow ID.
    let flow: String
    /// The first key, unpadded Base64.
    let firstKey: String
    /// The second key, unpadded Base64.
    let secondKey: String
    /// The secret, unpadded Base64, as `m.reciprocate.v1` returns it.
    let secret: String

    /// The code `bytes` encode, or nil when they do not follow the layout.
    init?(_ bytes: [UInt8]) {
        guard bytes.count > 10, Array(bytes[0..<6]) == Array("MATRIX".utf8), bytes[6] == 0x02 else {
            return nil
        }
        let length = Int(bytes[8]) << 8 | Int(bytes[9])
        let keys = 10 + length
        guard bytes.count >= keys + 64 + 8, let flow = String(bytes: bytes[10..<keys], encoding: .utf8) else {
            return nil
        }
        func base64(_ slice: ArraySlice<UInt8>) -> String {
            Data(slice).base64EncodedString().replacingOccurrences(of: "=", with: "")
        }
        mode = bytes[7]
        self.flow = flow
        firstKey = base64(bytes[keys..<keys + 32])
        secondKey = base64(bytes[keys + 32..<keys + 64])
        secret = base64(bytes[(keys + 64)...])
    }
}

/// Bob's side of the flow: the spec's to-device events sent and read through EI's driver.
@MainActor
final class QRPeer {
    /// The peer.
    let peer: SecurityPeer
    /// The other side's user.
    let user: UserId
    /// The other side's device.
    let device: DeviceId
    /// The flow.
    let txn: String
    /// Events of the flow read and not yet taken.
    private var unread: [CapturedToDevice] = []

    /// Bob's side towards `device` of `user` in flow `txn`.
    init(peer: SecurityPeer, user: UserId, device: DeviceId, txn: String) {
        self.peer = peer
        self.user = user
        self.device = device
        self.txn = txn
    }

    /// Sends one event of the flow, in the clear.
    func send(_ type: String, _ content: JSONValue) async throws {
        _ = try await peer.nio.peer.send(
            "ext_ei_verify_send", ["type": .string(type), "user": .string(user.rawValue), "device": .string(device.rawValue), "content": content])
    }

    /// The content of the other side's event of `type`, syncing the peer once when it is not read yet.
    func take(_ type: String) async throws -> JSONView {
        if !unread.contains(where: { $0.type == type }) {
            let drained = try await peer.nio.peer.send("ext_ei_verify_drain")
            let events = try drained.member("events").elements().map { event in
                CapturedToDevice(type: try event.decode(String.self, at: "type"), sender: try event.decode(UserId.self, at: "sender"), content: try event.member("content"))
            }
            unread += events.filter { $0.sender == user && (try? $0.content.decode(String.self, at: "transaction_id")) == txn }
        }
        guard let index = unread.firstIndex(where: { $0.type == type }) else {
            throw HarnessFailure.malformed(what: "the other side's \(type)", reason: "it did not reach Bob in flow \(txn)")
        }
        return unread.remove(at: index).content
    }
}
