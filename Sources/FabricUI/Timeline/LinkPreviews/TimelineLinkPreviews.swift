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
/// every link of the message settled. Nothing is reserved while they load and nothing is shown for a link whose preview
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

    /// The cards `row` shows now: none while its previews load, and none it hid.
    package func cards(for row: TimelineRowID) -> [LinkPreviewCard] {
        switch rows[row] {
        case .shown(_, _, let cards)?, .retrying(_, _, let cards, _)?: cards
        case .loading?, nil: []
        }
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

    /// Asks for the previews of the message rows within one screen of `viewport` in a room of `room` encryption, for an
    /// account whose token has `access`. A row asks again when its links changed (an edit), never for links it asked
    /// for already.
    package func viewportChanged(
        frames: [RowFrame], viewport: NSRect, room: PreviewRoomEncryption, roomSetting: RoomPreviewSetting = .allowed, access: TokenAccess
    ) {
        let near = viewport.insetBy(dx: 0, dy: -viewport.height * Self.nearScreens)
        let current = settings.settings
        self.near = Set(frames.filter { $0.rect.intersects(near) }.map(\.item.id))
        for frame in frames where frame.rect.intersects(near) {
            guard case .message(let message) = frame.item.content else {
                continue
            }
            let decision = PreviewPolicy.decide(
                room: room, settings: current, roomSetting: roomSetting, access: access, links: MessageLinks.links(in: message.document))
            guard case .request(let permits) = decision else {
                continue
            }
            let urls = permits.all.map(\.url)
            if let asked = rows[frame.item.id], asked.urls == urls {
                if case .retrying(_, _, _, .due(let failures)) = asked {
                    statistics.retries += 1
                    ask(permits, for: frame.item.id, event: message.header.event, failures: failures)
                }
                continue
            }
            ask(permits, for: frame.item.id, event: message.header.event, failures: 0)
        }
    }

    /// Hides the preview of `url` under `row`'s message for good: the card goes now and never comes back for that
    /// message.
    package func hide(_ url: PreviewURL, in row: TimelineRowID) {
        switch rows[row] {
        case .shown(let urls, let event, let cards)?:
            hidden.hide(url, of: event)
            rows[row] = .shown(urls, event, cards.filter { $0.url != url })
        case .retrying(let urls, let event, let cards, let retry)?:
            hidden.hide(url, of: event)
            rows[row] = .retrying(urls, event, cards.filter { $0.url != url }, retry)
        case .loading?, nil:
            return
        }
        statistics.hidden += 1
        onCards(row)
    }

    /// The settings changed: every row forgets what it asked and showed, the rows that showed cards are measured again
    /// without them, and the next viewport change asks again under the new settings.
    package func settingsChanged() {
        let shown = rows.compactMap { row, previews -> TimelineRowID? in
            switch previews {
            case .shown(_, _, let cards), .retrying(_, _, let cards, _): cards.isEmpty ? nil : row
            case .loading: nil
            }
        }
        rows.removeAll()
        tasks.cancelAll()
        retries.cancelAll()
        shown.forEach(onCards)
    }

    /// Forgets every row (the timeline was hidden or shows another room).
    package func releaseAll() {
        rows.removeAll()
        near.removeAll()
        tasks.cancelAll()
        retries.cancelAll()
    }

    /// Starts fetching `permits` for `row`, the row of `event`, after `failures` asks in a row met a failure that may pass.
    private func ask(_ permits: PreviewPermits, for row: TimelineRowID, event: EventId, failures: Int) {
        let urls = permits.all.map(\.url)
        rows[row] = .loading(urls, event, failures)
        statistics.asks += 1
        let source = source
        let hidden = hidden
        tasks.spawn { [weak self] in
            var cards: [LinkPreviewCard] = []
            var passing = false
            for permit in permits.all where !hidden.isHidden(permit.url, of: event) {
                let outcome = await source.preview(permit)
                guard case .preview(let preview) = outcome else {
                    passing = passing || outcome.mayPass
                    continue
                }
                let image = await preview.image.asyncMap { await source.image(of: $0) } ?? nil
                cards.append(LinkPreviewCard(preview, image: image))
            }
            self?.arrived(cards, passing: passing, permits: permits, urls: urls, event: event, for: row)
        }
    }

    /// Takes the cards of `row`'s links `urls`, the links of `event`, when the row still waits for them; when a link failed
    /// for a reason that may pass, waits out the backoff of the failures in a row before the row asks again.
    private func arrived(
        _ cards: [LinkPreviewCard], passing: Bool, permits: PreviewPermits, urls: [PreviewURL], event: EventId, for row: TimelineRowID
    ) {
        guard case .loading(let asked, _, let failed)? = rows[row], asked == urls else {
            return
        }
        if passing {
            let failures = min(failed + 1, 30)
            rows[row] = .retrying(urls, event, cards, .waiting(failures, permits))
            let delay = RetryPolicy.backoff(profile: .bestEffort, attempt: (try? RetryAttempt(failures)) ?? .first, jitter: .none)
            let clock = clock
            retries.spawn { [weak self] in
                do {
                    try await clock.sleep(for: delay)
                } catch {
                    return
                }
                self?.retryDue(row, urls: urls)
            }
        } else {
            rows[row] = .shown(urls, event, cards)
        }
        if !cards.isEmpty {
            statistics.cardsShown += cards.count
            onCards(row)
        }
    }

    /// The backoff of `row`'s failed links `urls` passed: the row asks again now when it is within one screen of the
    /// viewport, else when a viewport change next finds it there.
    private func retryDue(_ row: TimelineRowID, urls: [PreviewURL]) {
        guard case .retrying(let asked, let event, let cards, .waiting(let failures, let permits))? = rows[row], asked == urls else {
            return
        }
        rows[row] = .retrying(asked, event, cards, .due(failures))
        guard near.contains(row) else {
            return
        }
        statistics.retries += 1
        ask(permits, for: row, event: event, failures: failures)
    }
}

/// What one row asked and has.
private enum RowPreviews {
    /// The previews of these links of the event are on their way, after this many asks in a row met a failure that may
    /// pass.
    case loading([PreviewURL], EventId, Int)
    /// These cards came back for these links of the event (possibly none).
    case shown([PreviewURL], EventId, [LinkPreviewCard])
    /// These cards came back and a link failed for a reason that may pass: the row asks again as `RowRetry` says.
    case retrying([PreviewURL], EventId, [LinkPreviewCard], RowRetry)

    /// The links asked for.
    var urls: [PreviewURL] {
        switch self {
        case .loading(let urls, _, _), .shown(let urls, _, _), .retrying(let urls, _, _, _): urls
        }
    }
}

/// Where a row's retry of its failed links stands, with the failures in a row so far.
private enum RowRetry {
    /// Waiting out the backoff, to ask these permits again.
    case waiting(Int, PreviewPermits)
    /// The backoff passed while the row was away from the viewport: it asks when it comes near.
    case due(Int)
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
