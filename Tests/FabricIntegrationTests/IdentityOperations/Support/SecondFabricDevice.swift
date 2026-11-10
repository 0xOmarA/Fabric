import FabricAPI
import FabricCore
import FabricE2EE
import FabricNet
import FabricStore
import FabricTestHarness
import FabricTestTime
import FabricWork
import Foundation

/// Another Fabric device of alice beside the scenario's: a new login with its own store, its own clocks and its own
/// coordinator talking to tuwunel directly, so a test can run identity operations on two Fabric devices of one account
/// and read each one's verdict.
extension IdentityScenario {
    /// A new Fabric device of alice, its keys uploaded and its own device list fetched.
    func secondFabricDevice() async throws -> IdentityDevice {
        let login = try await Self.login(alice, on: server)
        let account = try AccountKey("fedcba9876543210fedcba9876543210")
        let homeserver = try HomeserverURL(validating: server.serverURL.absoluteString)
        let time = ManualTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver), credentials: StaticToken(token: AccessToken(login.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
        return try await IdentityDevice.create(
            user: login.userID, device: login.deviceID, account: account, sender: InterleavingSender(upstream: coordinator), winnerKeyWait: .standard,
            time: time)
    }

    /// Mirrors account data, the backup version and the own keys into `device`'s store and returns its verdict.
    func verdict(on device: IdentityDevice) async throws -> CryptoConfigurationVerdict {
        try await device.mirrorOwnKeys(from: server, as: alice)
        try await device.mirrorAccountData(from: server, as: alice)
        try await device.mirrorBackupVersion(from: server, as: alice)
        return try await device.verdict()
    }

    /// The unlocked key of `recoveryKey` against the account data mirrored into `device`'s store.
    func unlock(_ recoveryKey: RecoveryKeyText, on device: IdentityDevice) async throws -> UnlockedSecretStorageKey {
        try await device.mirrorAccountData(from: server, as: alice)
        let contents = try await device.store.read { txn throws(StoreFailure) in try SecretStorageReading.contents(in: txn) }
        return try RecoveryValidator.unlock(.recoveryKey(recoveryKey), against: contents).get()
    }

    /// Runs `prepared` on `device`, a parked password prompt answered with alice's password once, and returns where its
    /// journal ended (the intent's own outcome cannot tell a success from an end the owner handled once its row is gone).
    func journal(_ prepared: PreparedIdentityOperation, on device: IdentityDevice) async throws -> JournalRun {
        let run = try await device.perform(prepared)
        if case .parked(.interactiveAuthRequired) = run.outcome {
            _ = try await device.answer(run.id, password: alice.password)
        }
        return JournalRun(id: run.id, status: try await device.status(run.id))
    }
}

/// An operation's ID and where its journal ended.
struct JournalRun: Sendable {
    /// The operation.
    let id: IntentID
    /// Its journal's status.
    let status: IdentityOperationStatus
}
