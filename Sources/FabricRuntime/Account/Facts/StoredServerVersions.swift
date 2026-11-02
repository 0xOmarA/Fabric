package import FabricAPI
package import FabricCore
internal import FabricNet
package import FabricStore
package import FabricSync
internal import os

/// The server's versions as the account's store last recorded them (`/versions` of the owner's last facts refresh, ES
/// 1.2.5), read on each ask so a refresh is seen at once: what the directory reader's gated reads (the summary gate, the
/// shared rooms) and `sync.membership`'s join routing (`JoinRouting`, N05) decide by. A store that cannot answer knows
/// nothing; the directory reader then asks the server, and a join takes the spec-minimum `server_name`.
///
/// Every role composes it over its own reader pool: the window's surface, and the owner's send context.
///
/// ```swift
/// let directory = DirectoryReader(device: device, sender: sender, versions: .recorded(StoredServerVersions(readers: readers)))
/// ```
package struct StoredServerVersions: SupportedVersionsReading {
    /// The account's reader pool.
    private let readers: ReaderPool

    /// The versions `readers`' store records.
    package init(readers: ReaderPool) {
        self.readers = readers
    }

    /// The recorded versions, or why they are not known.
    package func supportedVersions() async -> Knowledge<SupportedVersions> {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value.values.versions
        } catch {
            Log.network.error("stored server versions unreadable: \(String(describing: error), privacy: .public)")
            return .unknown(.notYetLoaded)
        }
    }
}
