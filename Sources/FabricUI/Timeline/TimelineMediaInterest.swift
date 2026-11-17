package import AppKit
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
    /// The interest held per row.
    private var held: [TimelineRowID: MediaInterestToken] = [:]
    /// What each row holding interest shows: its picture, Load, or why not.
    private var tiles: [TimelineRowID: MediaTileState] = [:]
    /// The blurred previews decoded so far, by row, kept while the row holds interest.
    private var previews: [TimelineRowID: CGImage] = [:]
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

    /// The person pressed Try Again or Load on `row`'s tile.
    package func retry(_ row: TimelineRowID) {
        guard let token = held[row] else {
            return
        }
        source.retry(token)
    }

    /// Requests images within two screens of `viewport` and releases interest beyond four screens; `frames` are the
    /// rows within the release range, so a row missing from them (far away, or gone from the window) is released.
    package func viewportChanged(frames: [RowFrame], viewport: NSRect) {
        let prefetch = viewport.insetBy(dx: 0, dy: -viewport.height * Self.prefetchScreens)
        let release = viewport.insetBy(dx: 0, dy: -viewport.height * Self.releaseScreens)
        var inRange: Set<TimelineRowID> = []
        for frame in frames where frame.rect.intersects(release) {
            inRange.insert(frame.item.id)
            guard held[frame.item.id] == nil, frame.rect.intersects(prefetch), case .media(let media) = frame.item.content,
                Self.fetchesAhead(media.kind)
            else {
                continue
            }
            let row = frame.item.id
            held[row] = source.subscribe(media) { [weak self] tile in
                self?.delivered(tile, for: row)
            }
            statistics.subscriptions += 1
        }
        for (row, token) in held where !inRange.contains(row) {
            source.release(token)
            held[row] = nil
            tiles[row] = nil
            previews[row] = nil
            statistics.releases += 1
        }
        statistics.mostHeld = max(statistics.mostHeld, held.count)
    }

    /// Releases every interest (the timeline was hidden).
    package func releaseAll() {
        for token in held.values {
            source.release(token)
            statistics.releases += 1
        }
        held.removeAll()
        tiles.removeAll()
        previews.removeAll()
    }

    /// A timeline that goes with its window (nothing hid it first) gives its interest back too, so no image interest
    /// outlives the window it served (C77, C78; CR-W13-170).
    isolated deinit {
        for token in held.values {
            source.release(token)
        }
    }

    /// Keeps a tile state that arrived for a row still holding interest.
    private func delivered(_ tile: MediaTileState, for row: TimelineRowID) {
        guard held[row] != nil else {
            return
        }
        tiles[row] = tile
        onTile(row, tile)
    }

    /// Whether a media kind's image is fetched before the user asks.
    private static func fetchesAhead(_ kind: MediaKind) -> Bool {
        switch kind {
        case .image, .sticker: true
        case .video, .audio, .file: false
        }
    }
}

/// Where the timeline registers media interest: the media repository in the app, a recorder in tests.
package protocol MediaInterestSource: AnyObject {
    /// Starts showing `media`'s picture; each change of what its tile shows goes to `deliver` until the token is released.
    func subscribe(_ media: MediaItem, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken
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
