import FabricAPI
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation

/// What a `PipelineOwner` registers beyond DC's applier, and the sender every kind of it and its engine use.
///
/// The notification and sync-batch matrices only apply responses: the kinds DC's applier and EI's ingest create
/// intents of are registered so the creation succeeds, and nothing runs them. C10's matrix runs the owner's intents:
/// the key upload a low one-time-key count asks for, the key shares and to-device requests of an encrypted send, and
/// the send itself, so its owner registers EI's outbound kinds and DC's send pipeline with its command handlers, all
/// on the incarnation's manual clock, and sends through a sender that marks each effect request's delivery and
/// application as crash boundaries (`EffectsSender`).
enum PipelineWiring: Sendable {
    /// DC's applier's kinds only.
    case ingest
    /// Those, EI's key, claim, to-device, repair and share-completion kinds and DC's send pipeline with its handlers;
    /// every request goes through the sender `wrap` makes of the server's.
    case effects(wrap: @Sendable (MemoryHomeserverSender) -> any RequestSender)

    /// The sender the owner's kinds, engines and reads use.
    func sender(over base: MemoryHomeserverSender) -> any RequestSender {
        switch self {
        case .ingest: base
        case .effects(let wrap): wrap(base)
        }
    }

    /// The registry the owner runs, `ingest` (DC's applier's kinds) completed as the wiring says, and its handlers.
    func registrations(over ingest: IntentKindRegistry, _ parts: PipelineWiringParts) throws -> PipelineRegistrations {
        switch self {
        case .ingest:
            return PipelineRegistrations(kinds: ingest, handlers: CommandHandlerRegistry())
        case .effects:
            return try Self.effects(over: ingest, parts)
        }
    }

    /// EI's outbound kinds over `ingest`, then the send pipeline over the result, its handlers over the complete
    /// registry (the order `SendPipeline` asks for). The custody mirror is always written and the gate confirmed;
    /// sharing follows `crossSignedOrIdentityless`, so bob's device, which has no cross-signing identity, receives keys.
    private static func effects(over ingest: IntentKindRegistry, _ parts: PipelineWiringParts) throws -> PipelineRegistrations {
        let own = parts.own
        let sender = parts.sender
        let custody = OpenEffectsCustody()
        var kinds = ingest
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: parts.readers))
        try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let homeserver = PipelineHomeserverClock()
        let encryption = EncryptionContext(
            device: own, facts: DataCoreRoomFacts(account: own.user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: homeserver,
            time: parts.time)
        try kinds.register(CompleteSharesKind(context: encryption, creator: IntentCreator(kinds: kinds)))
        let staging = parts.store.paths.staging
        let temporary = parts.store.paths.directory.appending(path: "plaintext")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let verification = VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: homeserver, room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryption, kinds: kinds))
        let context = SendContext(
            device: own, sender: sender, transfers: NoEffectsTransfers(), facts: DataCoreRoomFacts(account: own.user),
            encryption: EncryptionService(context: encryption, creator: IntentCreator(kinds: kinds)), verification: verification, custody: custody,
            readers: parts.readers, feed: parts.feed, staging: staging, temporary: TemporaryPlaintextRoot(url: temporary),
            uploadLimit: UnknownEffectsUploadLimit(), versions: UnknownEffectsVersions(), homeserverClock: homeserver, time: parts.time)
        let pipeline = SendPipeline(context: context)
        try pipeline.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        return PipelineRegistrations(kinds: kinds, handlers: handlers)
    }
}

/// What a wiring builds its kinds from: the owner's device, sender, store, readers, feed and clocks.
struct PipelineWiringParts: Sendable {
    /// The account's device.
    let own: OwnDevice
    /// The sender of every kind.
    let sender: any RequestSender
    /// The account store.
    let store: StoreLocation
    /// The owner's readers.
    let readers: ReaderPool
    /// The owner's change feed.
    let feed: ChangeFeed
    /// The incarnation's clocks.
    let time: TimeSource
}

/// The kinds and handlers an owner registered.
struct PipelineRegistrations: Sendable {
    /// Every intent kind.
    let kinds: IntentKindRegistry
    /// Every command handler.
    let handlers: CommandHandlerRegistry
}

/// The custody of a device whose identity gate is confirmed and whose Keychain mirror is always written (EI 1.7):
/// nothing outbound waits for it.
struct OpenEffectsCustody: SendCustody {
    /// Always writable.
    func availability() -> MirrorAvailability {
        .writable
    }

    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// Media transfers of an owner that sends text only: none may happen, and one that does fails as cancelled.
struct NoEffectsTransfers: TransferSender {
    /// Refused.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        throw .cancelled
    }

    /// Refused.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        throw .cancelled
    }
}

/// A server that states no upload limit; the owner sends text only.
struct UnknownEffectsUploadLimit: UploadLimitSource {
    /// Unknown.
    func uploadLimit(in txn: borrowing WriteTransaction) -> UploadLimit {
        .unknown
    }
}

/// The server's versions as an owner that never joins knows them: not loaded.
struct UnknownEffectsVersions: SupportedVersionsReading {
    /// Unknown.
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        .unknown(.notYetLoaded)
    }
}
