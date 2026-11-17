import AppKit
import FabricCore
import FabricProtocol
import FabricSync
import FabricUI
import Testing
@testable import FabricPresentation

/// An edit that replaces a message's picture keeps the row (ES 1.8.5): the row's interest follows its media, so the
/// timeline shows the new picture, not the one the sender replaced.
@MainActor
struct EditedMediaInterestTests {
    /// A row whose picture an edit replaced gives back the old picture's interest and asks for the new one; the same
    /// picture shown again asks for nothing more.
    @Test func editedPictureIsAskedForAndTheOldOneLetGo() throws {
        // Arrange
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let viewport = NSRect(x: 0, y: 0, width: 600, height: 400)
        let original = try Self.row(url: "mxc://example.org/before")
        let edited = try Self.row(url: "mxc://example.org/after")
        interest.viewportChanged(frames: [original], viewport: viewport)
        let firstToken = Set(media.held.keys)

        // Act
        interest.viewportChanged(frames: [edited], viewport: viewport)
        interest.viewportChanged(frames: [edited], viewport: viewport)

        // Assert
        #expect(media.subscribed.count == 2)
        #expect(media.held.count == 1)
        #expect(Set(media.held.keys).isDisjoint(with: firstToken))
        #expect(media.urls == ["mxc://example.org/before", "mxc://example.org/after"])
        #expect(interest.statistics.releases == 1)
    }

    /// A tile state that arrives late for the picture an edit replaced never shows over the new picture's: the row keeps
    /// the new picture.
    @Test func aLateStateOfTheReplacedPictureIsDropped() throws {
        // Arrange
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let viewport = NSRect(x: 0, y: 0, width: 600, height: 400)
        let original = try Self.row(url: "mxc://example.org/before")
        let edited = try Self.row(url: "mxc://example.org/after")
        interest.viewportChanged(frames: [original], viewport: viewport)
        let oldToken = try #require(media.tokens[original.item.id])
        interest.viewportChanged(frames: [edited], viewport: viewport)
        let newToken = try #require(media.tokens[edited.item.id])
        let newPicture = try #require(Self.picture(width: 2))
        let oldPicture = try #require(Self.picture(width: 1))

        // Act
        media.deliveriesByToken[newToken]?(.picture(newPicture))
        media.deliveriesByToken[oldToken]?(.picture(oldPicture))

        // Assert
        #expect(oldToken != newToken)
        #expect(interest.image(for: edited.item.id)?.width == 2)
    }

    /// A one-row picture `width` pixels wide, decoded by ImageIO.
    static func picture(width: Int) -> CGImage? {
        ImageLoadingRig.bitmap(width: width, height: 1, seed: 0)
    }

    /// A row whose picture was redacted gives its interest back.
    @Test func rowThatNoLongerShowsAnImageLetsItsInterestGo() throws {
        // Arrange
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let viewport = NSRect(x: 0, y: 0, width: 600, height: 400)
        let picture = try Self.row(url: "mxc://example.org/before")
        interest.viewportChanged(frames: [picture], viewport: viewport)
        let redacted = RowFrame(item: TimelineItem(id: picture.item.id, content: .redacted(try Self.header())), rect: picture.rect)

        // Act
        interest.viewportChanged(frames: [redacted], viewport: viewport)

        // Assert
        #expect(media.held.isEmpty)
        #expect(interest.image(for: picture.item.id) == nil)
    }

    /// The image row of one event whose picture is at `url`, in the viewport.
    static func row(url: String) throws -> RowFrame {
        let header = try Self.header()
        let item = MediaItem(
            header: header, kind: .image, media: MediaMessage(url: try MxcUri(url)), body: UserText("picture.png"), caption: nil, reply: .none,
            mentionsOfYou: .unmentioned)
        return RowFrame(item: TimelineItem(id: .item(.event(header.event)), content: .media(item)), rect: NSRect(x: 0, y: 0, width: 600, height: 200))
    }

    /// The header of the event every row of these tests shows.
    static func header() throws -> EventHeader {
        EventHeader(
            event: try EventId("$edited:example.org"), sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")),
            authorship: .others, timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [],
            thread: .none, authenticity: .notEncrypted)
    }
}
