import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// Media interest that follows the viewport (ES 1.8.5, C78; the count part of ES-B14).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineMediaInterestTests {
    /// Records subscriptions and releases.
    final class RecordingMedia: MediaInterestSource {
        /// The rows subscribed, by token.
        private(set) var held: [MediaInterestToken: TimelineRowID] = [:]
        /// Every row ever subscribed, in order.
        private(set) var subscribed: [TimelineRowID] = []
        /// Where each row's tile states go, by row, so a test plays the source.
        private(set) var deliveries: [TimelineRowID: (MediaTileState) -> Void] = [:]
        /// The last token of each row.
        private(set) var tokens: [TimelineRowID: MediaInterestToken] = [:]
        /// Where each interest's tile states go, by token.
        private(set) var deliveriesByToken: [MediaInterestToken: (MediaTileState) -> Void] = [:]
        /// The priority of every subscription, in order.
        private(set) var priorities: [RequestPriority] = []
        /// The URL of every plain picture subscribed, in order.
        private(set) var urls: [String] = []
        /// The number of the last token.
        private var last: UInt64 = 0

        /// A recorder.
        init() {}

        /// Records a subscription.
        func subscribe(_ media: MediaItem, priority: RequestPriority, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken {
            last += 1
            let token = MediaInterestToken(value: last)
            let row = TimelineRowID.item(.event(media.header.event))
            held[token] = row
            subscribed.append(row)
            deliveries[row] = deliver
            tokens[row] = token
            deliveriesByToken[token] = deliver
            priorities.append(priority)
            if let url = media.media.url {
                urls.append(url.rawValue)
            }
            return token
        }

        /// Records a release.
        func release(_ token: MediaInterestToken) {
            held[token] = nil
        }

        /// The tokens whose tile the person asked to load or try again, in order.
        private(set) var retried: [MediaInterestToken] = []

        /// Records Try Again or Load.
        func retry(_ token: MediaInterestToken) {
            retried.append(token)
        }
    }

    /// The room.
    static let room = try! RoomId("!media:example.org")

    /// Four hundred media messages from Alice, images and voice messages alternating, read from a real store into a
    /// timeline window of 400 rows; each media row is given a 200 pt frame in order.
    static func mediaRows() async throws -> [RowFrame] {
        let store = try await ListsStore.make(named: "media")
        try await store.join(room, name: "Media", members: [ListsStore.alice])
        for batch in 0..<4 {
            try await store.sync(
                (0..<100).map { offset in
                    let index = batch * 100 + offset
                    let kind = index % 2 == 0 ? "m.image" : "m.audio"
                    return ListsMessage(
                        "$media\(index)", in: room, from: ListsStore.alice, type: "m.room.message",
                        content: #"{"msgtype":"\#(kind)","body":"file \#(index)","url":"mxc://example.org/m\#(index)","info":{"w":4000,"h":3000}}"#,
                        at: 1_700_000_100_000 + Int64(index))
                })
        }
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        while model.windowRows != .maximum {
            let rows = window.timeline.displayed.count
            model.loadOlder()
            await window.run { window.timeline.displayed.count > rows && window.scheduler.state == .paused }
        }
        let media = window.timeline.displayed.filter { if case .media = $0.content { true } else { false } }
        window.close()
        await store.release()
        return media.enumerated().map { index, item in RowFrame(item: item, rect: NSRect(x: 0, y: CGFloat(index) * 200, width: 600, height: 200)) }
    }

    /// A photo message from Alice numbered `index`.
    static func photo(_ index: Int) -> ListsMessage {
        ListsMessage(
            "$hide\(index)", in: room, from: ListsStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.image","body":"photo \#(index)","url":"mxc://example.org/h\#(index)","info":{"w":800,"h":600}}"#,
            at: 1_700_000_100_000 + Int64(index))
    }

    /// Scrolling through 400 media rows top to bottom a screen at a time: every image subscribed was within two
    /// screens of the viewport when it was asked for, no interest is held beyond four screens, voice messages are never
    /// fetched ahead, at most a bounded number of interests is held at once, and releasing all of them leaves none. Each
    /// image is asked for once, whether it comes on screen or not.
    @Test func interestStaysWithinTwoScreensAndIsReleasedBeyondFour() async throws {
        // Arrange
        let media = RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let frames = try await Self.mediaRows()
        let screen: CGFloat = 600
        var subscribedOutsidePrefetch = 0
        var heldOutsideRelease = 0

        // Act
        var top: CGFloat = 0
        while top < CGFloat(frames.count) * 200 {
            let viewport = NSRect(x: 0, y: top, width: 600, height: screen)
            let releaseRange = viewport.insetBy(dx: 0, dy: -screen * TimelineMediaInterest.releaseScreens)
            let prefetch = viewport.insetBy(dx: 0, dy: -screen * TimelineMediaInterest.prefetchScreens)
            let before = media.subscribed.count
            interest.viewportChanged(frames: frames.filter { $0.rect.intersects(releaseRange) }, viewport: viewport)
            let byRow = Dictionary(uniqueKeysWithValues: frames.map { ($0.item.id, $0.rect) })
            subscribedOutsidePrefetch += media.subscribed[before...].filter { !(byRow[$0]?.intersects(prefetch) ?? false) }.count
            heldOutsideRelease += media.held.values.filter { !(byRow[$0]?.intersects(releaseRange) ?? false) }.count
            top += screen
        }
        let fetchedAudio = media.subscribed.filter { row in
            guard case .item(.event(let event)) = row, let number = Int(event.rawValue.dropFirst(6)) else {
                return true
            }
            return number % 2 == 1
        }.count
        let mostHeld = interest.statistics.mostHeld
        interest.releaseAll()

        // Assert
        #expect(frames.count == 400)
        #expect(media.subscribed.count == 200)
        #expect(subscribedOutsidePrefetch == 0)
        #expect(heldOutsideRelease == 0)
        #expect(fetchedAudio == 0)
        #expect(mostHeld <= 30)
        #expect(media.held.isEmpty)
    }

    /// A timeline showing images holds their interest; hiding it through the controller, with no scroll afterwards,
    /// releases every one at the source and drops them from the timeline's interest (ES 1.8.5, C78).
    @Test func hidingTheTimelineReleasesEveryImageInterest() async throws {
        // Arrange
        let media = RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let store = try await ListsStore.make(named: "hide")
        try await store.join(Self.room, name: "Media", members: [ListsStore.alice])
        try await store.sync((0..<20).map(Self.photo))
        let window = TimelineWindow(store: store, media: interest)
        _ = await window.show(Self.room)
        let heldWhileShown = media.held.count
        let rowsWhileShown = interest.heldRows.count

        // Act
        window.timeline.hide()

        // Assert
        #expect(heldWhileShown > 0)
        #expect(rowsWhileShown == heldWhileShown)
        #expect(media.held.isEmpty)
        #expect(interest.heldRows.isEmpty)
        #expect(interest.statistics.releases == heldWhileShown)
        window.close()
        await store.release()
    }
    /// A click before the thumbnail finishes should still show that thumbnail. Moving to the next picture
    /// disconnects the viewer, even if the previous row is still visible and continues loading.
    @Test func viewerReceivesTheKeptRowsFirstPictureOnlyWhileShowingIt() async throws {
        // Arrange
        let source = RecordingMedia()
        let interest = TimelineMediaInterest(source: source)
        let frames = try await Self.mediaRows().filter { frame in
            if case .media(let item) = frame.item.content { return item.kind == .image }
            return false
        }
        let first = try #require(frames.first)
        let next = try #require(frames.dropFirst().first)
        let item = try #require(TimelineMediaInterestTests.mediaItem(first))
        let other = try #require(TimelineMediaInterestTests.mediaItem(next))
        interest.viewportChanged(frames: [first, next], viewport: first.rect.union(next.rect))
        var delivered: [CGImage] = []
        let image = try Self.picture()

        // Act
        interest.keep(first.item.id)
        interest.whenKeptPictureArrives(for: first.item.id, showing: item) { delivered.append($0) }
        interest.letGo(first.item.id)
        interest.keep(next.item.id)
        interest.whenKeptPictureArrives(for: next.item.id, showing: other) { delivered.append($0) }
        source.deliveries[first.item.id]?(.picture(try Self.picture()))
        source.deliveries[next.item.id]?(.waiting)
        let before = delivered.count
        source.deliveries[next.item.id]?(.picture(image))
        interest.letGo(next.item.id)
        interest.keep(first.item.id)
        interest.whenKeptPictureArrives(for: first.item.id, showing: other) { delivered.append($0) }

        // Assert
        #expect(before == 0)
        #expect(delivered == [image])
        #expect(source.subscribed.count == 2)
    }

    /// The file shown in a media row.
    private static func mediaItem(_ frame: RowFrame) -> MediaItem? {
        if case .media(let item) = frame.item.content { item } else { nil }
    }

    /// A source that keeps one picture by address, as `RepositoryMediaInterest` keeps those it delivered, and hands each
    /// row's deliveries to the test.
    final class KeepingMedia: MediaInterestSource {
        let uploadPictures: KeptPictures? = KeptPictures()
        /// The kept pictures, by plain address.
        var kept: [String: CGImage] = [:]
        /// Where each row's tile states go.
        private(set) var deliveries: [TimelineRowID: (MediaTileState) -> Void] = [:]
        /// The number of the last token.
        private var last: UInt64 = 0

        /// Records the subscription.
        func subscribe(_ media: MediaItem, priority: RequestPriority, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken {
            last += 1
            deliveries[TimelineRowID.item(.event(media.header.event))] = deliver
            return MediaInterestToken(value: last)
        }

        /// Nothing to release.
        func release(_ token: MediaInterestToken) {}

        /// Nothing to retry.
        func retry(_ token: MediaInterestToken) {}

        /// The kept picture of `media`'s address.
        func keptTile(for media: MediaItem) -> MediaTileState? {
            media.media.url.flatMap { kept[$0.rawValue] }.map(MediaTileState.picture)
        }
    }

    /// A 1 by 1 picture, decoded from a PNG.
    static func picture() throws -> CGImage {
        try RoomListAvatarTests.image()
    }

    @Test func uploadingPhotoHasItsOwnPreviewBehindTheProgressBar() throws {
        // Arrange
        let media = KeepingMedia()
        let interest = TimelineMediaInterest(source: media)
        let size = DeclaredSize.valid(try PixelSize(width: 1600, height: 1200))
        let uploading = try TranscriptSendingTests.echo("photo", phase: .uploading(done: 40, total: 100), media: .visual(size))
        let other = try TranscriptSendingTests.echo("other", phase: .uploading(done: 20, total: 100), media: .visual(size))
        let file = try TranscriptSendingTests.echo("photo", phase: .uploading(done: 20, total: 100), media: .file)
        let image = try Self.picture()
        let transaction = try TransactionId("photo")
        let height = TimelineRowMetrics.height(of: uploading, textHeight: 18, textWidth: 600)

        // Act
        media.uploadPictures?.keepUpload(image, for: transaction)
        let shown = interest.shownTile(for: uploading)
        let another = interest.shownTile(for: other)
        let document = interest.shownTile(for: file)
        let drawing = TimelineRowLines.drawing(
            for: uploading, width: 900, height: height, context: TranscriptSendingTests.context(), reveal: .resting, upload: image)
        let photo = try #require(drawing.marks.firstIndex { $0.shape == .upload(image, radius: 8) })
        let bar = try #require(drawing.marks.firstIndex { TranscriptSendingTests.fill($0) == .accent })
        media.uploadPictures?.dropUpload(for: transaction)

        // Assert
        #expect(shown == .preview(image))
        #expect(photo < bar)
        #expect(drawing.marks[photo].frame.size == CGSize(width: 360, height: 270))
        #expect(interest.shownTile(for: uploading) == nil)
        #expect(another == nil)
        #expect(document == nil)
    }

    /// A conversation shown again draws its pictures in its first frame: a row configured before its interest is
    /// registered takes the picture its source still keeps, registering the interest hands that picture to the row at
    /// once, and neither the source's later "still on its way" nor its decode of the same picture replaces it. A
    /// picture nobody kept waits as before.
    @Test func aKeptPictureShowsAtOnceAndWaitingNeverReplacesIt() async throws {
        // Arrange
        let media = KeepingMedia()
        let interest = TimelineMediaInterest(source: media)
        let store = try await ListsStore.make(named: "kept")
        try await store.join(Self.room, name: "Media", members: [ListsStore.alice])
        try await store.sync((0..<2).map(Self.photo))
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let photos: [(TimelineItem, MediaItem)] = window.timeline.displayed.compactMap { item in
            if case .media(let message) = item.content { (item, message) } else { nil }
        }
        window.close()
        await store.release()
        try #require(photos.count == 2)
        let image = try Self.picture()
        media.kept["mxc://example.org/h0"] = image
        var arrived: [TimelineRowID: [MediaTileState]] = [:]
        interest.onTile = { row, tile in arrived[row, default: []].append(tile) }
        let (keptItem, keptMedia) = photos[0]
        let (otherItem, otherMedia) = photos[1]
        let frames = photos.enumerated().map { index, photo in
            RowFrame(item: photo.0, rect: NSRect(x: 0, y: CGFloat(index) * 200, width: 600, height: 200))
        }

        // Act
        let configured = interest.tile(for: keptItem.id, showing: keptMedia)
        let otherConfigured = interest.tile(for: otherItem.id, showing: otherMedia)
        interest.viewportChanged(frames: frames, viewport: NSRect(x: 0, y: 0, width: 600, height: 600))
        let handedAtOnce = arrived[keptItem.id] ?? []
        media.deliveries[keptItem.id]?(.waiting)
        let afterWaiting = interest.tile(for: keptItem.id)
        media.deliveries[keptItem.id]?(.picture(try Self.picture()))
        let afterSameSize = interest.tile(for: keptItem.id)

        // Assert
        #expect(configured == .picture(image))
        #expect(otherConfigured == .waiting)
        #expect(handedAtOnce == [.picture(image)])
        #expect(afterWaiting == .picture(image))
        #expect(afterSameSize == .picture(image), "the same-size decode replaced the picture shown")
        #expect(arrived[keptItem.id] == [.picture(image)])
        #expect(arrived[otherItem.id] == nil)
    }
}
