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
/// ```swift
/// let previews = TimelineLinkPreviews(source: source, settings: settings, hidden: hidden)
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
    /// Where a row's cards go once they arrived or changed (the timeline measures the row again, keeping the reading
    /// position).
    package var onCards: (TimelineRowID) -> Void = { _ in }
    /// Counts for tests and diagnostics.
    package private(set) var statistics = LinkPreviewStatistics()

    /// Previews from `source` under `settings`, without the ones in `hidden`; tasks counted in `census`.
    package init(source: any LinkPreviewSource, settings: LinkPreviewSettingsSource, hidden: any LinkPreviewHiding, census: ResourceCensus = .standalone()) {
        self.source = source
        self.settings = settings
        self.hidden = hidden
        tasks = ModelTasks(census: census)
    }

    /// The cards `row` shows now: none while its previews load, and none it hid.
    package func cards(for row: TimelineRowID) -> [LinkPreviewCard] {
        guard case .shown(_, _, let cards)? = rows[row] else {
            return []
        }
        return cards
    }

    /// The fetches running now (tests).
    package var runningTasks: Int {
        tasks.count
    }

    /// Returns once no fetch runs, every row's cards handed over (tests), or when the calling task is cancelled.
    package func untilSettled() async {
        _ = await tasks.untilRunning(atMost: 0)
    }

    /// Asks for the previews of the message rows within one screen of `viewport` in a room of `room` encryption, for an
    /// account whose token has `access`. A row asks again when its links changed (an edit), never for links it asked
    /// for already.
    package func viewportChanged(frames: [RowFrame], viewport: NSRect, room: PreviewRoomEncryption, access: TokenAccess) {
        let near = viewport.insetBy(dx: 0, dy: -viewport.height * Self.nearScreens)
        let current = settings.settings
        for frame in frames where frame.rect.intersects(near) {
            guard case .message(let message) = frame.item.content else {
                continue
            }
            let decision = PreviewPolicy.decide(
                room: room, settings: current, roomSetting: .allowed, access: access, links: MessageLinks.links(in: message.document))
            guard case .request(let permits) = decision else {
                continue
            }
            let urls = permits.all.map(\.url)
            if let asked = rows[frame.item.id], asked.urls == urls {
                continue
            }
            ask(permits, for: frame.item.id, event: message.header.event)
        }
    }

    /// Hides the preview of `url` under `row`'s message for good: the card goes now and never comes back for that
    /// message.
    package func hide(_ url: PreviewURL, in row: TimelineRowID) {
        guard case .shown(let urls, let event, let cards)? = rows[row] else {
            return
        }
        hidden.hide(url, of: event)
        rows[row] = .shown(urls, event, cards.filter { $0.url != url })
        statistics.hidden += 1
        onCards(row)
    }

    /// The settings changed: every row forgets what it asked and showed, the rows that showed cards are measured again
    /// without them, and the next viewport change asks again under the new settings.
    package func settingsChanged() {
        let shown = rows.compactMap { row, previews -> TimelineRowID? in
            if case .shown(_, _, let cards) = previews, !cards.isEmpty { row } else { nil }
        }
        rows.removeAll()
        tasks.cancelAll()
        shown.forEach(onCards)
    }

    /// Forgets every row (the timeline was hidden or shows another room).
    package func releaseAll() {
        rows.removeAll()
        tasks.cancelAll()
    }

    /// Starts fetching `permits` for `row`, the row of `event`.
    private func ask(_ permits: PreviewPermits, for row: TimelineRowID, event: EventId) {
        let urls = permits.all.map(\.url)
        rows[row] = .loading(urls, event)
        statistics.asks += 1
        let source = source
        let hidden = hidden
        tasks.spawn { [weak self] in
            var cards: [LinkPreviewCard] = []
            for permit in permits.all where !hidden.isHidden(permit.url, of: event) {
                guard case .preview(let preview) = await source.preview(permit) else {
                    continue
                }
                let image = await preview.image.asyncMap { await source.image(of: $0) } ?? nil
                cards.append(LinkPreviewCard(preview, image: image))
            }
            self?.arrived(cards, urls: urls, event: event, for: row)
        }
    }

    /// Takes the cards of `row`'s links `urls`, the links of `event`, when the row still waits for them.
    private func arrived(_ cards: [LinkPreviewCard], urls: [PreviewURL], event: EventId, for row: TimelineRowID) {
        guard case .loading(let asked, _)? = rows[row], asked == urls else {
            return
        }
        rows[row] = .shown(urls, event, cards)
        if !cards.isEmpty {
            statistics.cardsShown += cards.count
            onCards(row)
        }
    }
}

/// What one row asked and has.
private enum RowPreviews {
    /// The previews of these links of the event are on their way.
    case loading([PreviewURL], EventId)
    /// These cards came back for these links of the event (possibly none).
    case shown([PreviewURL], EventId, [LinkPreviewCard])

    /// The links asked for.
    var urls: [PreviewURL] {
        switch self {
        case .loading(let urls, _), .shown(let urls, _, _): urls
        }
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
    /// Rows that asked for previews.
    package var asks = 0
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
