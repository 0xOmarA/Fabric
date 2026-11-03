import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// QR steps that fix the keys of a device this device has not listed yet (EI 1.24, C70, spec "QR codes"): Bob, a contact
/// whose list was answered with his phone and master key, asks from his new laptop, and the request marks his list due
/// again. The user's scan of the laptop's code, or the laptop's `m.reciprocate.v1` for the code this device shows, can come
/// before that query's answer; the step is held, nothing is sent, and once the answer listing the laptop is recorded the
/// scan is checked and reciprocated, or the user is asked to confirm the laptop's scan. Through EI's service over one store,
/// the answers recorded by the bench's `e2ee.queryKeys`, which tells the service. Weaker oracle: Bob's events, his code and
/// the server's answers are written from the spec, byte by byte for the code, and what Fabric sends is read from its queued
/// intents.
@Suite(.scratchDirectory)
struct VerificationHeldQRTests {
    /// The user scans the laptop's code (mode 0x00: Bob's master key, then the user's as Bob holds it) before Bob's list
    /// is answered: the scan is held and only the ready has gone out; once the answer listing the laptop is recorded, the
    /// code's keys match the stored ones, one `m.key.verification.start` with `m.reciprocate.v1` and the code's secret goes
    /// to the laptop, then `m.key.verification.done`, and Bob's master key is verified.
    @Test func aScanBeforeTheShowingDevicesKeysAreListedIsHeldAndReciprocatedOnceTheQueryListsIt() async throws {
        // Arrange
        let (bench, masters) = try await Self.readyWithBobsLaptop()
        let secret = Array(UInt8(1)...UInt8(16))
        let code = Self.code(mode: 0x00, flowId: "t1", first: masters.bobs, second: masters.mine, secret: secret)
        let flow = try FlowID("t1")

        // Act
        let scanned = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.scanQR(code), on: flow, in: &txn) }
        let held = try await bench.phase("t1")
        let sentWhileHeld = try await bench.toDeviceSends()
        try await Self.recordBobsAnswer(on: bench, listing: [VerificationBench.bobPhone, VerificationBench.bobDevice], master: masters.bobs)
        let answered = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()
        let identity = try await Self.identity(of: VerificationBench.bob, on: bench)

        // Assert
        #expect(scanned == .applied)
        #expect(Self.heldScan(held) == code)
        #expect(sentWhileHeld.map(\.type) == ["m.key.verification.ready"])
        #expect(answered == .done(.verified(VerifiedSubjects(user: VerificationBench.bob, device: nil, masterKey: masters.bobs))))
        #expect(sent.map(\.type) == ["m.key.verification.ready", "m.key.verification.start", "m.key.verification.done"])
        #expect(sent.map(\.device) == Array(repeating: VerificationBench.bobDevice, count: 3))
        #expect(sent.map(\.transaction) == ["t1", "t1", "t1"])
        #expect(sent.dropFirst().first?.member("method") == "m.reciprocate.v1")
        #expect(sent.dropFirst().first?.member("secret") == Base64.encode(secret))
        #expect(identity == .verified)
    }

    /// The laptop scans the code this device shows (mode 0x00: the user's master key, then Bob's as stored) and sends its
    /// `m.reciprocate.v1` with the code's secret before Bob's list is answered: the reciprocate is held and only the ready
    /// has gone out; once the answer listing the laptop is recorded the user is asked to confirm the scan, and confirming
    /// it sends `m.key.verification.done` to the laptop and verifies Bob's master key.
    @Test func aReciprocateBeforeTheScanningDevicesKeysAreListedIsHeldAndConfirmedOnceTheQueryListsIt() async throws {
        // Arrange
        let (bench, masters) = try await Self.readyWithBobsLaptop()
        let flow = try FlowID("t1")
        guard case .ready(let ready)? = try await bench.phase("t1"), let shown = ready.shownCode else {
            Issue.record("the accepted request must show a code")
            return
        }
        let reciprocate: JSONValue = [
            "from_device": .string(VerificationBench.bobDevice.rawValue), "method": "m.reciprocate.v1", "secret": .string(shown.sharedSecret.base64),
            "transaction_id": "t1",
        ]

        // Act
        try await bench.receive(.start, reciprocate)
        let held = try await bench.phase("t1")
        let sentWhileHeld = try await bench.toDeviceSends()
        try await Self.recordBobsAnswer(on: bench, listing: [VerificationBench.bobPhone, VerificationBench.bobDevice], master: masters.bobs)
        let answered = try await bench.phase("t1")
        let confirmed = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.confirmQRScanned, on: flow, in: &txn) }
        let phase = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()
        let identity = try await Self.identity(of: VerificationBench.bob, on: bench)

        // Assert
        #expect(shown.mode == .verifyingAnotherUser)
        #expect(shown.firstKey.bytes == masters.mine.bytes)
        #expect(shown.secondKey.bytes == masters.bobs.bytes)
        #expect(held == .qrHeld(.reciprocate(QRExchange(shownCode: shown))))
        #expect(sentWhileHeld.map(\.type) == ["m.key.verification.ready"])
        #expect(answered == .qrExchanging(QRExchange(shownCode: shown)))
        #expect(confirmed == .applied)
        #expect(phase == .done(.verified(VerifiedSubjects(user: VerificationBench.bob, device: nil, masterKey: masters.bobs))))
        #expect(sent.map(\.type) == ["m.key.verification.ready", "m.key.verification.done"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice, VerificationBench.bobDevice])
        #expect(identity == .verified)
    }

    /// The master keys of one scenario.
    private struct Masters {
        /// The user's own, which this device trusts.
        let mine: Ed25519PublicKey
        /// Bob's.
        let bobs: Ed25519PublicKey
    }

    /// The bench after the user accepted the request of Bob's laptop, which offers both QR directions and SAS: this
    /// device trusts the user's published master key (its pin verified), Bob's list was answered with his phone and his
    /// master key, and the request marked his list due again, without the laptop listed.
    private static func readyWithBobsLaptop() async throws -> (VerificationBench, Masters) {
        let bench = try await VerificationBench.make()
        let masters = Masters(mine: try Ed25519PrivateKey.generate().publicKey, bobs: try Ed25519PrivateKey.generate().publicKey)
        let me = bench.own.user
        try await bench.track([me, VerificationBench.bob])
        var body = try Self.bobsAnswer(on: bench, listing: [VerificationBench.bobPhone], master: masters.bobs)
        body["master_keys"] = .object(
            JSONObject(members: [
                JSONObject.Member(key: JSONKey(VerificationBench.bob.rawValue), value: Self.masterKey(masters.bobs, of: VerificationBench.bob)),
                JSONObject.Member(key: JSONKey(me.rawValue), value: Self.masterKey(masters.mine, of: me)),
            ]))
        try await bench.recordQueryAnswer(.object(body))
        try await bench.write { _, txn throws(StoreFailure) in _ = try IdentityPins.markVerified(me, master: masters.mine, in: &txn) }
        let methods = ["m.sas.v1", "m.qr_code.show.v1", "m.qr_code.scan.v1", "m.reciprocate.v1"]
        try await bench.receive(.request, VerificationBench.request("t1", methods: methods))
        let flow = try FlowID("t1")
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        return (bench, masters)
    }

    /// Records a `/keys/query` answer for the users due now listing `devices` of Bob and his `master` key.
    private static func recordBobsAnswer(on bench: VerificationBench, listing devices: [DeviceId], master: Ed25519PublicKey) async throws {
        try await bench.recordQueryAnswer(.object(try bobsAnswer(on: bench, listing: devices, master: master)))
    }

    /// A `/keys/query` body listing `devices` of Bob, each with keys of its own signed by it, and his `master` key.
    private static func bobsAnswer(on bench: VerificationBench, listing devices: [DeviceId], master: Ed25519PublicKey) throws -> JSONObject {
        var listed: [JSONObject.Member] = []
        for device in devices {
            let owner = OwnDevice(user: VerificationBench.bob, device: device, account: bench.own.account)
            listed.append(JSONObject.Member(key: JSONKey(device.rawValue), value: try KeySigning.deviceKeys(of: try OlmAccountSecrets.generate(), for: owner)))
        }
        let bob = JSONKey(VerificationBench.bob.rawValue)
        return JSONObject(members: [
            JSONObject.Member(key: "device_keys", value: .object(JSONObject(members: [JSONObject.Member(key: bob, value: .object(JSONObject(members: listed)))]))),
            JSONObject.Member(
                key: "master_keys", value: .object(JSONObject(members: [JSONObject.Member(key: bob, value: masterKey(master, of: VerificationBench.bob))]))),
        ])
    }

    /// `user`'s master key object (spec "Cross-signing"): the user, the `master` usage and the one Ed25519 key named by
    /// itself.
    private static func masterKey(_ key: Ed25519PublicKey, of user: UserId) -> JSONValue {
        [
            "user_id": .string(user.rawValue), "usage": ["master"],
            "keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey("ed25519:\(key.base64)"), value: .string(key.base64))])),
        ]
    }

    /// The payload of a QR code as the spec's "QR code format" lays it out: `MATRIX`, version `0x02`, the mode, the flow
    /// ID with its big-endian two-byte length, the two 32-byte keys and the shared secret.
    private static func code(mode: UInt8, flowId: String, first: Ed25519PublicKey, second: Ed25519PublicKey, secret: [UInt8]) -> [UInt8] {
        let flow = Array(flowId.utf8)
        return Array("MATRIX".utf8) + [0x02, mode, UInt8(truncatingIfNeeded: flow.count >> 8), UInt8(truncatingIfNeeded: flow.count)] + flow
            + first.bytes + second.bytes + secret
    }

    /// The payload of the code a held scan holds.
    private static func heldScan(_ phase: VerificationPhase?) -> [UInt8]? {
        guard case .qrHeld(.scan(let code))? = phase else {
            return nil
        }
        return code.encoded
    }

    /// The identity state of `user` as the trust graph reads it.
    private static func identity(of user: UserId, on bench: VerificationBench) async throws -> UserIdentityState {
        try await bench.harness.read { snapshot throws(StoreFailure) in try TrustGraph.userIdentity(of: user, in: snapshot) }
    }
}

/// The members of a queued verification message.
extension ToDeviceSend {
    /// The string member `name` of the content.
    fileprivate func member(_ name: String) -> String? {
        guard case .object(let object) = content, case .string(let text)? = object[JSONKey(name)] else {
            return nil
        }
        return text
    }
}
