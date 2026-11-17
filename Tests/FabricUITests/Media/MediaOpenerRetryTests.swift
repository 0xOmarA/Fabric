import FabricCore
import FabricMedia
import FabricProtocol
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// Opening a picture whose original failed asks the server again (C71's Try Again): the media repository keeps a
/// released failure, so a new open used to be answered with the old failure and never reached the server (C2V in the
/// real window, 2026-11-17 07:42: after a 503, Try Again sent nothing for 60 s). The repository, the cache and the
/// opener are the production ones; the server is `EchoingTransfers`, scripted to refuse.
@MainActor
@Suite(.serialized)
struct MediaOpenerRetryTests {
    /// The first open of a picture the server refuses fetches once and fails; the next open (Try Again, or opening it
    /// again) fetches once more and gets the original.
    @Test func anOpenAfterAFailureAsksTheServerAgain() async throws {
        try await GalleryMediaHarness.with { media in
            // Arrange
            let opener = MediaOpener(files: media.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 0) }))
            let entry = GalleryEntry(try Self.picture())
            media.transfers.refuseNext(1)

            // Act
            var first: MediaOpenFailure?
            do throws(MediaOpenFailure) {
                try await opener.open(entry).close()
            } catch {
                first = error
            }
            let afterFirst = media.transfers.requests.count
            var second: MediaOpenFailure?
            var opened = false
            do throws(MediaOpenFailure) {
                try await opener.open(entry).close()
                opened = true
            } catch {
                second = error
            }

            // Assert
            #expect(first != nil, "the refused fetch fails the first open")
            #expect(afterFirst == 1, "the first open asks once: \(media.transfers.requests)")
            #expect(opened, "the second open gets the original: \(String(describing: second))")
            #expect(media.transfers.requests.count == 2, "the second open asks the server again: \(media.transfers.requests)")
        }
    }

    /// A picture message of example.org.
    static func picture() throws -> MediaItem {
        let header = EventHeader(
            event: try EventId("$retry:example.org"), sender: try UserId("@bob:example.org"), senderLabel: .named(UserText("Bob")),
            authorship: .others, timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [],
            thread: .none, authenticity: .notEncrypted)
        return MediaItem(
            header: header, kind: .image, media: MediaMessage(url: try MxcUri("mxc://example.org/retry"), info: nil),
            body: UserText("retry.png"), caption: nil, reply: .none, mentionsOfYou: .unmentioned)
    }
}
