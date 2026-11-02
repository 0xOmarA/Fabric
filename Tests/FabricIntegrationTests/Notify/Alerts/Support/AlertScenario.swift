import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestServer
import FabricTestTime

/// One Fabric device of alice with the ledger's alert sources (`AlertDevice`) on the in-memory to-device relay, with
/// alice's identity published and the vodozemac oracle for her other devices, all on one manual time source. The device
/// has synced once, so the homeserver's time is known.
struct AlertScenario: Sendable {
    /// The homeserver's time when every scenario starts.
    static let start = ServerInstant(milliseconds: 1_800_000_000_000)

    /// The clocks.
    let time: ManualTimeSource
    /// The relay.
    let relay: ToDeviceRelay
    /// The oracle.
    let oracle: SasOracle
    /// Fabric's device.
    let device: AlertDevice
    /// Alice's identity, published.
    let identity: TestIdentity

    /// Fabric's user.
    var alice: UserId { device.own.user }

    /// Runs `body` against a fresh relay and device of `@alice:fabric.test` on `ALICEDEV` with alice's identity
    /// published, then stops the device.
    static func with<Result: Sendable>(_ body: @Sendable (AlertScenario) async throws -> Result) async throws -> Result {
        let time = ManualTimeSource()
        let alice = try UserId("@alice:fabric.test")
        let relay = ToDeviceRelay(time: time, start: start, account: alice)
        let identity = try TestIdentity(user: alice)
        try relay.publish(identity)
        let device = try await AlertDevice.create(
            user: alice, device: try DeviceId("ALICEDEV"), account: try AccountKey("0123456789abcdef0123456789abcdef"), sender: relay, time: time)
        let result: Swift.Result<Result, any Error>
        do {
            try await device.sync()
            let scenario = AlertScenario(time: time, relay: relay, oracle: try await SasOracle.shared(), device: device, identity: identity)
            result = .success(try await body(scenario))
        } catch {
            result = .failure(error)
        }
        await device.stop()
        return try result.get()
    }

    /// A second device of alice signed by her identity, published on the relay.
    func driverOnAnotherDevice() async throws -> RelayDriver {
        let driver = try await RelayDriver.make(user: alice, device: try DeviceId("DRIVERDEV"), relay: relay, oracle: oracle)
        try await driver.publish(signedBy: identity.selfSigning)
        return driver
    }
}
