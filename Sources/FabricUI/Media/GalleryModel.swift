package import FabricCore
package import FabricE2EE
package import FabricPresentation
package import FabricStore
package import FabricMedia
internal import FabricSync

/// Everything a gallery of one account reads from: built once per account by the composition root, like the
/// timeline's context.
package struct GalleryContext {
    /// This device of the account: its user marks authorship, the device decides decrypted entries' authenticity.
    package let own: OwnDevice
    /// The reader hop.
    package let reader: any SnapshotReading
    /// The account store's change feed.
    package let feed: ChangeFeed
    /// Where frames come from.
    package let scheduler: any FrameScheduling
    /// Where history is asked for.
    package let pagination: any PaginationRequesting
    /// Where the bytes of redacted files are evicted.
    package let eviction: any MediaEvicting
    /// The formatter of times and days.
    package let formatter: TimeFormatter

    /// A context from its parts.
    package init(
        own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling,
        pagination: any PaginationRequesting, eviction: any MediaEvicting, formatter: TimeFormatter
    ) {
        self.own = own
        self.reader = reader
        self.feed = feed
        self.scheduler = scheduler
        self.pagination = pagination
        self.eviction = eviction
        self.formatter = formatter
    }
}

/// A room's media gallery (MEDIA-09; ES 1.5, 1.8.1): the unredacted files of the room's stored timeline, newest
/// first, extended through DC's gap machinery, with redacted files' cached bytes evicted.
///
/// The model owns a live query over `GalleryDefinition`, so the gallery updates through the same per-frame
/// pipeline as every list and shows exactly what the store holds: a file appears when its event is stored and
/// leaves when its redaction is applied, in the same update. While the oldest scanned row is a gap the model asks
/// DC's pagination controller to fill it, one request at a time, and carries on with the next gap until the start
/// of history, a failure, or the server's "unavailable"; a failure or an unavailable gap waits for the user's
/// `loadOlder()`. A file that was listed and is then reported redacted has its content URIs evicted from the
/// media cache once.
///
/// ```swift
/// let gallery = GalleryModel(context: context, room: room)
/// collection.show(gallery.content)
/// gallery.setFilter(.images)
/// ```
package final class GalleryModel {
    /// How many rows one history request asks DC to add: the gallery needs old messages, not visible ones, so it
    /// asks for a full window per request.
    package static let pageTarget = 400

    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<GalleryDefinition>
    /// Where history is asked for.
    private let pagination: any PaginationRequesting
    /// Where evictions go.
    private let eviction: any MediaEvicting
    /// The pagination and eviction tasks.
    private let tasks = ModelTasks()
    /// What the gallery shows.
    private var storedContent = GalleryContent.loading
    /// Files & links reads a superset once. A filter only changes the projection of that same version.
    private var localFilter: GalleryFilter = .all
    /// How many answers of the query were applied, so a caller can tell a new answer from the one shown before a filter change.
    package private(set) var answers = 0
    /// The backward history request.
    private var storedBackward = PaginationActivity.idle
    /// The files listed so far.
    private var listed = ListedFiles()
    /// The evictions that ended, in order.
    private var storedEvictions: [EvictionOutcome] = []
    /// The store version of the gallery shown when the last history request was issued: the model carries on
    /// to the next gap only once a read newer than that has arrived, so a request that placed nothing ends the
    /// chain instead of repeating itself.
    private var issuedAt: StoreVersion?
    private var defersHistory: Bool
    /// A deeper scan of local history is running. Repeated presses must not replace it with a longer one.
    package private(set) var scanningOlder = false
    /// Told after every change of what the model shows (the content, the backward request, an eviction), so a view
    /// can redraw and a test can wait on the change; the model never retains what it calls. FabricUI draws from
    /// this callback instead of Observation, which backbone 1.1 does not list among its frameworks.
    package var onUpdate: (@MainActor () -> Void)?

    /// The gallery of `room`, listing every kind.
    package init(
        context: GalleryContext, room: RoomId, filter: GalleryFilter = .all, startImmediately: Bool = false, defersHistory: Bool = false,
        includesLinks: Bool = false
    ) {
        self.room = room
        self.defersHistory = defersHistory
        pagination = context.pagination
        eviction = context.eviction
        query = LiveQuery(
            definition: GalleryDefinition(own: context.own),
            parameters: GalleryParameters(room: room, filter: filter, depth: .initial, formatter: context.formatter, includesLinks: includesLinks),
            reader: context.reader, feed: context.feed, scheduler: context.scheduler)
        query.start(readImmediately: startImmediately, preparing: defersHistory) { [weak self] application in
            self?.applied(application)
        }
    }

    /// Retain just the room tab's initial local listing. Never keep a deep scan, an
    /// in-flight page request or a failed listing solely for a future visit.
    package func holdForReopening() -> Bool {
        guard case .loaded = storedContent, case .idle = storedBackward,
            query.parameters.depth == .initial, query.parameters.filter == .all else { return false }
        onUpdate = nil
        localFilter = .all
        defersHistory = true
        query.holdUpdates()
        return true
    }

    /// History sync has settled. Warm an invalidated local listing without following gaps.
    package func refreshPreparation() {
        if defersHistory, !query.refreshPrepared() { storedContent = .loading }
    }

    /// Lets a prepared gallery follow its gaps once the person opens it.
    package func openPrepared() {
        guard defersHistory else { return }
        defersHistory = false
        if !query.openPrepared() { storedContent = .loading }
        continueHistory()
    }

    /// What the gallery shows.
    package var content: GalleryContent {
        guard localFilter != .all else { return storedContent }
        switch storedContent {
        case .loaded(let output, let version): return .loaded(output.filtered(by: localFilter), version)
        case .failedKeeping(let output, let version, let failure): return .failedKeeping(output.filtered(by: localFilter), version, failure)
        case .loading, .failed: return storedContent
        }
    }

    /// The backward history request.
    package var backward: PaginationActivity {
        storedBackward
    }

    /// How each eviction of a redacted file ended, in order.
    package var evictions: [EvictionOutcome] {
        storedEvictions
    }

    /// The kinds listed now.
    package var filter: GalleryFilter {
        query.parameters.filter == .all ? localFilter : query.parameters.filter
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count + query.runningTasks
    }

    /// The tasks the model's query owns: its listener and any running read (tests). A running read asks for a frame
    /// when it ends, so a test driving frames by hand knows one is coming while this exceeds the listener alone.
    package var queryTasks: Int {
        query.runningTasks
    }

    /// Returns once the model's own history requests and evictions have ended, the ones they start included, at once
    /// when none runs (tests). None of them waits for a frame, so a test that runs no frames meanwhile still sees them
    /// end; with nothing else pending, the model has then reached its last state.
    package func settled() async {
        await tasks.settled()
    }

    /// Lists another set of kinds.
    package func setFilter(_ filter: GalleryFilter) {
        guard self.filter != filter else { return }
        if query.parameters.includesLinks, query.parameters.filter == .all {
            localFilter = filter
            onUpdate?()
            return
        }
        query.update(query.parameters.filtered(by: filter), readImmediately: true)
    }

    /// Continues the search through older messages: fills the gap at the top, or lets the next read walk deeper
    /// when the scan budget ended first.
    package func loadOlder() {
        guard !scanningOlder, case .loaded(let output, let version) = storedContent else {
            return
        }
        switch output.older {
        case .gap(let gap): requestHistory(gap, shownAt: version)
        case .stored:
            scanningOlder = true
            query.update(query.parameters.scanning(query.parameters.depth.deeper), readImmediately: true)
            onUpdate?()
        case .boundary, .nothingStored: return
        }
    }

    /// Reads again at the next frame (after a failure).
    package func refresh() {
        query.refresh()
    }

    /// Asks DC to fill `gap`, unless a backward request is in flight.
    private func requestHistory(_ gap: HistoryGap, shownAt version: StoreVersion) {
        guard case .idle = storedBackward, let target = try? VisibleItemTarget(Self.pageTarget) else {
            return
        }
        issuedAt = version
        setBackward(.loading(gap))
        let pagination = pagination
        tasks.spawn { [weak self] in
            let result = await pagination.paginate(gap.demand(target: target))
            self?.paginated(result, gap: gap)
        }
    }

    /// Takes the end of a history request; the pages themselves arrive as commits, and the next application
    /// continues with the next gap.
    private func paginated(_ result: PaginationResult, gap: HistoryGap) {
        setBackward(PaginationActivity.after(result, of: gap))
        continueHistory()
    }

    /// Carries on filling when the shown gallery still ends at a gap, the last request ended without failing, and
    /// a read newer than the one the last request was issued at has arrived, which means the request placed
    /// something.
    private func continueHistory() {
        guard !defersHistory, case .idle = storedBackward, case .loaded(let output, let version) = storedContent, case .gap = output.older else {
            return
        }
        if let issuedAt, version <= issuedAt {
            return
        }
        loadOlder()
    }

    /// Replaces the backward request state.
    private func setBackward(_ activity: PaginationActivity) {
        storedBackward = activity
        onUpdate?()
    }

    /// Takes one application of the query: shows it, and evicts the files it reports redacted.
    private func applied(_ application: FabricPresentation.QueryApplication<GalleryOutput>) {
        scanningOlder = false
        let next: GalleryContent =
            switch (application, storedContent) {
            case (.output(let output, let version), _): .loaded(output, version)
            case (.failure(let failure), .loaded(let output, let version)): .failedKeeping(output, version, failure)
            case (.failure(let failure), .failedKeeping(let output, let version, _)): .failedKeeping(output, version, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        storedContent = next
        answers += 1
        onUpdate?()
        guard case .output(let output, _) = application else {
            return
        }
        evict(listed.settle(listing: output.entries, redacted: output.redacted))
        continueHistory()
    }

    /// Evicts the cached bytes of redacted files; the outcome is recorded when the eviction ends.
    private func evict(_ uris: [MxcUri]) {
        guard !uris.isEmpty else {
            return
        }
        let eviction = eviction
        tasks.spawn { [weak self] in
            let outcome: EvictionOutcome
            do throws(MediaStorageFailure) {
                try await eviction.evict(uris)
                outcome = .evicted(uris)
            } catch {
                outcome = .failed(uris, error)
            }
            self?.recorded(outcome)
        }
    }

    /// Records how an eviction ended.
    private func recorded(_ outcome: EvictionOutcome) {
        storedEvictions.append(outcome)
        onUpdate?()
    }
}

/// What a gallery shows.
package enum GalleryContent {
    /// The first read has not finished.
    case loading
    /// The files, read at a store version.
    case loaded(GalleryOutput, StoreVersion)
    /// The last read failed; the files before it stay shown.
    case failedKeeping(GalleryOutput, StoreVersion, StoreFailure)
    /// The first read failed: a visible error state.
    case failed(StoreFailure)

    /// The entries shown, empty while loading or after a first failure.
    package var entries: [GalleryEntry] {
        switch self {
        case .loaded(let output, _), .failedKeeping(let output, _, _): output.entries
        case .loading, .failed: []
        }
    }

    /// The website links in the current scan.
    package var links: [GalleryLink] {
        switch self {
        case .loaded(let output, _), .failedKeeping(let output, _, _): output.links
        case .loading, .failed: []
        }
    }
}

/// How the eviction of one redacted file's bytes ended.
nonisolated package enum EvictionOutcome: Equatable {
    /// These URIs were evicted from the cache.
    case evicted([MxcUri])
    /// Evicting these URIs failed on the cache's storage; the bytes of a redacted file may remain until the
    /// launch sweep or the next eviction.
    case failed([MxcUri], MediaStorageFailure)
}
