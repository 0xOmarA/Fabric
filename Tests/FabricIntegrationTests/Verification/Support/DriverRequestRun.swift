import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness

/// A SAS exchange a driver device starts with Fabric's device: the driver requests, Fabric's user accepts, the
/// driver starts SAS, Fabric accepts with its commitment, keys are exchanged and both MACs sent. With a driver of
/// the same user, Fabric, holding the self-signing key, verifies the driver's device and uploads its signature;
/// with a driver of another user whose MAC covers its master key, Fabric verifies that user's identity.
struct DriverRequestRun: Sendable {
    /// The scenario.
    let scenario: VerificationScenario
    /// The driver.
    let driver: VerifyDriver
    /// The flow.
    let flow: FlowID

    /// The flow's transaction ID.
    var txn: String { flow.rawValue }

    /// Runs the exchange up to Fabric's MAC and the driver's honest MAC over its device key; Fabric then checks
    /// the driver's MAC in its next batch.
    static func throughMacs(_ scenario: VerificationScenario, driver: VerifyDriver, txn: String) async throws -> DriverRequestRun {
        let deviceKey = MacEntry(id: "ed25519:\(driver.account.deviceID.rawValue)", value: try await driver.deviceKey())
        return try await throughMacs(scenario, driver: driver, txn: txn, macKeys: [deviceKey])
    }

    /// Runs the exchange up to Fabric's MAC and the driver's honest MAC over `macKeys` (the driver's device key,
    /// and its user's master key when the run verifies the identity); the driver may be a device of another user.
    /// Fabric then checks the driver's MAC in its next batch.
    static func throughMacs(_ scenario: VerificationScenario, driver: VerifyDriver, txn: String, macKeys: [MacEntry]) async throws
        -> DriverRequestRun
    {
        let device = scenario.device
        let alice = scenario.alice
        let flow = try FlowID(txn)
        try await driver.send(
            "m.key.verification.request", to: alice.userID, device: alice.deviceID,
            content: [
                "transaction_id": .string(txn), "from_device": .string(driver.account.deviceID.rawValue), "methods": ["m.sas.v1"],
                "timestamp": .number(JSONNumber(try device.now().milliseconds)),
            ])
        try await device.waitForPhase(flow, "requested") { if case .requested = $0 { true } else { false } }
        try await device.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        try await device.settle()
        _ = try await driver.await("m.key.verification.ready", flow: txn)
        let driverKey = try await driver.sasCreate(txn)
        let start: JSONValue = [
            "transaction_id": .string(txn), "from_device": .string(driver.account.deviceID.rawValue), "method": "m.sas.v1",
            "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"], "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
            "short_authentication_string": ["decimal", "emoji"],
        ]
        try await driver.send("m.key.verification.start", to: alice.userID, device: alice.deviceID, content: start)
        try await device.waitForPhase(flow, "accept sent") { if case .sasNegotiating(.acceptSent) = $0 { true } else { false } }
        let accept = try JSONDocument.parse(try await driver.await("m.key.verification.accept", flow: txn).encoded()).root
        try await driver.send(
            "m.key.verification.key", to: alice.userID, device: alice.deviceID, content: ["transaction_id": .string(txn), "key": .string(driverKey)])
        try await device.waitForPhase(flow, "comparing") { if case .sasComparing = $0 { true } else { false } }
        let fabricKey = try JSONDocument.parse(try await driver.await("m.key.verification.key", flow: txn).encoded()).root.decode(String.self, at: "key")
        guard try await driver.sasCheckCommitment(key: fabricKey, start: start, commitment: try accept.decode(String.self, at: "commitment")) else {
            throw DeadlineError.passed("Fabric's commitment to match its key")
        }
        try await driver.sasEstablish(txn, key: fabricKey)
        try await device.write { service, txn throws(StoreFailure) in try service.perform(.confirmSas, on: flow, in: &txn) }
        try await device.settle()
        _ = try await driver.await("m.key.verification.mac", flow: txn)
        let mac = try await driver.sasMac(
            txn, sender: [driver.account.userID.rawValue, driver.account.deviceID.rawValue], receiver: [alice.userID.rawValue, alice.deviceID.rawValue],
            keys: macKeys)
        try await driver.send("m.key.verification.mac", to: alice.userID, device: alice.deviceID, content: mac)
        return DriverRequestRun(scenario: scenario, driver: driver, flow: flow)
    }
}

/// Fabric as the verifier of its own devices.
extension VerificationScenario {
    /// A driver device that publishes the user's identity and signs itself, and Fabric's device holding the
    /// identity's private keys and signed by it: Fabric can act as a verifier (as after bootstrap or recovery).
    func fabricAsVerifier() async throws -> VerifierSetup {
        let holder = try await driver(try await anotherDevice(of: alice))
        let identity = try await holder.identity()
        try await device.plantPrivateKeys([
            .master: identity.masterSeed, .selfSigning: identity.selfSigningSeed, .userSigning: identity.userSigningSeed,
        ])
        try await holder.signDevice(alice.deviceID)
        try await device.track([alice.userID])
        return VerifierSetup(holder: holder, identity: identity)
    }
}

/// The verifier setup: the device that published the identity and the identity.
struct VerifierSetup: Sendable {
    /// The driver holding the identity.
    let holder: VerifyDriver
    /// The identity.
    let identity: DriverIdentity
}

/// Waiting for to-device traffic.
extension VerificationDevice {
    /// Syncs (two-second long polls) until the batches delivered at least `count` plaintext to-device events.
    func syncUntilPlaintext(_ count: Int, rounds: Int = 20) async throws {
        var seen = 0
        for round in 0..<rounds {
            seen += try await sync(wait: round == 0 ? .zero : .seconds(2)).plaintext
            if seen >= count {
                try await settle()
                return
            }
        }
        throw DeadlineError.passed("\(count) to-device events")
    }
}
