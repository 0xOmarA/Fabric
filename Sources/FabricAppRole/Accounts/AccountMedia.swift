package import FabricAccount
internal import FabricAPI
package import FabricCore
package import FabricMedia
package import FabricPresentation
internal import FabricNet
package import FabricRuntime
package import FabricStore
package import FabricSync
package import Foundation
internal import os

/// The media of one account as the window shows and sends it (ES 1.5): FabricMedia's repository over the account's
/// content-addressed disk cache, downloading through the request coordinator with the account's stored token (an
/// authenticated idempotent read any process may make, backbone 3.4), decoding through the process's one decode gate
/// into its one decoded-image cache, and importing this device's own staged uploads instead of downloading them again
/// (DC's `OutgoingMediaRecords`, through `StagedUploads`); and the preparer that stages a file the user sends as
/// ciphertext before the send command exists (ES 1.5.7), limited by the server's `m.upload.size` as the account's stored
/// facts hold it when the file is prepared, so a refresh's limit applies to the next file (R031).
///
/// The repository starts with the media endpoint generation of the account's stored server facts (C92, ES 1.2.5) and
/// follows every later change to them (`ServerFactsFollower`): a server that advertises v1.11 or later is asked only at
/// the authenticated endpoints, a legacy-only one at the legacy endpoints, and only while `/versions` is unknown does an
/// unrecognised authenticated read fall back once.
///
/// Nothing here runs before the first frame: the repository's work starts in the composition's running group, and
/// a subscription made earlier waits for it (ES 1.9, C83).
///
/// ```swift
/// let media = AccountMedia(account: row, environment: environment, readers: readers, feed: feed, facts: stored, shared: process.media)
/// group.addTask { await media.run(memoryPressure: MemoryPressureFeed.system()) }
/// ```
nonisolated package struct AccountMedia: Sendable {
    /// The repository.
    package let repository: MediaRepository
    /// The account's disk cache.
    package let cache: DiskMediaCache
    /// `accounts/<key>/staging/`, where the preparer stages the files the user sends.
    private let staging: AccountFolder
    /// The UI's readers, where the preparer's limit is read.
    private let readers: ReaderPool
    /// Where this process's decrypted and rewritten files live while they are used.
    package let temporary: TemporaryPlaintextArea
    /// Keeps the repository's endpoint generation on the stored server facts.
    private let follower: ServerFactsFollower
    /// The current server advertisement, shared with the download bound.
    private let advertisedMediaLimit: DownloadLimitSource

    /// The raw attachment upload limit the server advertised, if known.
    package var uploadLimit: Int64? {
        if case .advertised(let bytes) = advertisedMediaLimit.current { bytes } else { nil }
    }
    /// The account's user, whom a media message's `m.mentions` never names.
    package let user: UserId
    /// Reads a thread's latest message, which a file sent into the thread falls back to (R021, R086).
    package let threadFallback: StoredThreadFallback
    /// The process's census, where the cache, the repository's decryption and each preparer count (backbone 6.4).
    private let census: ResourceCensus

    /// The media of `account` over `environment`, reading the account's staged uploads through `readers`, starting with
    /// the endpoint generation of `facts` (the stored server facts the surface read) and following `feed` for later ones,
    /// sharing the process's decode gate and decoded images in `shared`.
    package init(
        account: RegisteredAccount, environment: RuntimeEnvironment, readers: ReaderPool, feed: ChangeFeed, facts: StoredServerFacts,
        shared: SharedMedia
    ) {
        let paths = environment.paths.account(account.key)
        let temporary = TemporaryPlaintextArea(
            root: environment.temporary.url, processID: ProcessInfo.processInfo.processIdentifier, listing: environment.temporary.listing)
        let cache = DiskMediaCache(directory: paths.mediaCache, census: environment.resources, listing: environment.temporary.listing)
        census = environment.resources
        self.cache = cache
        self.temporary = temporary
        staging = paths.stagingFolder
        self.readers = readers
        user = account.userId
        threadFallback = StoredThreadFallback(readers: readers)
        let downloadLimit = DownloadLimitSource(DownloadLimit(facts.values.mediaConfig))
        advertisedMediaLimit = downloadLimit
        let repository = MediaRepository(
            MediaDependencies(
                scope: .account(account.key), homeserver: account.userId.server, generation: facts.mediaEndpointGeneration(for: account.access),
                transfers: environment.network.transfers, cache: cache, decoded: shared.decoded, gate: shared.gate,
                outgoing: StagedUploads(records: OutgoingMediaRecords(readers: readers, staging: paths.staging), staging: paths.staging),
                temporary: temporary, time: environment.time, census: environment.resources, downloadLimit: downloadLimit))
        self.repository = repository
        follower = ServerFactsFollower(readers: readers, feed: feed, repository: repository, downloadLimit: downloadLimit, access: account.access)
    }

    /// The preparers of the next file the user sends, limited by the media configuration of the account's stored server
    /// facts as they are now (C91): a file over the server's `m.upload.size` is refused before anything is staged. A
    /// store that cannot be read now leaves the limit unknown, and the send's `checkLimits` step reads it again. Images
    /// and files go through FabricSync's core, video and audio through FabricMedia (CR-W12-60); both stage into the
    /// account's staging folder through FabricAPI's one writer.
    package func preparers() async -> MediaPreparers {
        let mediaConfig: Knowledge<MediaConfig>
        do {
            mediaConfig = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value.values.mediaConfig
        } catch {
            Log.media.error("stored server facts unreadable for an upload limit: \(cases: error)")
            mediaConfig = .unknown(.notYetLoaded)
        }
        return MediaPreparers(
            attachments: AttachmentPreparer(staging: staging, mediaConfig: mediaConfig, census: census),
            media: MediaPreparer(staging: staging, mediaConfig: mediaConfig, census: census, temporary: temporary))
    }

    /// Runs the repository's fetches, decodes and cache upkeep, purging decoded images on `memoryPressure`, and follows
    /// the stored server facts, until the calling task is cancelled. Both run as tracked children of the calling task's
    /// activity (backbone 3.7), so a manual clock sees the helper idle while both wait.
    package func run(memoryPressure: TrackedStream<MemoryPressure>) async {
        let repository = repository
        let follower = follower
        await withTrackedDiscardingTaskGroup(in: Activity.current) { group in
            group.addTask("accountMedia.repository") { await repository.run(memoryPressure: memoryPressure) }
            group.addTask("accountMedia.serverFacts") { await follower.run() }
        }
    }
}

/// Keeps a media repository's endpoint generation on the account's stored server facts (C92, ES 1.2.5): whichever
/// process owns the account records a refresh that changed them with a `serverFacts` mark, which reaches the window's
/// feed precisely from this process's owner and as a coarse record from another process's commit.
///
/// It subscribes before its first read, so a change recorded between the surface's read and this one is never missed.
nonisolated struct ServerFactsFollower: Sendable {
    /// The UI's readers.
    private let readers: ReaderPool
    /// The window's feed of the account.
    private let feed: ChangeFeed
    /// The repository it keeps current.
    private let repository: MediaRepository
    /// The account's access, which decides a guest's generation (ES 1.2.7).
    private let access: AccountAccess
    /// The download limit it keeps on the facts' `m.upload.size` (hostile-input audit A11).
    private let downloadLimit: DownloadLimitSource

    /// A follower of the facts `readers` read, woken by `feed`, applying them to `repository` and `downloadLimit` for an
    /// account of `access`.
    init(readers: ReaderPool, feed: ChangeFeed, repository: MediaRepository, downloadLimit: DownloadLimitSource, access: AccountAccess) {
        self.readers = readers
        self.feed = feed
        self.repository = repository
        self.downloadLimit = downloadLimit
        self.access = access
    }

    /// Applies the stored facts now and after every change to them, until the calling task is cancelled.
    func run() async {
        let subscription = feed.subscribe([.serverFacts])
        await apply()
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            await apply()
        }
    }

    /// Reads the stored facts once and hands their generation to the repository and their upload limit to the downloads;
    /// a failed read keeps the current ones.
    private func apply() async {
        do {
            let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            await repository.useEndpointGeneration(stored.mediaEndpointGeneration(for: access))
            downloadLimit.use(DownloadLimit(stored.values.mediaConfig))
        } catch {
            Log.media.error("stored server facts unreadable for media: \(cases: error)")
        }
    }
}

/// The decoding the process's repositories share, so one budget covers every account (ES 1.5.3, 1.5.4).
nonisolated package struct SharedMedia: Sendable {
    /// Decoded images, by display size.
    package let decoded: DecodedImageCache
    /// At most four decodes at once.
    package let gate: DecodeGate

    /// A new cache, counted in `census`, and gate.
    package init(census: ResourceCensus = .standalone()) {
        decoded = DecodedImageCache(census: census)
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

    /// The staged ciphertext uploaded to `uri` and how it went up, as DC knows it.
    package func stagedFile(for uri: MxcUri) async -> Knowledge<OwnUpload> {
        switch await records.stagedFile(for: uri) {
        case .known(let held):
            let upload = held.staged
            return .known(
                OwnUpload(
                    staged: StagedCiphertext(
                        file: StagedFile(url: upload.url(in: staging), byteCount: UInt64(clamping: upload.size), contentType: upload.mimeType),
                        encryption: upload.encryption),
                    sent: OwnUploadForm(recorded: held.mode)))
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

/// Maps the recorded upload mode to the bytes the server holds.
extension OwnUploadForm {
    /// What the server received, as a hold recorded it: nil (a version 1 hold) and an undecided mode say nothing.
    nonisolated package init(recorded mode: UploadMode?) {
        switch mode {
        case .plaintext: self = .plaintext
        case .ciphertext: self = .ciphertext
        case .undecided, .none: self = .unrecorded
        }
    }
}

/// The two halves of a send's preparation with one upload limit (ES 1.5.7, CR-W12-60): FabricSync's core, asked first,
/// and FabricMedia's video and audio branch.
nonisolated package struct MediaPreparers: Sendable {
    /// Images and other files (the core the agent shares).
    package let attachments: AttachmentPreparer
    /// Video and audio (AVFoundation).
    package let media: MediaPreparer
}
