import FabricCore
import FabricProtocol
import FabricSync
import Foundation
import Testing

@testable import FabricPresentation

/// The media viewer's model (DESIGN.md C71): which pictures it pages through and in what order, its zoom and its
/// limits, and whether a video starts by itself.
@Suite
struct MediaViewerModelTests {
    // MARK: Order

    /// The viewer pages through the conversation's images and videos in time order, starting at the opened one, with no
    /// arrow past either end; a sticker, an audio clip, a file and a text row are never among them.
    @Test func pagesThroughTheConversationsPicturesInTimeOrder() throws {
        // Arrange
        let rows = [
            try Self.row("$a", .image), try Self.text("$t"), try Self.row("$s", .sticker), try Self.row("$v", .video),
            try Self.row("$f", .file), try Self.row("$au", .audio), try Self.row("$b", .image),
        ]

        // Act
        var sequence = try #require(MediaViewerSequence.conversation(rows, opening: try EventId("$v")))
        let opened = sequence.current.id
        let olderExists = sequence.hasPrevious
        sequence.previous()
        let older = sequence.current.id
        let atStart = (sequence.hasPrevious, sequence.previous())
        sequence.next()
        sequence.next()
        let newest = sequence.current.id
        let atEnd = (sequence.hasNext, sequence.next())

        // Assert
        #expect(sequence.items.map(\.id.rawValue) == ["$a", "$v", "$b"])
        #expect(opened.rawValue == "$v" && olderExists)
        #expect(older.rawValue == "$a")
        #expect(atStart == (false, false))
        #expect(newest.rawValue == "$b")
        #expect(atEnd == (false, false))
        #expect(sequence.current.id.rawValue == "$b")
    }

    /// A sticker, a file and audio open no viewer: there is no sequence for them.
    @Test func stickersFilesAndAudioOpenNoViewer() throws {
        // Arrange
        let rows = [try Self.row("$s", .sticker), try Self.row("$f", .file), try Self.row("$au", .audio), try Self.row("$i", .image)]

        // Act
        let opened = try ["$s", "$f", "$au"].map { MediaViewerSequence.conversation(rows, opening: try EventId($0)) }

        // Assert
        #expect(opened.allSatisfy { $0 == nil })
        #expect(MediaViewerSequence.conversation(rows, opening: try EventId("$i"))?.items.count == 1)
    }

    /// A removed picture leaves the sequence: the shown one moves to the next, or the previous at the end, and nothing is
    /// left after the last goes.
    @Test func aRemovedPictureLeavesAndTheNextShows() throws {
        // Arrange
        let rows = try ["$a", "$b", "$c"].map { try Self.row($0, .image) }
        let middle = try #require(MediaViewerSequence.conversation(rows, opening: try EventId("$b")))
        let last = try #require(MediaViewerSequence.conversation(rows, opening: try EventId("$c")))
        let single = try #require(MediaViewerSequence.conversation(Array(rows.prefix(1)), opening: try EventId("$a")))

        // Act
        let afterMiddle = middle.removing(try EventId("$b"))
        let afterLast = last.removing(try EventId("$c"))
        let afterOlder = last.removing(try EventId("$a"))
        let afterSingle = single.removing(try EventId("$a"))

        // Assert
        #expect(afterMiddle?.current.id.rawValue == "$c")
        #expect(afterLast?.current.id.rawValue == "$b")
        #expect(afterOlder?.current.id.rawValue == "$c" && afterOlder?.items.count == 2)
        #expect(afterSingle == nil)
    }

    /// The gallery's pages replace the pictures without moving off the shown one: older pictures fetched before it keep
    /// it shown at its new place; a gallery that lost it shows the picture now at its place; an empty one closes.
    @Test func galleryPagesKeepTheShownPicture() throws {
        // Arrange
        let rows = try ["$c", "$d"].map { try Self.row($0, .image) }
        let sequence = try #require(MediaViewerSequence.conversation(rows, opening: try EventId("$d")))
        let newestFirst = try ["$d", "$c", "$b", "$a"].map { id -> MediaItem in
            guard case .media(let media) = try Self.row(id, .image).content else {
                throw MediaViewerFixtureError.notMedia
            }
            return media
        }

        // Act
        let paged = sequence.replacing(MediaViewerSequence.gallery(newestFirst: newestFirst))
        let lost = sequence.replacing(MediaViewerSequence.gallery(newestFirst: Array(newestFirst.dropFirst())))
        let empty = sequence.replacing([])

        // Assert
        #expect(paged?.items.map(\.id.rawValue) == ["$a", "$b", "$c", "$d"])
        #expect(paged?.current.id.rawValue == "$d" && paged?.hasPrevious == true && paged?.hasNext == false)
        #expect(lost?.current.id.rawValue == "$c")
        #expect(empty == nil)
    }

    /// The header's facts come from the message: the file name line (`filename`, never the caption), the sender's name and
    /// the row's time; the declared size is the event's `w` and `h`.
    @Test func headerFactsAreTheMessagesOwn() throws {
        // Arrange
        let row = try Self.row("$a", .image, filename: "beach.jpg", body: "Look at this", size: (4000, 3000))

        // Act
        let item = try #require(MediaViewerSequence.conversation([row], opening: try EventId("$a"))?.current)

        // Assert
        #expect(item.fileName == "beach.jpg")
        #expect(item.senderName == "Alice")
        #expect(item.time == "09:00")
        #expect(item.declaredSize == MediaViewerSize(width: 4000, height: 3000))
    }

    // MARK: Zoom

    /// A picture larger than the space opens fitted; ⌘+ steps up from there, ⌘− back down, and neither leaves the limits:
    /// A video plays when it opens, unless a call is connected: then it waits, so the call is never talked over.
    @Test func aVideoOpensPausedDuringACall() {
        // Arrange
        let calls = [false, true]

        // Act
        let starts = calls.map { MediaViewerPlayback.start(callConnected: $0) }

        // Assert
        #expect(starts == [.plays, .paused])
    }

    // MARK: Fixtures

    /// A media row of `kind` from Alice.
    static func row(_ id: String, _ kind: MediaKind, filename: String? = nil, body: String = "picture.png", size: (Int, Int)? = nil) throws -> TimelineItem {
        let event = try EventId(id)
        let header = EventHeader(
            event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        var info: MediaInfo?
        if let size {
            info = MediaInfo(size: .valid(try PixelSize(width: size.0, height: size.1)))
        }
        let media = MediaMessage(url: try MxcUri("mxc://example.org/\(id.dropFirst())"), filename: filename, info: info)
        let item = MediaItem(
            header: header, kind: kind, media: media, body: UserText(body), caption: nil, reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .media(item))
    }

    /// A row that is not media (a removed message).
    static func text(_ id: String) throws -> TimelineItem {
        let event = try EventId(id)
        let header = EventHeader(
            event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        return TimelineItem(id: .item(.event(event)), content: .redacted(header))
    }
}

/// A fixture that is not what the test built.
enum MediaViewerFixtureError: Error {
    /// A media row was expected.
    case notMedia
}
