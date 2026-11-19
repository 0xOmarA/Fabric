import FabricCore
import FabricMedia
import FabricProtocol
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// A file someone deleted does not stay on screen (DC 8.7; the lead's order of 2026-11-17: whoever deleted a picture
/// for everyone does not leave it on other people's screens for as long as a window stays open): the account's Quick
/// Look and player windows showing a deleted message close, each deleting its decrypted copy, and the others stay.
@MainActor
@Suite(.serialized)
struct DeletedMediaViewingTests {
    /// Two pictures open in their windows; the first message is deleted: its window closes and the second stays.
    /// Fails if a deleted message's window stayed open.
    @Test func aDeletedMessagesWindowClosesAndTheOthersStay() async throws {
        try await GalleryMediaHarness.with { media in
            // Arrange
            let opener = MediaOpener(files: media.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 0) }))
            let viewing = MediaViewing(opener: opener, presentation: .offscreen(SurfaceRecorder()))
            let deleted = GalleryEntry(try Self.picture("$deleted:example.org", uri: "mxc://example.org/deleted"))
            let kept = GalleryEntry(try Self.picture("$kept:example.org", uri: "mxc://example.org/kept"))
            _ = await viewing.open(deleted)
            _ = await viewing.open(kept)
            try #require(viewing.quickLookWindows == 2, "both pictures show")

            // Act
            let closed = viewing.close(showing: [deleted.id])

            // Assert
            #expect(closed == 1)
            #expect(viewing.quickLookWindows == 1)
            #expect(viewing.shownEvents == [kept.id])
        }
    }

    /// A picture message of Bob's with `id` and the file at `uri`.
    static func picture(_ id: String, uri: String) throws -> MediaItem {
        let header = EventHeader(
            event: try EventId(id), sender: try UserId("@bob:example.org"), senderLabel: .named(UserText("Bob")),
            authorship: .others, timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [],
            thread: .none, authenticity: .notEncrypted)
        return MediaItem(
            header: header, kind: .image, media: MediaMessage(url: try MxcUri(uri), info: nil), body: UserText("p.png"), caption: nil, reply: .none,
            mentionsOfYou: .unmentioned)
    }
}
