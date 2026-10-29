package import FabricAccount
internal import FabricAPI
package import FabricNet
package import FabricStore
internal import FabricCore
internal import os

/// The account's `server_facts` row as the account-management policy reads it (ES 1.2.5, EI 1.34 "Account
/// management policy"): the owner's account operations and the window's settings both read the row their own readers
/// see, so they decide from what `ServerFactsLoop` last recorded.
///
/// ```swift
/// let context = OperationContext(sender: sender, account: key, user: me, homeserver: homeserver, facts: StoredPolicyFacts(readers: readers, access: .member))
/// ```
package struct StoredPolicyFacts: StoredServerFactsSource {
    /// The account's readers.
    private let readers: ReaderPool
    /// The account's access: a guest's token cannot read `/capabilities`.
    private let access: AccountAccess

    /// The facts `readers` see, for an account of `access`.
    package init(readers: ReaderPool, access: AccountAccess) {
        self.readers = readers
        self.access = access
    }

    /// The policy of the row; unknown when no refresh recorded one, or when the store cannot be read (logged), so the
    /// facts are read from the server instead of guessed. A guest's capabilities are never read: their absence is the
    /// answer (`AccountManagementPolicy.readByGuest()`).
    package func storedPolicy() async -> AccountManagementPolicy {
        let policy: AccountManagementPolicy
        do {
            let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            policy = AccountManagementPolicy(stored)
        } catch {
            Log.store.error("the server facts could not be read for the account policy: \(String(describing: error), privacy: .public)")
            policy = .unknown
        }
        switch access {
        case .member: return policy
        case .guest, .unknown: return policy.readByGuest()
        }
    }
}

/// The row's `m.upload.size` as the profile photo reads it before any byte moves (`edge.profilePhoto`).
extension StoredPolicyFacts: StoredUploadLimitSource {
    /// The stored limit; unknown when no refresh recorded one, the server states none, or the store cannot be read.
    package func storedUploadLimit() async -> UploadSizeLimit {
        do {
            let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            guard case .known(let config) = stored.values.mediaConfig, let size = config.uploadSize else {
                return .unknown
            }
            return .bytes(size)
        } catch {
            Log.store.error("the server facts could not be read for the upload limit: \(String(describing: error), privacy: .public)")
            return .unknown
        }
    }
}

/// The policy of facts as the runtime holds them.
extension AccountManagementPolicy {
    /// The policy of the persisted facts: every answer unknown when nothing was recorded.
    package init(_ stored: StoredServerFacts) {
        switch stored {
        case .neverRecorded: self = .unknown
        case .recorded(let facts): self.init(facts)
        }
    }

    /// The policy of the facts a refresh produced.
    package init(_ values: ServerFactValues) {
        self.init(versions: values.versions, capabilities: values.capabilities, authMetadata: values.authMetadata)
    }
}
