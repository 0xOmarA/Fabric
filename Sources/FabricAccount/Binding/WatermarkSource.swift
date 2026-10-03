package import FabricCore
package import FabricStore

/// Where the custody mirror reads the watermark the store has committed (EI 1.7), so each Keychain write
/// carries the newest committed value and coalesces every output committed before it.
///
/// The system answer is `StoreWatermarkSource` over the owner's readers; the mirror never writes a value the
/// store has not committed, because it only ever writes what this source or an `ensure(atLeast:)` caller
/// (which got its watermark from a commit) reports.
package protocol WatermarkSource: Sendable {
    /// The custody watermark the store has committed.
    func committedWatermark() async -> WatermarkReading
}

/// What reading the committed watermark found.
package enum WatermarkReading: Sendable, Equatable {
    /// The store's committed watermark.
    case committed(CustodyWatermark)
    /// The read failed; the mirror writes what its callers asked for instead.
    case failed(BindingReadFailure)
}

/// Reads `identity_binding.watermark` through a reader pool of the account's store.
///
/// ```swift
/// let mirror = CustodyMirror(lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: readers), maintainer: custodian.maintainer)
/// ```
package struct StoreWatermarkSource: WatermarkSource {
    /// The owner's readers.
    private let readers: ReaderPool

    /// A source over `readers`.
    package init(readers: ReaderPool) {
        self.readers = readers
    }

    /// The committed watermark as a fresh snapshot shows it.
    package func committedWatermark() async -> WatermarkReading {
        do throws(StoreFailure) {
            let lookup = try await readers.read { snapshot throws(StoreFailure) in
                try IdentityBindingRecord.custody(in: snapshot)
            }
            switch lookup.value {
            case .bound(let binding): return .committed(binding.watermark)
            case .unbound: return .failed(.notBound)
            }
        } catch {
            return .failed(.store(error))
        }
    }
}
