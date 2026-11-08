package import FabricAPI
package import FabricCore
internal import Foundation

/// Where a history bundle's encrypted bytes come from (EI 1.30, 1.36): the account's `MediaLocator`, never an endpoint
/// named here, so a guest on a server below v1.12 reads the legacy download, which carries no token, and every other
/// account the generation its server facts give.
///
/// ```swift
/// let media = LocatorBundleMedia(transfers: coordinator, scope: .account(key), staging: staging) { await generation() }
/// let bytes = try await media.ciphertext(of: uri, trace: .random())
/// ```
package protocol BundleMedia: Sendable {
    /// The bundle file's bytes as served.
    func ciphertext(of uri: MxcUri, trace: TraceID) async throws(NetworkFailure) -> [UInt8]
}

/// The production bundle media: the account's `MediaLocator` of the current endpoint generation, downloaded through the
/// transfer sender into a file of the store's staging folder, read and deleted.
package struct LocatorBundleMedia: BundleMedia {
    /// Uploads and downloads.
    private let transfers: any TransferSender
    /// The account's scope.
    private let scope: RequestScope
    /// The folder downloads land in, created when missing but never with the account directory.
    private let staging: AccountFolder
    /// The generation the account's locator uses now.
    private let generation: @Sendable () async -> MediaEndpointGeneration

    /// Bundle media of `scope` through `transfers`, downloading into `staging`, with the locator of `generation`.
    package init(
        transfers: any TransferSender, scope: RequestScope, staging: AccountFolder, generation: @escaping @Sendable () async -> MediaEndpointGeneration
    ) {
        self.transfers = transfers
        self.scope = scope
        self.staging = staging
        self.generation = generation
    }

    /// Downloads `uri` through the locator into a staging file and returns its bytes.
    package func ciphertext(of uri: MxcUri, trace: TraceID) async throws(NetworkFailure) -> [UInt8] {
        let locator = MediaLocator(generation: await generation())
        let file = staging.url.appending(path: "bundle-\(UUID().uuidString)", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: file) }
        do throws(AccountFolderFailure) {
            try staging.create(.standard)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let receipt = try await transfers.download(
            DownloadRequest(scope: scope, download: locator.download(uri, name: .serverChoice), options: SendOptions(priority: .visible, trace: trace)),
            into: DownloadTarget(destination: file), progress: TransferID(owner: "bundle-\(uri.mediaId)", part: .original))
        guard let data = FileManager.default.contents(atPath: receipt.file.path(percentEncoded: false)) else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        return [UInt8](data)
    }
}
