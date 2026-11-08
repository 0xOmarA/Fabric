package import AppKit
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
    /// Decoded images per row that holds interest.
    private var images: [TimelineRowID: CGImage] = [:]
    /// Where newly decoded images go (the timeline hands them to the row's view).
    package var onImage: (TimelineRowID, CGImage) -> Void = { _, _ in }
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

    /// The decoded image of `row`, when it arrived.
    package func image(for row: TimelineRowID) -> CGImage? {
        images[row]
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
            held[row] = source.subscribe(media) { [weak self] image in
                self?.delivered(image, for: row)
            }
            statistics.subscriptions += 1
        }
        for (row, token) in held where !inRange.contains(row) {
            source.release(token)
            held[row] = nil
            images[row] = nil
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
        images.removeAll()
    }

    /// A timeline that goes with its window (nothing hid it first) gives its interest back too, so no image interest
    /// outlives the window it served (C77, C78; CR-W13-170).
    isolated deinit {
        for token in held.values {
            source.release(token)
        }
    }

    /// Keeps an image that arrived for a row still holding interest.
    private func delivered(_ image: CGImage, for row: TimelineRowID) {
        guard held[row] != nil else {
            return
        }
        images[row] = image
        onImage(row, image)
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
    /// Starts showing `media`'s image; decoded images go to `deliver` until the token is released.
    func subscribe(_ media: MediaItem, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken
    /// Ends the interest of `token`.
    func release(_ token: MediaInterestToken)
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
