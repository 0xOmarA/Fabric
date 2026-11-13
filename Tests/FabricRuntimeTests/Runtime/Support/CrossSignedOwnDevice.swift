import FabricCore
import FabricCrypto
import FabricStore

extension RuntimeUnit {
    /// Installs a second device `PHONE` of `user`, cross-signed by a fresh identity of the user, in `account`'s store
    /// before its runtime starts: the own device a key request is sent to (EI 1.22). Without one, no request is opened,
    /// since nobody could answer it.
    func installCrossSignedOwnDevice(of user: UserId, account: AccountKey) async throws {
        let identity = try UnitCrossSigning.create(for: user)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        try await writeAsOwner(of: account) { txn throws(StoreFailure) in try identity.install([phone], in: &txn) }
    }
}
