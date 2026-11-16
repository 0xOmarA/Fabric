package import FabricAPI
package import FabricCore
internal import Synchronization

/// What the repository talks to.
package struct MediaDependencies: Sendable {
    /// The account whose credentials downloads use.
    package let scope: RequestScope
    /// The account's homeserver, so media of other servers is attributed to their breakers.
    package let homeserver: ServerName
    /// The media endpoint family from the persisted server facts.
    package let generation: MediaEndpointGeneration
    /// Downloads (FabricNet's coordinator).
    package let transfers: any TransferSender
    /// The account's disk cache.
    package let cache: DiskMediaCache
    /// Decoded images.
    package let decoded: DecodedImageCache
    /// At most four decodes at once.
    package let gate: DecodeGate
    /// Fabric's own staged uploads (DC).
    package let outgoing: any OutgoingMediaReader
    /// Where decrypted files go.
    package let temporary: TemporaryPlaintextArea
    /// The clocks.
    package let time: TimeSource
    /// The composition's census, where decryption counts its chunks and open files (backbone 6.4).
    package let census: ResourceCensus
    /// The most one download may hold, the server's advertised upload limit as the stored facts say now.
    package let downloadLimit: DownloadLimitSource

    /// The dependencies of one account's repository.
    package init(
        scope: RequestScope, homeserver: ServerName, generation: MediaEndpointGeneration, transfers: any TransferSender,
        cache: DiskMediaCache, decoded: DecodedImageCache, gate: DecodeGate, outgoing: any OutgoingMediaReader,
        temporary: TemporaryPlaintextArea, time: TimeSource, census: ResourceCensus = .standalone(),
        downloadLimit: DownloadLimitSource = DownloadLimitSource(.unadvertised)
    ) {
        self.census = census
        self.downloadLimit = downloadLimit
        self.scope = scope
        self.homeserver = homeserver
        self.generation = generation
        self.transfers = transfers
        self.cache = cache
        self.decoded = decoded
        self.gate = gate
        self.outgoing = outgoing
        self.temporary = temporary
        self.time = time
    }
}

/// The server's limit on one download as it stands now (hostile-input audit A11): the composition sets it from the
/// stored server facts and again whenever they change; every download the repository starts takes the current one.
package final class DownloadLimitSource: Sendable {
    /// The current limit.
    private let limit: Mutex<DownloadLimit>

    /// A source starting at `limit`.
    package init(_ limit: DownloadLimit) {
        self.limit = Mutex(limit)
    }

    /// The limit now.
    package var current: DownloadLimit {
        limit.withLock { $0 }
    }

    /// Replaces the limit.
    package func use(_ newLimit: DownloadLimit) {
        limit.withLock { $0 = newLimit }
    }
}

/// One view's subscription to one resource.
package struct MediaSubscription: Sendable {
    /// Its identity.
    package let id: SubscriptionID
    /// What it asked for.
    package let request: MediaRequest
    /// The states, newest kept when the view falls behind; finishes on `release`.
    package let states: TrackedStream<MediaFetchState>
}

extension FetchRecord {
    /// Whether the record holds nothing worth keeping once nobody wants the resource: no failure whose
    /// retry rule must survive and no deferred budget.
    var isDisposable: Bool {
        switch phase {
        case .idle, .cached: true
        case .running, .failed, .deferred: false
        }
    }
}
