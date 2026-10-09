package import FabricAccount
internal import FabricAPI
package import FabricCore
package import FabricMedia
package import FabricRuntime
package import FabricStore
package import FabricSync
package import Foundation

/// The media of one account as the window shows and sends it (ES 1.5): FabricMedia's repository over the account's
/// content-addressed disk cache, downloading through the request coordinator with the account's stored token (an
/// authenticated idempotent read any process may make, backbone 3.4), decoding through the process's one decode gate
/// into its one decoded-image cache, and importing this device's own staged uploads instead of downloading them again
/// (DC's `OutgoingMediaRecords`, through `StagedUploads`); and the preparer that stages a file the user sends as
/// ciphertext before the send command exists (ES 1.5.7).
///
/// Nothing here runs before the first frame: the repository's work starts in the composition's running group, and
/// a subscription made earlier waits for it (ES 1.9, C83).
///
/// ```swift
/// let media = AccountMedia(account: row, environment: environment, readers: readers, shared: process.media)
/// group.addTask { await media.repository.run(memoryPressure: MemoryPressureFeed.system()) }
/// ```
nonisolated package struct AccountMedia: Sendable {
    /// The repository.
    package let repository: MediaRepository
    /// The account's disk cache.
    package let cache: DiskMediaCache
    /// Stages the files the user sends.
    package let preparer: MediaPreparer
    /// Where this process's decrypted and rewritten files live while they are used.
    package let temporary: TemporaryPlaintextArea

    /// The media of `account` over `environment`, reading the account's staged uploads through `readers`, sharing the
    /// process's decode gate and decoded images in `shared`.
    package init(account: RegisteredAccount, environment: RuntimeEnvironment, readers: ReaderPool, shared: SharedMedia) {
        let paths = environment.paths.account(account.key)
        let temporary = TemporaryPlaintextArea(root: environment.temporary.url, processID: ProcessInfo.processInfo.processIdentifier)
        let cache = DiskMediaCache(directory: paths.mediaCache)
        self.cache = cache
        self.temporary = temporary
        preparer = MediaPreparer(staging: paths.staging, temporary: temporary, mediaConfig: .unknown(.notYetLoaded))
        repository = MediaRepository(
            MediaDependencies(
                scope: .account(account.key), homeserver: account.userId.server, generation: .unknown, transfers: environment.network.transfers,
                cache: cache, decoded: shared.decoded, gate: shared.gate,
                outgoing: StagedUploads(records: OutgoingMediaRecords(readers: readers, staging: paths.staging), staging: paths.staging),
                temporary: temporary, time: environment.time))
    }
}

/// The decoding the process's repositories share, so one budget covers every account (ES 1.5.3, 1.5.4).
nonisolated package struct SharedMedia: Sendable {
    /// Decoded images, by display size.
    package let decoded: DecodedImageCache
    /// At most four decodes at once.
    package let gate: DecodeGate

    /// A new cache and gate.
    package init() {
        decoded = DecodedImageCache()
        gate = DecodeGate()
    }
}

/// DC's records of this device's staged uploads as FabricMedia's `OutgoingMediaReader` (ES 1.5.7 MEDIA-10): FabricSync
/// cannot import FabricMedia, so the composition maps DC's `StagedUpload` to the repository's `StagedCiphertext` (the
/// staged file under `accounts/<key>/staging/` with its exact byte count and the attachment's encryption).
nonisolated package struct StagedUploads: OutgoingMediaReader {
    /// DC's records.
    private let records: OutgoingMediaRecords
    /// `accounts/<key>/staging/`.
    private let staging: URL

    /// The reader of `records`, whose files are under `staging`.
    package init(records: OutgoingMediaRecords, staging: URL) {
        self.records = records
        self.staging = staging
    }

    /// The staged ciphertext uploaded to `uri`, as DC knows it.
    package func stagedFile(for uri: MxcUri) async -> Knowledge<StagedCiphertext> {
        switch await records.stagedFile(for: uri) {
        case .known(let upload):
            return .known(
                StagedCiphertext(
                    file: StagedFile(url: upload.url(in: staging), byteCount: UInt64(clamping: upload.size), contentType: upload.mimeType),
                    encryption: upload.encryption))
        case .confirmedAbsent:
            return .confirmedAbsent
        case .unknown(let reason):
            return .unknown(reason)
        case .unavailable(let reason):
            return .unavailable(reason)
        }
    }

    /// The repository holds the bytes of `uri`: DC may delete its staged copy.
    package func markImported(_ uri: MxcUri) async {
        await records.markImported(uri)
    }
}
