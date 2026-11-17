package import AppKit
package import FabricAPI
internal import FabricMedia
internal import FabricProtocol
package import FabricPresentation

/// Media interest that follows the viewport (ES 1.8.5, C78): an image row within two screens of the viewport asks the
/// media repository for its image; interest is released once the row is more than four screens away or leaves the
/// window, so a row far from the viewport has no media interest at all and scrolling through thousands of photos
/// keeps work and memory proportional to the screen (ES-B14).
///
/// Only images and stickers are fetched ahead; video, audio and files load on the user's action, and a voice
/// message's waveform comes from its event.
///
/// ```swift
/// let media = TimelineMediaInterest(source: RepositoryMediaInterest(repository: repository))
/// media.viewportChanged(frames: frames, viewport: clip.documentVisibleRect)
/// ```
package final class TimelineMediaInterest {
    /// Screens beyond the viewport within which images are requested.
    package static let prefetchScreens: CGFloat = 2
    /// Screens beyond the viewport after which interest is released.
    package static let releaseScreens: CGFloat = 4

    /// Where interest is registered.
    private let source: any MediaInterestSource
    /// The interest held per row, with the media it was registered for: an edit that replaces a message's picture keeps
    /// the row, so the row's interest follows its media, not only the row.
    private var held: [TimelineRowID: HeldMedia] = [:]
    /// The number of the last interest registered.
    private var lastInterest: UInt64 = 0
    /// What each row holding interest shows: its picture, Load, or why not.
    private var tiles: [TimelineRowID: MediaTileState] = [:]
    /// The blurred previews decoded so far, by row, kept while the row holds interest.
    private var previews: [TimelineRowID: CGImage] = [:]
    /// The rows whose interest stays whatever the viewport, while the media viewer shows their picture.
    private var kept: Set<TimelineRowID> = []
    /// The rows within the release range at the last viewport change.
    private var inRange: Set<TimelineRowID> = []
    /// Where a change of a row's tile goes (the timeline hands it to the row's view).
    package var onTile: (TimelineRowID, MediaTileState) -> Void = { _, _ in }
    /// Counts for tests and diagnostics.
    package private(set) var statistics = MediaInterestStatistics()

    /// Interest registered with `source`.
    package init(source: any MediaInterestSource) {
        self.source = source
    }

    /// The rows holding interest now.
    package var heldRows: Set<TimelineRowID> {
        Set(held.keys)
    }

    /// The decoded picture of `row`, when it arrived.
    package func image(for row: TimelineRowID) -> CGImage? {
        if case .picture(let image)? = tiles[row] {
            return image
        }
        return nil
    }

    /// What `row`'s tile shows now: waiting until its source says more.
    package func tile(for row: TimelineRowID) -> MediaTileState {
        tiles[row] ?? .waiting
    }

    /// The blurred preview `media`'s message carries for `row`, drawn while the row waits; decoded once per row while the
    /// row holds interest (a 32-pixel picture, no request).
    package func preview(for row: TimelineRowID, of media: MediaItem) -> CGImage? {
        if let kept = previews[row] {
            return kept
        }
        guard let preview = BlurPreview(info: media.media.info) else {
            return nil
        }
        let aspect: Double =
            switch media.media.info?.size {
            case .valid(let size)?: Double(size.width) / Double(max(size.height, 1))
            case .invalid?, .absent?, nil: 1
            }
        let image = preview.image(aspect: aspect)
        if held[row] != nil, let image {
            previews[row] = image
        }
        return image
    }

    /// Keeps `row`'s interest, and so its picture (`image(for:)`), while the media viewer shows it (C71): the viewer opens
    /// on the picture the row draws and keeps showing it while the original comes, so scrolling the row far away, or
    /// out of the window, gives nothing back until `letGo(_:)`. A row that holds no interest has nothing to keep.
    package func keep(_ row: TimelineRowID) {
        guard held[row] != nil else {
            return
        }
        kept.insert(row)
    }

    /// The viewer no longer shows `row`'s picture: its interest follows the viewport again, and is given back now when the
    /// row is out of the release range.
    package func letGo(_ row: TimelineRowID) {
        guard kept.remove(row) != nil, !inRange.contains(row) else {
            return
        }
        releaseInterest(of: row)
    }

    /// The person pressed Try Again or Load on `row`'s tile.
    package func retry(_ row: TimelineRowID) {
        guard let current = held[row] else {
            return
        }
        source.retry(current.token)
    }

    /// Requests images within two screens of `viewport` and releases interest beyond four screens; `frames` are the
    /// rows within the release range, so a row missing from them (far away, or gone from the window) is released.
    package func viewportChanged(frames: [RowFrame], viewport: NSRect) {
        let prefetch = viewport.insetBy(dx: 0, dy: -viewport.height * Self.prefetchScreens)
        let release = viewport.insetBy(dx: 0, dy: -viewport.height * Self.releaseScreens)
        var inRange: Set<TimelineRowID> = []
        for frame in frames where frame.rect.intersects(release) {
            let row = frame.item.id
            inRange.insert(row)
            let wanted: MediaItem? =
                if case .media(let media) = frame.item.content, Self.fetchesAhead(media.kind) { media } else { nil }
            // An edit that replaced the picture, or a redaction that took it away, gives the old interest, tile and
            // preview back; the new picture is asked for below like any other.
            if let current = held[row], current.media != wanted?.media {
                releaseInterest(of: row)
            }
            // A row asked for near the screen that came on screen before its picture arrived asks again at visible
            // priority; a row whose picture is drawn, or that says why not, asks nothing more.
            if let current = held[row], current.priority == .prefetch, frame.rect.intersects(viewport), !Self.settled(tiles[row]) {
                releaseInterest(of: row)
            }
            guard held[row] == nil, frame.rect.intersects(prefetch), let media = wanted else {
                continue
            }
            lastInterest &+= 1
            let serial = lastInterest
            let priority: RequestPriority = frame.rect.intersects(viewport) ? .visible : .prefetch
            let token = source.subscribe(media, priority: priority) { [weak self] tile in
                self?.delivered(tile, for: row, from: serial)
            }
            held[row] = HeldMedia(token: token, media: media.media, serial: serial, priority: priority)
            statistics.subscriptions += 1
        }
        for row in held.keys where !inRange.contains(row) && !kept.contains(row) {
            releaseInterest(of: row)
        }
        self.inRange = inRange
        statistics.mostHeld = max(statistics.mostHeld, held.count)
    }

    /// Gives back the interest of `row`, its tile and its preview.
    private func releaseInterest(of row: TimelineRowID) {
        guard let current = held.removeValue(forKey: row) else {
            return
        }
        kept.remove(row)
        source.release(current.token)
        tiles[row] = nil
        previews[row] = nil
        statistics.releases += 1
    }

    /// Releases every interest (the timeline was hidden).
    package func releaseAll() {
        for current in held.values {
            source.release(current.token)
            statistics.releases += 1
        }
        held.removeAll()
        tiles.removeAll()
        previews.removeAll()
        kept.removeAll()
        inRange.removeAll()
    }

    /// A timeline that goes with its window (nothing hid it first) gives its interest back too, so no image interest
    /// outlives the window it served (C77, C78; CR-W13-170).
    isolated deinit {
        for current in held.values {
            source.release(current.token)
        }
    }

    /// Keeps a tile state that arrived for a row's current interest; one of an interest the row gave back (the picture
    /// an edit replaced) is dropped, so it never shows over the new one.
    private func delivered(_ tile: MediaTileState, for row: TimelineRowID, from serial: UInt64) {
        guard held[row]?.serial == serial else {
            return
        }
        tiles[row] = tile
        onTile(row, tile)
    }

    /// Whether a tile has its end: the picture, Load, or why not.
    private static func settled(_ tile: MediaTileState?) -> Bool {
        switch tile {
        case .picture?, .needsLoad?, .failed?: true
        case .waiting?, nil: false
        }
    }

    /// Whether a media kind's image is fetched before the user asks.
    private static func fetchesAhead(_ kind: MediaKind) -> Bool {
        switch kind {
        case .image, .sticker: true
        case .video, .audio, .file: false
        }
    }
}

/// The interest a row holds and the media it was registered for.
private struct HeldMedia {
    /// The interest.
    let token: MediaInterestToken
    /// The row's media when it was registered.
    let media: MediaMessage
    /// Its number among the interests this timeline registered, so a late delivery of an earlier one is told apart.
    let serial: UInt64
    /// How urgently it was asked for: on screen, or near it.
    let priority: RequestPriority
}

/// Where the timeline registers media interest: the media repository in the app, a recorder in tests.
package protocol MediaInterestSource: AnyObject {
    /// Starts showing `media`'s picture; each change of what its tile shows goes to `deliver` until the token is released.
    /// `priority` is `.visible` for a row on screen and `.prefetch` for one near it, so the downloads of the rows a
    /// person sees go first (the media-download gate serves visible requests first and lets prefetches use two slots of
    /// their own only while no visible one waits).
    func subscribe(_ media: MediaItem, priority: RequestPriority, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken
    /// Ends the interest of `token`.
    func release(_ token: MediaInterestToken)
    /// The person pressed Try Again or Load on the tile of `token`.
    func retry(_ token: MediaInterestToken)
}

/// One registered interest.
nonisolated package struct MediaInterestToken: Sendable, Hashable {
    /// Its number, unique per source.
    package let value: UInt64

    /// A token numbered `value`.
    package init(value: UInt64) {
        self.value = value
    }
}

/// Counts of the media interest, so tests check C78 with numbers.
nonisolated package struct MediaInterestStatistics: Sendable, Equatable {
    /// Interests registered.
    package var subscriptions = 0
    /// Interests released.
    package var releases = 0
    /// The most interests held at once.
    package var mostHeld = 0
}
