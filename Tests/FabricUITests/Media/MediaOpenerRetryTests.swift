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

    /// The opener asks again only after a failure (C71's Try Again), never for a fetch under way or done: an open while
    /// the first open's download is under way waits for that download and asks nothing more, an open after it succeeded
    /// asks nothing, and only an open after a failure asks once more.
    @Test func anOpenAsksAgainOnlyAfterAFailure() async throws {
        try await GalleryMediaHarness.with { media in
            // Arrange
            let opener = MediaOpener(files: media.repository, mark: ReceivedFileMark(now: { Date(timeIntervalSince1970: 0) }))
            let entry = GalleryEntry(try Self.picture())
            let joined = SecondOpen()
            media.transfers.hold()

            // Act
            let first = Task { @MainActor in
                do throws(MediaOpenFailure) {
                    try await opener.open(entry).close()
                    return true
                } catch {
                    return false
                }
            }
            await media.transfers.untilHeld()
            let second = Task { @MainActor in
                do throws(MediaOpenFailure) {
                    try await opener.open(entry, progress: { _ in joined.heard() }).close()
                    return true
                } catch {
                    return false
                }
            }
            await joined.untilHeard()
            let whileUnderWay = media.transfers.requests.count
            media.transfers.releaseHeld()
            let opened = (await first.value, await second.value)
            let afterBoth = media.transfers.requests.count
            var third = false
            do throws(MediaOpenFailure) {
                try await opener.open(entry).close()
                third = true
            } catch {}
            let afterDone = media.transfers.requests.count

            // Assert
            #expect(opened == (true, true), "both opens get the original")
            #expect(whileUnderWay == 1, "an open while the fetch is under way asks nothing: \(media.transfers.requests)")
            #expect(afterBoth == 1, "\(media.transfers.requests)")
            #expect(third)
            #expect(afterDone == 1, "an open after the fetch succeeded asks nothing: \(media.transfers.requests)")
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

/// Hears the second open's first progress, which comes once it has joined the fetch under way.
@MainActor
final class SecondOpen {
    /// Whether it was heard, and who waits for it.
    private var wasHeard = false
    private var waiting: [TrackedResumer<Void, Never>] = []

    /// The second open reported progress.
    func heard() {
        wasHeard = true
        let all = waiting
        waiting = []
        for resumer in all {
            _ = resumer.resume(returning: ())
        }
    }

    /// Returns once the second open reported progress.
    func untilHeard() async {
        await TrackedContinuation.wait(endingOnCancelWith: ()) { resumer in
            if wasHeard {
                _ = resumer.resume(returning: ())
            } else {
                waiting.append(resumer)
            }
        }
    }
}
