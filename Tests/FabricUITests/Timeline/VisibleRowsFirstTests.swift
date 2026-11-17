import AppKit
import FabricAPI
import FabricCore
import FabricProtocol
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// The pictures a person sees are asked for first (the owner's report of 2026-11-16: pictures came late when a
/// conversation opened while older pages were placed above it): a row on screen asks at visible priority and a row near
/// it at prefetch priority, which the media-download gate serves only while no visible download waits; a row asked for
/// near the screen that comes on screen before its picture arrived asks again at visible priority, and one whose picture
/// is drawn asks nothing more.
@MainActor
struct VisibleRowsFirstTests {
    /// The viewport: rows 8 to 11 of twelve 200-point rows.
    static let viewport = NSRect(x: 0, y: 1_600, width: 600, height: 800)

    /// Rows on screen ask at visible priority, rows near it at prefetch priority, in the same pass.
    @Test func rowsOnScreenAskAtVisiblePriorityAndRowsNearItAtPrefetch() throws {
        // Arrange
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let frames = try Self.frames(12)

        // Act
        interest.viewportChanged(frames: frames, viewport: Self.viewport)

        // Assert
        let byRow = Dictionary(uniqueKeysWithValues: zip(media.subscribed, media.priorities))
        let onScreen = frames.filter { $0.rect.intersects(Self.viewport) }.map(\.item.id)
        let near = frames.filter { !$0.rect.intersects(Self.viewport) }.map(\.item.id)
        #expect(onScreen.count == 4)
        #expect(onScreen.allSatisfy { byRow[$0] == .visible }, "\(byRow)")
        #expect(near.allSatisfy { byRow[$0] == .prefetch }, "\(byRow)")
    }

    /// A row near the screen that scrolls on screen before its picture arrived asks again at visible priority; one
    /// whose picture is drawn asks nothing more.
    @Test func aRowThatComesOnScreenWaitingAsksAgainAtVisiblePriority() throws {
        // Arrange
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let frames = try Self.frames(12)
        interest.viewportChanged(frames: frames, viewport: Self.viewport)
        let waiting = frames[7].item.id
        let drawn = frames[6].item.id
        let picture = try #require(ImageLoadingRig.bitmap(width: 2, height: 1, seed: 0))
        media.deliveries[drawn]?(.picture(picture))
        let before = media.subscribed.count
        let scrolledUp = NSRect(x: 0, y: 1_200, width: 600, height: 800)

        // Act
        interest.viewportChanged(frames: frames, viewport: scrolledUp)

        // Assert
        let asked = Array(zip(media.subscribed, media.priorities).dropFirst(before))
        #expect(asked.contains { $0.0 == waiting && $0.1 == .visible }, "\(asked)")
        #expect(!asked.contains { $0.0 == drawn }, "a drawn row asked again: \(asked)")
        #expect(interest.image(for: drawn) != nil)
    }

    /// `count` picture rows of 200 points, top to bottom, each its own event.
    static func frames(_ count: Int) throws -> [RowFrame] {
        try (0..<count).map { index in
            let header = EventHeader(
                event: try EventId("$row\(index):example.org"), sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")),
                authorship: .others, timestamp: ServerInstant(milliseconds: 1_700_000_000_000 + Int64(index)), time: "09:00", edit: .unedited,
                reactions: [], thread: .none, authenticity: .notEncrypted)
            let item = MediaItem(
                header: header, kind: .image, media: MediaMessage(url: try MxcUri("mxc://example.org/p\(index)")), body: UserText("p.png"),
                caption: nil, reply: .none, mentionsOfYou: .unmentioned)
            return RowFrame(
                item: TimelineItem(id: .item(.event(header.event)), content: .media(item)),
                rect: NSRect(x: 0, y: CGFloat(index) * 200, width: 600, height: 200))
        }
    }
}
