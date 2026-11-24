package import AppKit
package import FabricAPI
package import FabricCore
package import FabricMedia
package import FabricPresentation
package import FabricSync

/// The link previews of one timeline (ES 1.5.8, DESIGN C42): which messages near the viewport ask for previews, the
/// cards that came back, and the ones the person hid.
///
/// A message row within one screen of the viewport asks `PreviewPolicy` with the room's encryption, the account's
/// access and the person's settings; each permitted link is asked of the source once (the repository keeps answers and
/// shares requests), its image fetched through the media pipeline, and the row's cards are handed over in one piece once
/// every link of the batch settles. Retrying one link keeps any cards that other links have already returned. Nothing is reserved while they load and nothing is shown for a link whose preview
/// failed, came back empty or was hidden: a row without a card is the row it was. Rows far from the viewport never ask.
///
/// A row whose link failed for a reason that may pass (`LinkPreviewOutcome.mayPass`: a timeout, a 502 from the server's
/// own fetch of the page, no network) asks again after 2 s, 4 s, 8 s and so on of `clock`, capped at 600 s, while it is
/// within one screen of the viewport; a row that came due away from it asks when it comes near again. Nothing is asked
/// for a message nobody is near, and the repository's pause of the same length bounds the requests whatever asks.
///
/// ```swift
/// let previews = TimelineLinkPreviews(source: source, settings: settings, hidden: hidden, clock: time.continuous)
/// previews.onCards = { row in timeline.previewsArrived(for: row) }
/// previews.viewportChanged(frames: frames, viewport: visible, room: .unencrypted, access: .member)
/// ```
package final class TimelineLinkPreviews {
    /// Screens beyond the viewport within which messages ask for previews.
    package static let nearScreens: CGFloat = 1

    /// Where previews and their images come from.
    private let source: any LinkPreviewSource
    /// The person's settings.
    private let settings: LinkPreviewSettingsSource
    /// The previews the person hid.
    private let hidden: any LinkPreviewHiding
    /// The asks per row.
    private var rows: [TimelineRowID: RowPreviews] = [:]
    /// Distinguishes edited or reopened rows from earlier reads for the same URLs.
    private var generation: UInt64 = 0
    /// The scope in which the current rows were last admitted.
    private var permission: Permission?
    /// In-flight fetch or retry for each still-admitted row.
    private var work: [TimelineRowID: ModelTask] = [:]
    /// The tasks fetching previews.
    private let tasks: ModelTasks
    /// The rows' retries waiting out their backoff, apart from the fetches so `untilSettled` never waits for one.
    private let retries: ModelTasks
    /// The clock the retries wait on.
    private let clock: any Clock<Duration>
    /// The message rows within one screen of the viewport at its last change.
    private var near: Set<TimelineRowID> = []
    /// Where a row's cards go once they arrived or changed (the timeline measures the row again, keeping the reading
    /// position).
    package var onCards: (TimelineRowID) -> Void = { _ in }
    /// Counts for tests and diagnostics.
    package private(set) var statistics = LinkPreviewStatistics()

    /// Previews from `source` under `settings`, without the ones in `hidden`, a failed link asked again on `clock`;
    /// tasks counted in `census`.
    package init(
        source: any LinkPreviewSource, settings: LinkPreviewSettingsSource, hidden: any LinkPreviewHiding, clock: any Clock<Duration>,
        census: ResourceCensus = .standalone()
    ) {
        self.source = source
        self.settings = settings
        self.hidden = hidden
        self.clock = clock
        tasks = ModelTasks(census: census)
        retries = ModelTasks(census: census)
    }

    /// The ordered cards `row` shows now, including cards held through a retry.
    package func cards(for row: TimelineRowID) -> [LinkPreviewCard] {
        rows[row]?.cards ?? []
    }

    /// The fetches and waiting retries running now (tests).
    package var runningTasks: Int {
        tasks.count + retries.count
    }

    /// Returns once no fetch runs, every row's cards handed over (tests), or when the calling task is cancelled.
    package func untilSettled() async {
        _ = await tasks.untilRunning(atMost: 0)
    }

    /// The rows' retries waiting out their backoff now (tests).
    package var retriesWaiting: Int {
        retries.count
    }

    /// Returns once at most `count` retries wait out their backoff (tests): a retry whose backoff passed has asked again
    /// or marked its row due by then.
    package func untilRetries(atMost count: Int) async {
        _ = await retries.untilRunning(atMost: count)
    }

    /// The room and account policy that can admit a preview.
    nonisolated package struct Scope: Equatable {
        /// The authoritative room encryption state.
        package let room: PreviewRoomEncryption
        /// A room-level override.
        package let roomSetting: RoomPreviewSetting
        /// Whether the account's token permits previews.
        package let access: TokenAccess

        /// All policy facts for the current timeline.
        package init(room: PreviewRoomEncryption, roomSetting: RoomPreviewSetting, access: TokenAccess) {
            self.room = room
            self.roomSetting = roomSetting
            self.access = access
        }
    }

    /// Withdraws obsolete cards before the host measures its replacement rows. It does not request work for offscreen rows.
    package func reconcile(_ items: [TimelineItem], scope: Scope) -> Set<TimelineRowID> {
        var changed = adopt(scope)
        guard !rows.isEmpty else { return changed }
        var missing = Set(rows.keys)
        for item in items where missing.remove(item.id) != nil {
            if reconcile(item) {
                changed.insert(item.id)
            }
        }
        for row in missing {
            if remove(row) { changed.insert(row) }
        }
        return changed
    }

    /// Asks for permitted links within one screen and revalidates cached requests when the room policy changes.
    package func viewportChanged(
        frames: [RowFrame], viewport: NSRect, room: PreviewRoomEncryption, roomSetting: RoomPreviewSetting = .allowed, access: TokenAccess
    ) {
        var changed = adopt(Scope(room: room, roomSetting: roomSetting, access: access))
        let near = viewport.insetBy(dx: 0, dy: -viewport.height * Self.nearScreens)
        let visible = frames.filter { $0.rect.intersects(near) }
        self.near = Set(visible.map(\.item.id))
        for frame in visible {
            if reconcile(frame.item) {
                changed.insert(frame.item.id)
            }
            startIfReady(for: frame.item.id)
        }
        changed.forEach(onCards)
    }

    /// Adopts a new policy before considering a cached card or starting a request.
    private func adopt(_ scope: Scope) -> Set<TimelineRowID> {
        let current = Permission(scope: scope, settings: settings.settings)
        guard current != permission else { return [] }
        permission = current
        let shown = Set(rows.compactMap { row, previews in previews.cards.isEmpty ? nil : row })
        releaseAll()
        return shown
    }

    /// Keeps only cards corresponding to the current body and the current permission.
    private func reconcile(_ item: TimelineItem) -> Bool {
        let row = item.id
        guard let permission, case .message(let message) = item.content, case .request(let permits) = permission.decision(for: message) else {
            return remove(row)
        }
        let urls = permits.all.map(\.url)
        guard rows[row]?.urls != urls || rows[row]?.event != message.header.event else { return false }
        let previous = rows[row]
        work.removeValue(forKey: row)?.cancel()
        let surviving = previous?.event == message.header.event ? previous?.cards ?? [] : []
        let held = urls.compactMap { url in surviving.first { $0.url == url } }
        let known = Set(held.map(\.url))
        let remaining = permits.all.filter { !known.contains($0.url) }
        generation &+= 1
        rows[row] = RowPreviews(event: message.header.event, urls: urls, generation: generation, cards: held, state: .unasked(remaining))
        return (previous?.cards.map(\.url) ?? []) != held.map(\.url)
    }

    /// Drops a denied row's cards and cancels its fetch or retry.
    private func remove(_ row: TimelineRowID) -> Bool {
        work.removeValue(forKey: row)?.cancel()
        return rows.removeValue(forKey: row).map { !$0.cards.isEmpty } ?? false
    }

    /// Hides the preview of `url` under `row`'s message for good.
    package func hide(_ url: PreviewURL, in row: TimelineRowID) {
        guard var current = rows[row], current.cards.contains(where: { $0.url == url }) else { return }
        hidden.hide(url, of: current.event)
        current.cards.removeAll { $0.url == url }
        rows[row] = current
        statistics.hidden += 1
        onCards(row)
    }

    /// Forgets every row (the timeline was hidden or shows another room).
    package func releaseAll() {
        rows.removeAll()
        near.removeAll()
        work.removeAll()
        tasks.cancelAll()
        retries.cancelAll()
    }

    /// Starts one batch without replacing any of the row's current cards.
    private func ask(_ permits: [PreviewPermit], for row: TimelineRowID, failures: Int) {
        guard let current = rows[row] else { return }
        guard !permits.isEmpty else {
            rows[row]?.state = .settled
            return
        }
        let event = current.event
        let generation = current.generation
        rows[row]?.state = .loading
        statistics.asks += 1
        let source = source
        let hidden = hidden
        work[row] = tasks.spawnCancellable { [weak self] in
            var cards: [LinkPreviewCard] = []
            var retry: [PreviewPermit] = []
            for permit in permits where !hidden.isHidden(permit.url, of: event) {
                guard !Task.isCancelled else { return }
                let outcome = await source.preview(permit)
                guard !Task.isCancelled else { return }
                guard case .preview(let preview) = outcome else {
                    if outcome.mayPass { retry.append(permit) }
                    continue
                }
                let image = await preview.image.asyncMap { await source.image(of: $0) } ?? nil
                guard !Task.isCancelled else { return }
                cards.append(LinkPreviewCard(preview, image: image))
            }
            self?.arrived(cards, retry: retry, for: row, generation: generation, failures: failures)
        }
    }

    /// Merges the batch and invalidates the native row only when its ordered collection changed.
    private func arrived(
        _ cards: [LinkPreviewCard], retry: [PreviewPermit], for row: TimelineRowID, generation: UInt64, failures: Int
    ) {
        guard let current = rows[row], current.generation == generation, case .loading = current.state else { return }
        work.removeValue(forKey: row)
        let fresh = cards.filter { !hidden.isHidden($0.url, of: current.event) }
        let merged = current.cards + fresh
        let ordered = current.urls.compactMap { url in merged.first { $0.url == url } }
        rows[row]?.cards = ordered
        rows[row]?.state = .settled
        if !retry.isEmpty {
            scheduleRetry(retry, for: row, generation: generation, failures: min(failures + 1, 30))
        }
        if ordered.map(\.url) != current.cards.map(\.url) {
            statistics.cardsShown += fresh.count
            onCards(row)
        }
    }

    /// Waits out the batch's backoff for the links that still need a read.
    private func scheduleRetry(_ permits: [PreviewPermit], for row: TimelineRowID, generation: UInt64, failures: Int) {
        rows[row]?.state = .waiting
        let delay = RetryPolicy.backoff(profile: .bestEffort, attempt: (try? RetryAttempt(failures)) ?? .first, jitter: .none)
        let clock = clock
        work[row] = retries.spawnCancellable { [weak self] in
            do {
                try await clock.sleep(for: delay)
            } catch {
                return
            }
            guard let self, let current = self.rows[row], current.generation == generation, case .waiting = current.state else { return }
            self.work.removeValue(forKey: row)
            self.rows[row]?.state = .due(failures, permits)
            self.startIfReady(for: row)
        }
    }

    /// The viewport starts eligible initial reads and retries that already reached their deadline.
    private func startIfReady(for row: TimelineRowID) {
        guard near.contains(row), let state = rows[row]?.state else { return }
        switch state {
        case .unasked(let permits): ask(permits, for: row, failures: 0)
        case .due(let failures, let permits):
            statistics.retries += 1
            ask(permits, for: row, failures: failures)
        case .loading, .settled, .waiting:
            break
        }
    }

    /// The same policy decides which rows may keep their cards and which requests may start.
    private struct Permission: Equatable {
        /// The current room and account facts.
        let scope: Scope
        /// The person's current preview setting.
        let settings: LinkPreviewSettings

        /// The decision for the current body, including edits that leave no permitted links.
        func decision(for message: MessageItem) -> PreviewDecision {
            PreviewPolicy.decide(
                room: scope.room, settings: settings, roomSetting: scope.roomSetting, access: scope.access, links: MessageLinks.links(in: message.document))
        }
    }
}

/// What one row asked for and what it can keep drawing during further reads.
private struct RowPreviews {
    /// The owning message.
    let event: EventId
    /// The allowed URLs in message order.
    let urls: [PreviewURL]
    /// The generation of this permitted collection.
    let generation: UInt64
    /// The cards that are available to draw now.
    var cards: [LinkPreviewCard]
    /// The next read, if any.
    var state: ReadState

    /// The pending read only concerns unresolved links.
    enum ReadState {
        /// These new permits can be read when the row comes within range.
        case unasked([PreviewPermit])
        /// The initial or retry batch is in flight.
        case loading
        /// Every link that could settle has done so.
        case settled
        /// Some links still have a scheduled backoff.
        case waiting
        /// The timer passed. The next viewport arrival may ask again.
        case due(Int, [PreviewPermit])
    }
}

/// An asynchronous map of an optional, for the preview fetch.
extension Optional {
    /// The value mapped by an asynchronous `transform`, or nil.
    fileprivate func asyncMap<Mapped>(_ transform: (Wrapped) async -> Mapped) async -> Mapped? {
        guard let self else {
            return nil
        }
        return await transform(self)
    }
}

/// Where the timeline's previews come from: the account's media repository in the app, a script in tests.
package protocol LinkPreviewSource: AnyObject {
    /// The homeserver's preview of a permitted link.
    func preview(_ permit: PreviewPermit) async -> LinkPreviewOutcome
    /// The decoded image of a preview, once the media pipeline settled it; nil when it could not be loaded.
    func image(of image: PreviewImage) async -> CGImage?
}

/// The previews the person hid, one per message and link, kept across launches.
package protocol LinkPreviewHiding: AnyObject {
    /// Whether the preview of `url` under `event` was hidden.
    func isHidden(_ url: PreviewURL, of event: EventId) -> Bool
    /// Hides the preview of `url` under `event`.
    func hide(_ url: PreviewURL, of event: EventId)
}

/// The person's link preview settings as the timelines read them: one per window, changed by Settings.
package final class LinkPreviewSettingsSource {
    /// The settings now.
    package var settings: LinkPreviewSettings

    /// Settings starting at `settings`.
    package init(_ settings: LinkPreviewSettings = .standard) {
        self.settings = settings
    }
}

/// Counts of one timeline's previews, so tests check the asks with numbers.
nonisolated package struct LinkPreviewStatistics: Sendable, Equatable {
    /// Rows that asked for previews, retries included.
    package var asks = 0
    /// Asks of rows whose link had failed for a reason that may pass.
    package var retries = 0
    /// Cards handed to rows.
    package var cardsShown = 0
    /// Previews the person hid.
    package var hidden = 0
}

/// The preview policy's room encryption from the room's capabilities.
extension PreviewRoomEncryption {
    /// The preview policy's view of a room's capability encryption.
    package init(_ encryption: CapabilityEncryption) {
        switch encryption {
        case .encrypted: self = .encrypted
        case .unencrypted: self = .unencrypted
        case .unknown: self = .unknown
        }
    }
}
