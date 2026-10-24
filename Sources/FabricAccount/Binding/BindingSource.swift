internal import FabricCore
package import FabricStore

/// Where the custody check reads a store's binding, before and without ownership (EI 1.7).
///
/// The system answer is `StoreBindingReader`, a read-only connection on the store file; the binding's columns
/// are not sealed, so the read needs no key. Tests may wrap it to interleave other work between the check's two
/// reads.
package protocol BindingSource: Sendable {
    /// The binding of `store` as its file shows it now.
    func binding(of store: StoreLocation) async -> BindingRead
}

/// What reading a store's binding found.
package enum BindingRead: Sendable, Equatable {
    /// No store file exists at the location: looking for it answered `ENOENT`.
    case storeMissing
    /// The binding row's custody columns.
    case bound(CustodyBinding)
    /// The file exists but its binding could not be read.
    case failed(BindingReadFailure)
}

/// Why a store's binding could not be read.
package enum BindingReadFailure: Error, Sendable, Equatable {
    /// The store has no binding row (an interrupted creation).
    case notBound
    /// Opening or querying the store failed.
    case store(StoreFailure)
}

/// Reads the binding through one fresh `query_only` reader, which never writes the file and never
/// checkpoints on close, so a check leaves the store byte-identical whatever it finds (C29).
///
/// ```swift
/// let source = StoreBindingReader(profile: .agent)
/// let read = await source.binding(of: StoreLocation(root: paths, account: account))
/// ```
package struct StoreBindingReader: BindingSource {
    /// The connection profile of this process.
    private let profile: ConnectionProfile

    /// A reader with this process's connection profile.
    package init(profile: ConnectionProfile) {
        self.profile = profile
    }

    /// The binding as the store file shows it now. Only `ENOENT` from looking for the store file is `storeMissing`;
    /// a lookup that fails otherwise (a folder without search permission, an I/O error) is a failed read, so nothing
    /// retires a store it could not look at (EI 1.9, `FilePresence`).
    package func binding(of store: StoreLocation) async -> BindingRead {
        switch FilePresence.of(store.paths.store) {
        case .present: break
        case .absent: return .storeMissing
        case .unknown(let failure): return .failed(.store(failure))
        }
        do throws(StoreFailure) {
            // The agent's reader count is one connection, all a single read needs.
            let pool = try ReaderPool(store: store, connections: .forRole(.agent), profile: profile, sealing: NoSealingKey())
            let lookup = try await pool.read { snapshot throws(StoreFailure) in
                try IdentityBindingRecord.custody(in: snapshot)
            }
            switch lookup.value {
            case .bound(let binding): return .bound(binding)
            case .unbound: return .failed(.notBound)
            }
        } catch {
            return .failed(.store(error))
        }
    }
}

/// The provider of a reader that reads only unsealed columns: every seal and unseal fails, so a sealed column
/// can never be read by mistake before the key is known.
struct NoSealingKey: SealingKeyProvider {
    /// No key in this reader.
    func currentSealingKey() -> SealingKeyRead {
        .unavailable(.interactionRequired)
    }
}
