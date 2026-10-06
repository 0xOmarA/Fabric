import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness

/// A SAS exchange between Fabric's device and a driver device of the same user, driven step by step: Fabric
/// requests verification from its own devices and starts SAS; the driver answers ready, accepts with its
/// commitment and exchanges keys, so both sides show their codes. The MAC step is left to each test.
struct DriverSasRun: Sendable {
    /// The scenario.
    let scenario: VerificationScenario
    /// The driver.
    let driver: VerifyDriver
    /// The flow.
    let flow: FlowID
    /// Fabric's ephemeral key.
    let fabricKey: String
    /// The driver's ephemeral key.
    let driverKey: String

    /// The flow's transaction ID.
    var txn: String { flow.rawValue }

    /// Fabric's side as the MAC info names it.
    var fabricParty: [String] { [scenario.alice.userID.rawValue, scenario.alice.deviceID.rawValue] }

    /// The driver's side as the MAC info names it.
    var driverParty: [String] { [driver.account.userID.rawValue, driver.account.deviceID.rawValue] }

    /// Runs the exchange up to both sides showing their codes.
    static func untilCodes(_ scenario: VerificationScenario, driver: VerifyDriver) async throws -> DriverSasRun {
        let device = scenario.device
        let alice = scenario.alice
        try await device.track([alice.userID])
        guard case .started(let flow) = try await device.write({ service, txn throws(StoreFailure) in try service.start(.ownDevices, in: &txn) }) else {
            throw DeadlineError.passed("the flow to start")
        }
        try await device.settle()
        let txn = flow.rawValue
        _ = try await driver.await("m.key.verification.request", flow: txn)
        try await driver.send(
            "m.key.verification.ready", to: alice.userID, device: alice.deviceID,
            content: ["transaction_id": .string(txn), "from_device": .string(driver.account.deviceID.rawValue), "methods": ["m.sas.v1"]])
        try await device.waitForPhase(flow, "ready") { if case .ready = $0 { true } else { false } }
        try await device.write { service, txn throws(StoreFailure) in try service.perform(.startSas, on: flow, in: &txn) }
        try await device.settle()
        let start = try await driver.await("m.key.verification.start", flow: txn)
        let driverKey = try await driver.sasCreate(txn)
        let commitment = try await driver.sasCommitment(txn, start: start)
        try await driver.send(
            "m.key.verification.accept", to: alice.userID, device: alice.deviceID,
            content: [
                "transaction_id": .string(txn), "key_agreement_protocol": "curve25519-hkdf-sha256", "hash": "sha256",
                "message_authentication_code": "hkdf-hmac-sha256.v2", "short_authentication_string": ["decimal", "emoji"],
                "commitment": .string(commitment),
            ])
        try await device.waitForPhase(flow, "key sent") { if case .sasNegotiating(.keySent) = $0 { true } else { false } }
        let key = try await driver.await("m.key.verification.key", flow: txn)
        let fabricKey = try JSONDocument.parse(key.encoded()).root.decode(String.self, at: "key")
        try await driver.sasEstablish(txn, key: fabricKey)
        try await driver.send(
            "m.key.verification.key", to: alice.userID, device: alice.deviceID, content: ["transaction_id": .string(txn), "key": .string(driverKey)])
        try await device.waitForPhase(flow, "comparing") { if case .sasComparing = $0 { true } else { false } }
        return DriverSasRun(scenario: scenario, driver: driver, flow: flow, fabricKey: fabricKey, driverKey: driverKey)
    }

    /// The codes Fabric shows, as table indices and numbers.
    func fabricCodes() async throws -> DriverCodes? {
        guard case .sasComparing(let display) = try await scenario.device.flow(flow)?.phase, let emoji = display.codes.emoji,
            let decimals = display.codes.decimals
        else {
            return nil
        }
        return DriverCodes(emoji: emoji.indices, decimals: [decimals.first, decimals.second, decimals.third])
    }

    /// The codes the driver computes (Fabric started, the driver accepted).
    func driverCodes() async throws -> DriverCodes {
        try await driver.sasCodes(
            txn, starter: SasSideKeys(user: scenario.alice.userID, device: scenario.alice.deviceID, key: fabricKey),
            accepter: SasSideKeys(user: driver.account.userID, device: driver.account.deviceID, key: driverKey))
    }

    /// Fabric's user confirms the codes; returns Fabric's MAC message as the driver received it.
    func fabricConfirms() async throws -> JSONValue {
        try await scenario.device.write { service, txn throws(StoreFailure) in try service.perform(.confirmSas, on: flow, in: &txn) }
        try await scenario.device.settle()
        return try await driver.await("m.key.verification.mac", flow: txn)
    }

    /// The driver sends a MAC message over `keys` (and `listed` as its key-ID list when given).
    func driverSendsMac(_ keys: [MacEntry], listed: [String]? = nil) async throws {
        let content = try await driver.sasMac(txn, sender: driverParty, receiver: fabricParty, keys: keys, listed: listed)
        try await driver.send("m.key.verification.mac", to: scenario.alice.userID, device: scenario.alice.deviceID, content: content)
    }
}

/// Waiting for a flow's phase.
extension VerificationDevice {
    /// Syncs and settles until the flow `id` is in a phase `matches` accepts.
    func waitForPhase(_ id: FlowID, _ what: String, rounds: Int = 20, _ matches: @escaping @Sendable (VerificationPhase) -> Bool) async throws {
        let reader = VerificationFlowReader(device: own)
        try await syncUntil(what, rounds: rounds) { txn throws(StoreFailure) in
            guard let flow = try reader.flow(id, in: txn) else {
                return false
            }
            return matches(flow.phase)
        }
    }
}
