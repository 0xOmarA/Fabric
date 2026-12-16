import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Testing

/// SAS between Fabric and vodozemac 0.10 (EI 4.1 level L2): the shared secret, the emoji and decimal codes
/// and both MAC methods, in both roles. The oracle builds the HKDF info strings itself from the spec text,
/// so Fabric's composition of them is checked too (level L3 for that part).
@Suite(.serialized) struct SasInteropTests {
    /// For eight flows (to-device and in-room flow IDs, Fabric as starter and as accepter) Fabric and a
    /// vodozemac `Sas` agree on the emoji indices and decimals under both key agreement protocols; Fabric's
    /// MACs of a device key, a master key and the key list equal vodozemac's `calculate_mac` (v2) and
    /// `calculate_mac_invalid_base64` (legacy); Fabric accepts vodozemac's MACs, also padded, and refuses
    /// them altered; vodozemac's `verify_mac` accepts Fabric's v2 MACs and refuses one made for another key;
    /// the accept commitment matches the oracle's; and both refuse an all-zero ephemeral key.
    @Test func sasBytesAndMacsMatchVodozemac() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0x5A5_0019)
        let alice = try SasDevice(user: "@alice:fabric.test", device: "FABRICDEV")
        let bob = try SasDevice(user: "@bob:vodozemac.test", device: "VODODEV")
        let runs = try (0..<8).map { index in
            SasRun(
                flowId: index % 2 == 0 ? "fabtxn\(index)" : "$event\(index):fabric.test", fabricStarts: index / 2 % 2 == 0,
                ephemeral: try Curve25519PrivateKey.generate(using: &generator),
                deviceKey: try Ed25519PrivateKey.generate(using: &generator).publicKey.base64,
                masterKey: try Ed25519PrivateKey.generate(using: &generator).publicKey.base64)
        }
        let startContent: JSONValue = [
            "from_device": "VODODEV", "method": "m.sas.v1", "transaction_id": "fabtxn0",
            "key_agreement_protocols": ["curve25519-hkdf-sha256", "curve25519"], "hashes": ["sha256"],
            "message_authentication_codes": ["hkdf-hmac-sha256.v2", "hkdf-hmac-sha256"],
            "short_authentication_string": ["decimal", "emoji"], "org.example.note": "Grüße ✓",
        ]

        // Act
        let observed = try await EIPeer.with(.vodozemac) { oracle in
            try await runs.asyncMap { try await Self.observe($0, alice: alice, bob: bob, start: startContent, oracle: oracle) }
        }
        let zeroKey = try await EIPeer.with(.vodozemac) { oracle in
            let sas = try await oracle.send("sas_new", [:])
            return try await oracle.send(
                "sas_establish", ["sas": .number(JSONNumber(try sas.member("sas").int64())), "their_key": .string(Base64.encode(Array(repeating: 0, count: 32)))]
            ).accepted()
        }
        let fabricZeroKey = Self.refusal(of: Array(repeating: 0, count: 32))

        // Assert
        #expect(observed.flatMap(\.fabricCodes).count == 16)
        #expect(observed.flatMap(\.fabricCodes) == observed.flatMap(\.vodozemacCodes))
        #expect(observed.flatMap(\.fabricMacs).count == 48)
        #expect(observed.flatMap(\.fabricMacs) == observed.flatMap(\.vodozemacMacs))
        #expect(observed.flatMap(\.fabricAcceptsVodozemac) == Array(repeating: .equal, count: 72))
        #expect(observed.flatMap(\.fabricAcceptsAltered) == Array(repeating: .different, count: 48))
        #expect(observed.flatMap(\.vodozemacAcceptsFabric) == Array(repeating: true, count: 24))
        #expect(observed.flatMap(\.vodozemacAcceptsWrongKey) == Array(repeating: false, count: 8))
        #expect(observed.map(\.fabricCommitment) == observed.map(\.vodozemacCommitment))
        #expect(observed.map(\.commitmentMatches) == Array(repeating: .equal, count: 8))
        #expect(zeroKey == false)
        #expect(fabricZeroKey == .lowOrderPoint)
    }

    /// One flow's inputs.
    private struct SasRun: Sendable {
        /// The flow ID.
        let flowId: String
        /// Whether Fabric sent the start message.
        let fabricStarts: Bool
        /// Fabric's ephemeral key.
        let ephemeral: Curve25519PrivateKey
        /// The device key both sides MAC.
        let deviceKey: String
        /// The master key both sides MAC.
        let masterKey: String
    }

    /// A device taking part.
    private struct SasDevice: Sendable {
        /// Its user.
        let user: UserId
        /// Its device ID.
        let device: DeviceId

        /// Parses the identifiers.
        init(user: String, device: String) throws {
            self.user = try UserId(user)
            self.device = try DeviceId(device)
        }

        /// The device as a SAS party with an ephemeral key.
        func party(_ key: Curve25519PublicKey) -> SasParty {
            SasParty(userId: user, deviceId: device, ephemeralKey: key)
        }

        /// The device in the oracle's party format.
        func json(_ key: Curve25519PublicKey) -> JSONValue {
            ["user": .string(user.rawValue), "device": .string(device.rawValue), "key": .string(key.base64)]
        }
    }

    /// What one flow observed on both sides.
    private struct SasObservation: Sendable {
        /// Fabric's emoji indices and decimals per agreement protocol, as one list each.
        let fabricCodes: [[Int]]
        /// vodozemac's.
        let vodozemacCodes: [[Int]]
        /// Fabric's MACs as sender, per method: device key, master key, key list.
        let fabricMacs: [String]
        /// vodozemac's MACs for the same inputs.
        let vodozemacMacs: [String]
        /// Fabric's verification of vodozemac's MACs as sender (plain, then padded v2).
        let fabricAcceptsVodozemac: [ByteEquality]
        /// Fabric's verification of altered vodozemac MACs.
        let fabricAcceptsAltered: [ByteEquality]
        /// vodozemac's `verify_mac` of Fabric's v2 MACs.
        let vodozemacAcceptsFabric: [Bool]
        /// vodozemac's `verify_mac` of Fabric's device-key MAC checked against the master key.
        let vodozemacAcceptsWrongKey: [Bool]
        /// Fabric's accept commitment.
        let fabricCommitment: String
        /// The oracle's.
        let vodozemacCommitment: String
        /// Fabric's check of the oracle's commitment.
        let commitmentMatches: ByteEquality
    }

    /// Runs one flow against a fresh vodozemac `Sas`.
    private static func observe(_ run: SasRun, alice: SasDevice, bob: SasDevice, start: JSONValue, oracle: EIPeer) async throws
        -> SasObservation
    {
        let sas = try await oracle.send("sas_new", [:])
        let theirKey = try Curve25519PublicKey(base64: try sas.member("public_key").string())
        let established = try await oracle.send(
            "sas_establish", ["sas": .number(JSONNumber(try sas.member("sas").int64())), "their_key": .string(run.ephemeral.publicKey.base64)])
        let handle: JSONValue = .number(JSONNumber(try established.member("established").int64()))
        let secret = try Sas.establish(run.ephemeral, theirKey)
        let parties = run.fabricStarts ? (alice.party(run.ephemeral.publicKey), bob.party(theirKey)) : (bob.party(theirKey), alice.party(run.ephemeral.publicKey))
        let jsonParties = run.fabricStarts ? (alice.json(run.ephemeral.publicKey), bob.json(theirKey)) : (bob.json(theirKey), alice.json(run.ephemeral.publicKey))
        let exchange = SasExchange(starter: parties.0, accepter: parties.1, flowId: run.flowId)
        let agreements: [(SasKeyAgreement, String)] = [(.curve25519HkdfSha256, "curve25519-hkdf-sha256"), (.curve25519, "curve25519")]
        let fabricCodes = agreements.map { agreement in
            Sas.emoji(secret, exchange: exchange, agreement: agreement.0).indices
                + { [$0.first, $0.second, $0.third] }(Sas.decimals(secret, exchange: exchange, agreement: agreement.0))
        }
        let vodozemacCodes = try await agreements.asyncMap { agreement in
            let codes = try await oracle.send(
                "sas_codes",
                ["established": handle, "starter": jsonParties.0, "accepter": jsonParties.1, "flow_id": .string(run.flowId), "agreement": .string(agreement.1)])
            return try codes.member("emoji").elements().map { Int(try $0.int64()) } + codes.member("decimals").elements().map { Int(try $0.int64()) }
        }
        let fromAlice = SasMacContext(senderUser: alice.user, senderDevice: alice.device, receiverUser: bob.user, receiverDevice: bob.device, flowId: run.flowId)
        let fromBob = SasMacContext(senderUser: bob.user, senderDevice: bob.device, receiverUser: alice.user, receiverDevice: alice.device, flowId: run.flowId)
        let keys = [("ed25519:\(alice.device.rawValue)", run.deviceKey), ("ed25519:\(run.masterKey)", run.masterKey)]
        let keyIds = keys.map(\.0)
        let methods: [(SasMacMethod, String)] = [(.hkdfHmacSha256V2, "hkdf-hmac-sha256.v2"), (.hkdfHmacSha256, "hkdf-hmac-sha256")]
        let fabricMacs = methods.flatMap { method in
            keys.map { Sas.mac(secret, method: method.0, context: fromAlice, keyId: $0.0, key: $0.1) }
                + [Sas.keyListMac(secret, method: method.0, context: fromAlice, keyIds: keyIds)]
        }
        let context: (SasMacContext) -> JSONValue = { context in
            [
                "established": handle, "sender_user": .string(context.senderUser.rawValue), "sender_device": .string(context.senderDevice.rawValue),
                "receiver_user": .string(context.receiverUser.rawValue), "receiver_device": .string(context.receiverDevice.rawValue),
                "flow_id": .string(context.flowId),
            ]
        }
        let macRequests: (SasMacContext) -> [JSONValue] = { macContext in
            methods.flatMap { method in
                keys.map { key in Self.adding(["method": .string(method.1), "key_id": .string(key.0), "key": .string(key.1)], to: context(macContext)) }
                    + [Self.adding(["method": .string(method.1), "key_ids": .array(keyIds.map { .string($0) })], to: context(macContext))]
            }
        }
        let vodozemacMacs = try await oracle.many("sas_mac", macRequests(fromAlice)).map { try $0.member("mac").string() }
        let bobMacs = try await oracle.many("sas_mac", macRequests(fromBob)).map { try $0.member("mac").string() }
        let expectations = methods.flatMap { method in keys.map { (method.0, Optional($0)) } + [(method.0, nil)] }
        let verify: (String, (SasMacMethod, (String, String)?)) -> ByteEquality = { received, expectation in
            switch expectation.1 {
            case .some(let key): Sas.verifyMac(received, secret, method: expectation.0, context: fromBob, keyId: key.0, key: key.1)
            case .none: Sas.verifyKeyListMac(received, secret, method: expectation.0, context: fromBob, keyIds: keyIds)
            }
        }
        let accepted = zip(bobMacs, expectations).map(verify)
        let padded = zip(bobMacs.prefix(3), expectations.prefix(3)).map { verify($0.0 + "=", $0.1) }
        let altered = zip(bobMacs, expectations).map { verify(Self.altered($0.0), $0.1) }
        let v2Checks = try await oracle.many(
            "sas_verify_mac",
            zip(macRequests(fromAlice).prefix(3), fabricMacs.prefix(3)).map { request, mac in Self.adding(["tag": .string(mac)], to: request) }
                + [Self.adding(["tag": .string(fabricMacs[0]), "key": .string(run.masterKey)], to: macRequests(fromAlice)[0])]
        ).map { try $0.accepted() }
        let canonical = try CanonicalJSON.encode(start)
        let theirCommitment = try await oracle.send("sas_commitment", ["public_key": .string(theirKey.base64), "start_content": start]).member("commitment").string()
        return SasObservation(
            fabricCodes: fabricCodes, vodozemacCodes: vodozemacCodes, fabricMacs: fabricMacs, vodozemacMacs: vodozemacMacs,
            fabricAcceptsVodozemac: accepted + padded, fabricAcceptsAltered: altered,
            vodozemacAcceptsFabric: Array(v2Checks.prefix(3)), vodozemacAcceptsWrongKey: Array(v2Checks.suffix(1)),
            fabricCommitment: Sas.commitment(publicKey: theirKey, canonicalStartContent: canonical), vodozemacCommitment: theirCommitment,
            commitmentMatches: Sas.commitmentMatches(theirCommitment, publicKey: theirKey, canonicalStartContent: canonical))
    }

    /// Why Fabric refuses `bytes` as a Curve25519 public key, or nil when it accepts them.
    private static func refusal(of bytes: [UInt8]) -> KeyValidationError? {
        do {
            _ = try Curve25519PublicKey(validating: bytes)
            return nil
        } catch {
            return error
        }
    }

    /// The MAC text with its first character replaced by another Base64 character.
    private static func altered(_ mac: String) -> String {
        (mac.first == "A" ? "B" : "A") + mac.dropFirst()
    }

    /// An oracle request object with members added.
    private static func adding(_ members: [String: JSONValue], to request: JSONValue) -> JSONValue {
        guard case .object(var object) = request else {
            return request
        }
        members.sorted { $0.key < $1.key }.forEach { object[JSONKey($0.key)] = $0.value }
        return .object(object)
    }
}
