import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestHarness
import FabricWork

/// The starting points of the identity tests: an account whose identity and secret storage Fabric set up
/// itself, with the recovery key the user was shown.
extension IdentityScenario {
    /// Fabric bootstraps cross-signing and sets up recovery with a random key; returns the recovery key's bytes as
    /// unpadded Base64 (what the checker takes) and its text.
    func establishIdentity() async throws -> EstablishedIdentity {
        let bootstrap = try await device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
        let settledBootstrap = try await settled(bootstrap)
        guard case .succeeded = settledBootstrap else {
            throw IdentitySetupError.operationDidNotSucceed("bootstrap", String(describing: settledBootstrap))
        }
        let setup = try PreparedIdentityOperation.setupRecovery(.random)
        guard let recoveryKey = setup.recoveryKey else {
            throw IdentitySetupError.noRecoveryKey
        }
        let run = try await device.perform(setup)
        guard case .succeeded = try await settled(run) else {
            throw IdentitySetupError.operationDidNotSucceed("setupRecovery", String(describing: run.outcome))
        }
        return EstablishedIdentity(recoveryKey: recoveryKey, keyBase64: try Self.base64(of: recoveryKey))
    }

    /// Fabric enables key backup with the user's recovery key: a version signed by the master key and this device,
    /// its key in secret storage under the default key, recorded by the backup jobs' double. Returns the version.
    func enableBackup(_ identity: EstablishedIdentity) async throws -> BackupVersionID {
        let unlocked = try await unlock(identity.recoveryKey)
        let run = try await device.perform(try PreparedIdentityOperation.enableBackup(defaultKey: unlocked))
        guard case .succeeded = try await settled(run) else {
            throw IdentitySetupError.operationDidNotSucceed("enableBackup", String(describing: run.outcome))
        }
        for call in device.jobs.recorded.reversed() {
            if case .adopted(let version) = call {
                return version
            }
        }
        throw IdentitySetupError.operationDidNotSucceed("enableBackup", "no version adopted")
    }

    /// The outcome of `run`, with a parked password prompt answered with alice's password once.
    func settled(_ run: OperationRun) async throws -> IntentOutcome {
        switch run.outcome {
        case .parked(.interactiveAuthRequired): try await device.answer(run.id, password: alice.password)
        case .removed: .succeeded
        default: run.outcome
        }
    }

    /// The unpadded Base64 of the key a recovery key stands for.
    static func base64(of recoveryKey: RecoveryKeyText) throws -> String {
        let key = try RecoveryKeyCodec.decode(recoveryKey)
        return Base64.encode(key.withSecretBytes { $0 })
    }
}

/// An identity Fabric set up.
struct EstablishedIdentity: Sendable {
    /// The recovery key the user was shown.
    let recoveryKey: RecoveryKeyText
    /// Its key as unpadded Base64.
    let keyBase64: String
}

/// Why a starting point could not be reached.
enum IdentitySetupError: Error {
    /// An operation ended otherwise.
    case operationDidNotSucceed(String, String)
    /// A random-key operation offered no recovery key.
    case noRecoveryKey
}
