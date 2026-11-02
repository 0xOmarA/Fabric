import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestServer
import FabricTestTime

/// One Fabric device of alice (`VerificationDevice`) on a `ToDeviceRelay`, with the vodozemac oracle for the other
/// devices and a manual time source under everything: alice's identity is a `TestIdentity` the test publishes, the
/// other devices are `RelayDriver`s. The device has synced once, so the homeserver's time is known.
struct RelayScenario: Sendable {
    /// The homeserver's time when every scenario starts.
    static let start = ServerInstant(milliseconds: 1_800_000_000_000)

    /// The clocks.
    let time: ManualTimeSource
    /// The relay.
    let relay: ToDeviceRelay
    /// The oracle.
    let oracle: SasOracle
    /// Fabric's device.
    let device: VerificationDevice
    /// Alice's identity, published by `publishIdentity()`.
    let identity: TestIdentity

    /// Fabric's user.
    var alice: UserId { device.own.user }

    /// Fabric's device as the MAC info names it.
    var fabric: MacParty { MacParty(user: device.own.user, device: device.own.device) }

    /// Runs `body` against a fresh relay and device of `@alice:fabric.test` on `ALICEDEV`, then stops the device.
    static func with<Result: Sendable>(_ body: @Sendable (RelayScenario) async throws -> Result) async throws -> Result {
        let time = ManualTimeSource()
        let alice = try UserId("@alice:fabric.test")
        let relay = ToDeviceRelay(time: time, start: start, account: alice)
        let device = try await VerificationDevice.create(
            user: alice, device: try DeviceId("ALICEDEV"), account: try AccountKey("0123456789abcdef0123456789abcdef"), sender: relay, time: time, server: .inProcess)
        let scenario = RelayScenario(time: time, relay: relay, oracle: try await SasOracle.shared(), device: device, identity: try TestIdentity(user: alice))
        let result: Swift.Result<Result, any Error>
        do {
            try await device.sync()
            result = .success(try await body(scenario))
        } catch {
            result = .failure(error)
        }
        await device.stop()
        return try result.get()
    }

    /// A device of `user` (alice by default) on the relay with `oneTimeKeys` one-time keys, nothing published yet.
    func driver(_ device: String, of user: UserId? = nil, oneTimeKeys: Int = 0) async throws -> RelayDriver {
        try await RelayDriver.make(user: user ?? alice, device: try DeviceId(device), relay: relay, oracle: oracle, oneTimeKeys: oneTimeKeys)
    }

    /// Publishes alice's identity.
    func publishIdentity() throws {
        try relay.publish(identity)
    }

    /// Adds alice's self-signing signature to the device object Fabric's device uploaded.
    func signFabricsDevice() throws {
        let own = device.own
        guard let uploaded = relay.publishedDevice(own.device, of: own.user) else {
            throw DriverExpectation.missing("Fabric's uploaded device keys")
        }
        let key = identity.selfSigning
        relay.publish(device: own.device, of: own.user, object: try KeysResponse.signed(uploaded, by: own.user, keyId: "ed25519:\(key.publicKey.base64)", with: key))
    }

    /// Fabric as a verifier of alice's devices (as after bootstrap or recovery): the identity is published, Fabric's
    /// device holds its three private keys and is signed by it, and `holder`, a device that published the identity, is
    /// signed too; Fabric then fetches alice's devices.
    func fabricAsVerifier(holder: RelayDriver) async throws {
        try publishIdentity()
        try await device.plantPrivateKeys([
            PlantedKey(usage: .master, key: identity.master), PlantedKey(usage: .selfSigning, key: identity.selfSigning),
            PlantedKey(usage: .userSigning, key: identity.userSigning),
        ])
        try signFabricsDevice()
        try await holder.publish(signedBy: identity.selfSigning)
        try await device.track([alice])
    }

    /// The request content of flow `flow` from `driver`, stamped with the homeserver's time now.
    func request(_ flow: String, from driver: RelayDriver) -> JSONValue {
        [
            "transaction_id": .string(flow), "from_device": .string(driver.device.rawValue), "methods": ["m.sas.v1"],
            "timestamp": .number(JSONNumber(relay.now.milliseconds)),
        ]
    }

    /// Whether the relay lists, on `device` of alice, a signature by alice's self-signing key that vodozemac accepts
    /// over the device object's canonical JSON.
    func listsSelfSigningSignature(on device: DeviceId) async throws -> Bool {
        let keyId = "ed25519:\(identity.selfSigning.publicKey.base64)"
        guard let object = relay.publishedDevice(device, of: alice),
            let signature = object.field("signatures")?.field(alice.rawValue)?.field(keyId)?.textValue
        else {
            return false
        }
        return try await oracle.verifies(
            signature, by: identity.selfSigning.publicKey.base64, over: try SignedPayload.canonicalBytes(received: nil, built: object))
    }

    /// The codes flow `flow` shows on Fabric, as table indices and numbers; absent outside `sasComparing`.
    func fabricCodes(_ flow: FlowID) async throws -> SasCodes? {
        guard case .sasComparing(let display) = try await device.phase(flow), let emoji = display.codes.emoji, let decimals = display.codes.decimals else {
            return nil
        }
        return SasCodes(emoji: emoji.indices, decimals: [decimals.first, decimals.second, decimals.third])
    }
}

/// A SAS between Fabric's device and a driver, run step by step over the relay: every driver message is delivered, then
/// Fabric syncs once and settles, so each step's outcome is in the store and the outbox before the next.
struct RelaySas: Sendable {
    /// The scenario.
    let scenario: RelayScenario
    /// The driver.
    let driver: RelayDriver
    /// The flow.
    let flow: FlowID
    /// The driver's shared secret.
    let established: OracleEstablished

    /// The flow's transaction ID.
    var txn: String { flow.rawValue }

    /// Fabric starts self-verification with alice's other devices and SAS with `driver`, `driver` readies and accepts,
    /// and both exchange keys, up to both sides holding the codes. The identity must be published, `driver` signed by
    /// it and Fabric's device tracking alice.
    static func fabricStarts(_ scenario: RelayScenario, with driver: RelayDriver) async throws -> RelaySas {
        let device = scenario.device
        guard case .started(let flow) = try await device.write({ service, txn throws(StoreFailure) in try service.start(.ownDevices, in: &txn) }) else {
            throw DriverExpectation.missing("a started self-verification")
        }
        let txn = flow.rawValue
        _ = try driver.last("m.key.verification.request", flow: txn)
        driver.send("m.key.verification.ready", content: ["transaction_id": .string(txn), "from_device": .string(driver.device.rawValue), "methods": ["m.sas.v1"]])
        try await device.sync()
        try await device.write { service, txn throws(StoreFailure) in try service.perform(.startSas, on: flow, in: &txn) }
        let start = try driver.last("m.key.verification.start", flow: txn)
        let sas = try await scenario.oracle.newSas()
        let commitment = try await scenario.oracle.commitment(publicKey: sas.publicKey, start: start)
        driver.send(
            "m.key.verification.accept",
            content: [
                "transaction_id": .string(txn), "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
                "message_authentication_code": "hkdf-hmac-sha256.v2", "short_authentication_string": ["decimal", "emoji"],
                "commitment": .string(commitment),
            ])
        try await device.sync()
        guard let fabricKey = try driver.last("m.key.verification.key", flow: txn).field("key")?.textValue else {
            throw DriverExpectation.missing("Fabric's SAS key")
        }
        let established = try await scenario.oracle.establish(sas, theirKey: fabricKey)
        driver.send("m.key.verification.key", content: ["transaction_id": .string(txn), "key": .string(sas.publicKey)])
        try await device.sync()
        return RelaySas(scenario: scenario, driver: driver, flow: flow, established: established, fabricKey: fabricKey, driverKey: sas.publicKey, starter: .fabric)
    }

    /// `driver` requests verification of Fabric's device in flow `txn`, Fabric's user accepts, `driver` starts SAS,
    /// Fabric accepts with its commitment, both exchange keys and Fabric's user confirms the codes, up to Fabric's MAC.
    /// Throws when Fabric's commitment does not match its key.
    static func driverRequests(_ scenario: RelayScenario, with driver: RelayDriver, txn: String) async throws -> RelaySas {
        let device = scenario.device
        let flow = try FlowID(txn)
        driver.send("m.key.verification.request", content: scenario.request(txn, from: driver))
        try await device.sync()
        try await device.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        _ = try driver.last("m.key.verification.ready", flow: txn)
        let sas = try await scenario.oracle.newSas()
        let start: JSONValue = [
            "transaction_id": .string(txn), "from_device": .string(driver.device.rawValue), "method": "m.sas.v1",
            "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"], "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
            "short_authentication_string": ["decimal", "emoji"],
        ]
        driver.send("m.key.verification.start", content: start)
        try await device.sync()
        guard let commitment = try driver.last("m.key.verification.accept", flow: txn).field("commitment")?.textValue else {
            throw DriverExpectation.missing("Fabric's commitment")
        }
        driver.send("m.key.verification.key", content: ["transaction_id": .string(txn), "key": .string(sas.publicKey)])
        try await device.sync()
        guard let fabricKey = try driver.last("m.key.verification.key", flow: txn).field("key")?.textValue else {
            throw DriverExpectation.missing("Fabric's SAS key")
        }
        guard try await scenario.oracle.commitment(publicKey: fabricKey, start: start) == commitment else {
            throw DriverExpectation.missing("a commitment matching Fabric's key")
        }
        let established = try await scenario.oracle.establish(sas, theirKey: fabricKey)
        try await device.write { service, txn throws(StoreFailure) in try service.perform(.confirmSas, on: flow, in: &txn) }
        return RelaySas(scenario: scenario, driver: driver, flow: flow, established: established, fabricKey: fabricKey, driverKey: sas.publicKey, starter: .driver)
    }

    /// Fabric's ephemeral key.
    let fabricKey: String
    /// The driver's ephemeral key.
    let driverKey: String
    /// Who sent the start.
    let starter: SasStarter

    /// The codes the driver computes.
    func driverCodes() async throws -> SasCodes {
        let fabric = SasParty(user: scenario.alice, device: scenario.device.own.device, key: fabricKey)
        let other = SasParty(user: driver.user, device: driver.device, key: driverKey)
        switch starter {
        case .fabric: return try await scenario.oracle.codes(established, starter: fabric, accepter: other, flow: txn)
        case .driver: return try await scenario.oracle.codes(established, starter: other, accepter: fabric, flow: txn)
        }
    }

    /// Fabric's user confirms the codes; returns Fabric's MAC message.
    func fabricConfirms() async throws -> JSONValue {
        try await scenario.device.write { service, txn throws(StoreFailure) in try service.perform(.confirmSas, on: flow, in: &txn) }
        return try driver.last("m.key.verification.mac", flow: txn)
    }

    /// Whether vodozemac accepts Fabric's MAC message `mac` as covering exactly `expected` (key ID to key text).
    func driverAccepts(_ mac: JSONValue, expected: [MacEntry]) async throws -> Bool {
        let oracle = scenario.oracle
        let tags = mac.field("mac")?.objectMembers ?? []
        guard let keysTag = mac.field("keys")?.textValue,
            try await oracle.verifyMac(
                established, from: scenario.fabric, to: driver.party, flow: txn, input: .keyIds(tags.map(\.key.rawValue)), tag: keysTag)
        else {
            return false
        }
        guard Set(tags.map(\.key.rawValue)) == Set(expected.map(\.id)) else {
            return false
        }
        for tag in tags {
            guard let key = expected.first(where: { $0.id == tag.key.rawValue }), let text = tag.value.textValue,
                try await oracle.verifyMac(established, from: scenario.fabric, to: driver.party, flow: txn, input: .key(id: key.id, key: key.value), tag: text)
            else {
                return false
            }
        }
        return true
    }

    /// The driver sends its MAC message over `keys` (and `listed` as its key-ID list when given); Fabric syncs once.
    func driverSendsMac(_ keys: [MacEntry], listed: [String]? = nil) async throws {
        let oracle = scenario.oracle
        var macs = JSONObject()
        for key in keys {
            macs[JSONKey(key.id)] = .string(try await oracle.mac(established, from: driver.party, to: scenario.fabric, flow: txn, keyId: key.id, key: key.value))
        }
        let keysTag = try await oracle.keyIdsMac(established, from: driver.party, to: scenario.fabric, flow: txn, keyIds: listed ?? keys.map(\.id))
        driver.send("m.key.verification.mac", content: ["transaction_id": .string(txn), "mac": .object(macs), "keys": .string(keysTag)])
        try await scenario.device.sync()
    }
}

/// Who sent a SAS's start.
enum SasStarter: Sendable {
    /// Fabric's device.
    case fabric
    /// The driver.
    case driver
}
