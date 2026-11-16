import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore

extension RuntimeUnit {
    /// Installs a second device `PHONE` of `user`, cross-signed by a fresh identity of the user, in `account`'s store
    /// before its runtime starts, with the store's own device listed as cross-signed by the same identity and the
    /// identity's master key verified here (a verified Mac): the own device a key request is sent to, and a device it
    /// answers (EI 1.22). Without both, no request is opened, since nobody could or would answer it.
    func installCrossSignedOwnDevice(of user: UserId, account: AccountKey) async throws {
        let identity = try UnitCrossSigning.create(for: user)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let secrets = try OlmAccountSecrets.generate()
        try await writeAsOwner(of: account) { txn throws(StoreFailure) in
            guard case .bound(let own) = try IdentityBindingStore.device(in: txn),
                let mac = try? identity.deviceKeys(own, secrets: secrets, crossSigned: true)
            else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the store names no own device"))
            }
            try identity.install([phone, mac], in: &txn)
            try identity.markVerifiedHere(in: &txn)
        }
    }
}
